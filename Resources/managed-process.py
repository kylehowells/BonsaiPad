"""BonsaiPad's guest-side process supervisor. Runs only inside embedded Linux."""
import base64
import json
import os
import pathlib
import select
import shutil
import signal
import subprocess
import sys
import time

ROOT = pathlib.Path('/var/lib/bonsaipad/processes')
ACTIVE = ('starting', 'running', 'stopping')
LOG_LIMIT = 512 * 1024  # Two rotating files, at most 1 MiB retained per job.


def write_json(path, value):
    temporary = path.with_suffix('.tmp')
    temporary.write_text(json.dumps(value))
    temporary.replace(path)


def read_json(path):
    return json.loads(path.read_text())


def identity_matches(pid, session, job_id):
    try:
        environment = pathlib.Path(f'/proc/{pid}/environ').read_bytes().split(b'\0')
        return (f'BONSAIPAD_PROCESS_SESSION={session}'.encode() in environment
                and f'BONSAIPAD_PROCESS_ID={job_id}'.encode() in environment)
    except OSError:
        return False


def status(folder, session):
    record = read_json(folder / 'record.json')
    try:
        runtime = read_json(folder / 'runtime.json')
    except FileNotFoundError:
        runtime = {'state': 'starting'}
    if runtime['state'] in ACTIVE:
        if record['session'] != session:
            runtime = {'state': 'interrupted', 'error': 'App restarted; this process was not resumed.'}
        elif runtime.get('monitor_pid', record.get('monitor_pid')):
            if not identity_matches(runtime.get('monitor_pid', record.get('monitor_pid')), session, record['id']):
                runtime = {'state': 'interrupted', 'error': 'Process supervisor is no longer running.'}
            elif (folder / 'stop').exists():
                runtime['state'] = 'stopping'
    result = {k: record[k] for k in ('id', 'command', 'directory', 'created_at')}
    result['command'] = result['command'][:512]
    result.update(runtime)
    result['active'] = result['state'] in ACTIVE
    result['elapsed_seconds'] = round(max(0, runtime.get('ended_at', time.time()) - record['created_at']), 1)
    return result


def reset_child_signals():
    signal.signal(signal.SIGTERM, signal.SIG_DFL)
    signal.signal(signal.SIGHUP, signal.SIG_DFL)
    signal.signal(signal.SIGINT, signal.SIG_DFL)


def supervise(folder, record):
    # This session outlives the short tool command. Its leader remains alive
    # until cleanup, so its process-group ID cannot be recycled while signalling.
    os.setsid()
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    signal.signal(signal.SIGHUP, signal.SIG_IGN)
    with open(os.devnull, 'r+b', buffering=0) as null:
        for descriptor in (0, 1, 2):
            os.dup2(null.fileno(), descriptor)
    log = open(folder / 'output.log', 'ab', buffering=0)
    child = None
    runtime = {'state': 'starting', 'monitor_pid': os.getpid()}
    stopping = False
    forced = False
    stop_deadline = None

    def append(data):
        nonlocal log
        if log.tell() + len(data) > LOG_LIMIT:
            log.close()
            (folder / 'output.log').replace(folder / 'output.previous.log')
            log = open(folder / 'output.log', 'wb', buffering=0)
        log.write(data)

    try:
        write_json(folder / 'runtime.json', runtime)
        environment = dict(os.environ, PYTHONUNBUFFERED='1')
        child = subprocess.Popen(['/bin/sh', '-c', record['command']], cwd=record['directory'],
                                 stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                 stderr=subprocess.STDOUT, bufsize=0, env=environment,
                                 preexec_fn=reset_child_signals)
        runtime.update(state='running', pid=child.pid)
        write_json(folder / 'runtime.json', runtime)
        os.set_blocking(child.stdout.fileno(), False)
        pipe_closed = False
        while True:
            if (folder / 'stop').exists() and not stopping:
                stopping = True
                stop_deadline = time.monotonic() + 2
                runtime['state'] = 'stopping'
                write_json(folder / 'runtime.json', runtime)
                os.killpg(os.getpgrp(), signal.SIGTERM)
            # Bound each drain, so a noisy child cannot starve stop handling.
            for _ in range(16):
                try:
                    data = os.read(child.stdout.fileno(), 65536)
                except BlockingIOError:
                    break
                if not data:
                    pipe_closed = True
                    break
                append(data)
            code = child.poll()
            if code is not None:
                break
            if stopping and time.monotonic() >= stop_deadline:
                forced = True
                code = -signal.SIGKILL
                break
            if pipe_closed:
                time.sleep(0.1)
            else:
                select.select([child.stdout], [], [], 0.1)
        # Collect output written immediately before exit.
        for _ in range(16):
            try:
                data = os.read(child.stdout.fileno(), 65536)
            except BlockingIOError:
                break
            if not data:
                break
            append(data)
        runtime.update(state='stopped' if stopping else 'exited', exit_code=code,
                       ended_at=time.time(), forced=forced)
    except BaseException as error:
        append(('Supervisor error: ' + str(error) + '\n').encode())
        runtime.update(state='failed', error=str(error), ended_at=time.time())
    finally:
        log.close()
        write_json(folder / 'runtime.json', runtime)
        # Kill lingering descendants as well as this now-completed supervisor.
        # The supervisor still owns the group ID; never signal a saved stale PID.
        os.killpg(os.getpgrp(), signal.SIGKILL)
        os._exit(0)


def log_tail(folder, lines):
    chunks = []
    total = 0
    for name in ('output.previous.log', 'output.log'):
        path = folder / name
        try:
            with path.open('rb') as stream:
                size = path.stat().st_size
                total += size
                stream.seek(max(0, size - 16384))
                chunks.append(stream.read(16384))
        except FileNotFoundError:
            pass
    data = b''.join(chunks)
    selected = b''.join(data.splitlines(keepends=True)[-lines:])[-12000:]
    text = selected.decode('utf-8', errors='replace')
    # Control characters/non-ASCII can expand substantially when JSON-escaped.
    while len(json.dumps(text).encode()) > 24000:
        text = text[max(1, len(text) // 4):]
    return {'logs': text, 'truncated': total > len(text.encode()), 'retained_bytes': total}


def main(request):
    ROOT.mkdir(parents=True, exist_ok=True)
    session = request['session']
    action = request['action']
    if action in ('start', 'list'):
        jobs = sorted((p for p in ROOT.iterdir() if p.is_dir() and (p / 'record.json').exists()),
                      key=lambda p: read_json(p / 'record.json')['created_at'], reverse=True)
        states = [(folder, status(folder, session)) for folder in jobs]
        if action == 'list':
            summaries = []
            for _, state in states[:32]:
                state['command'] = state['command'][:128]
                state['directory'] = state['directory'][:128]
                summaries.append(state)
            return {'ok': True, 'processes': summaries}
        if sum(s['active'] for _, s in states) >= 8:
            raise ValueError('Eight processes are already active; stop one before starting another.')
        # Retain history/logs for the newest 32 jobs, never removing active jobs.
        for folder, state in states[31:]:
            if not state['active']:
                shutil.rmtree(folder)
        folder = ROOT / request['id']
        folder.mkdir()
        record = {key: request[key] for key in ('id', 'session', 'command', 'directory')}
        record['created_at'] = time.time()
        write_json(folder / 'record.json', record)
        try:
            pid = os.fork()
        except OSError as error:
            write_json(folder / 'runtime.json', {'state': 'failed', 'error': str(error), 'ended_at': time.time()})
            raise
        if pid == 0:
            supervise(folder, record)
            os._exit(1)
        record['monitor_pid'] = pid
        write_json(folder / 'record.json', record)
        return {'ok': True, **status(folder, session), 'note': 'Started asynchronously. Check status/logs and HTTP readiness separately.'}
    folder = ROOT / request['id']
    if not (folder / 'record.json').is_file():
        raise ValueError('Unknown process id. Use process action=list.')
    state = status(folder, session)
    if action == 'stop' and state['active']:
        (folder / 'stop').touch()
        state = status(folder, session)
    if action == 'logs':
        state.update(log_tail(folder, request.get('lines', 60)))
    return {'ok': True, **state}


if __name__ == '__main__':
    try:
        parameters = json.loads(base64.b64decode(sys.argv[1]))
        result = main(parameters)
    except Exception as error:
        result = {'ok': False, 'error': str(error)}
    print(json.dumps(result, separators=(',', ':')), flush=True)
