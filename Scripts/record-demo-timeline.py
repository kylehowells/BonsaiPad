#!/usr/bin/env python3
"""Record the real USB iPad and retain clock-synchronized, per-message edit markers."""
import argparse
import atexit
import datetime
import json
import pathlib
import re
import subprocess
import time
import uuid


def dump(path, value):
    path.write_text(json.dumps(value, indent=2, ensure_ascii=False) + '\n')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--output-dir', type=pathlib.Path, required=True)
    parser.add_argument('--device', required=True)
    parser.add_argument('--capture-device', required=True)
    parser.add_argument('--recorder', required=True)
    args = parser.parse_args()
    root = args.output_dir.resolve()
    root.mkdir(parents=True, exist_ok=True)
    video = root / 'BonsaiPad-TicTacToe-Source.mp4'
    if video.exists():
        raise SystemExit('Refusing to overwrite an existing source capture')

    def copy(direction, local, remote, required=True):
        command = ['xcrun', 'devicectl', 'device', 'copy', direction,
                   '--device', args.device, '--domain-type', 'appDataContainer',
                   '--domain-identifier', 'me.ikyle.BonsaiPad', '--quiet', '--timeout', '15']
        source, destination = (str(local), remote) if direction == 'to' else (remote, str(local))
        result = subprocess.run(command + ['--source', source, '--destination', destination],
                                capture_output=True, text=True)
        if result.returncode and required:
            raise RuntimeError(result.stderr)
        return result.returncode == 0

    def receive(name, required=False):
        path = root / name
        incoming = root / (name + '.incoming')
        incoming.unlink(missing_ok=True)
        if not copy('from', incoming, 'Documents/Diagnostics/' + name, required):
            return None
        incoming.replace(path)
        return path

    def sync(count):
        samples = []
        for _ in range(count):
            identifier = str(uuid.uuid4())
            request = root / 'clock-request.json'
            dump(request, {'id': identifier})
            sent = time.monotonic()
            copy('to', request, 'Documents/Diagnostics/demo-clock-request.json')
            deadline = time.monotonic() + 8
            while time.monotonic() < deadline:
                response_path = receive('demo-clock-response.json')
                received = time.monotonic()
                response = json.loads(response_path.read_text()) if response_path else {}
                if response.get('id') == identifier:
                    device = response['device_uptime_seconds']
                    samples.append(dict(id=identifier, host_sent_seconds=sent,
                        host_received_seconds=received, device_uptime_seconds=device,
                        host_midpoint_seconds=(sent + received) / 2,
                        round_trip_seconds=received-sent,
                        offset_host_minus_device_seconds=(sent+received)/2-device))
                    break
                time.sleep(0.08)
            else:
                raise RuntimeError('Device clock probe timed out')
        return samples

    recorder_log = (root / 'recorder.log').open('w')
    recorder = subprocess.Popen([args.recorder, '--device', args.capture_device,
        '--output', str(video), '--ready-file', str(root/'ready'),
        '--stop-file', str(root/'stop'), '--timeline-file', str(root/'capture-clock.json'),
        '--preview-file', str(root/'current-frame.jpg')],
        stdout=recorder_log, stderr=subprocess.STDOUT)
    def finish_on_error():
        if recorder.poll() is None:
            (root/'stop').write_text('stop after interrupted recording driver\n')
            try:
                recorder.wait(timeout=15)
            except subprocess.TimeoutExpired:
                recorder.terminate()
    atexit.register(finish_on_error)
    for _ in range(100):
        if (root/'ready').exists():
            break
        if recorder.poll() is not None:
            raise RuntimeError('Recorder exited before its first frame; see recorder.log')
        time.sleep(0.2)
    else:
        recorder.terminate()
        raise RuntimeError('Recorder did not produce its first frame')

    start_samples = sync(5)
    capture = json.loads((root/'capture-clock.json').read_text())
    if abs(capture['first_frame_host_seconds'] - time.monotonic()) > 60:
        raise RuntimeError('Python and recorder monotonic clocks do not share the expected origin')
    dump(root/'clock-sync.json', {'start': start_samples})
    trigger = root/'start'
    trigger.write_text('recording is active\n')
    copy('to', trigger, 'Documents/Diagnostics/demo-start')
    print(json.dumps({'event': 'capture_and_model_triggered', 'video': str(video)}), flush=True)

    seen = 0
    required_tools = {'preview', 'preview_js', 'browser_logs', 'preview_snapshot'}
    completed_tools = set()
    deadline = time.monotonic() + 3600
    finished = False
    events = []
    while time.monotonic() < deadline:
        path = receive('demo-events.jsonl')
        if path:
            events = []
            for line in path.read_text().splitlines():
                try:
                    events.append(json.loads(line))
                except json.JSONDecodeError:
                    pass  # A copy can catch the final line during an append.
            for event in events:
                if event['sequence'] <= seen:
                    continue
                seen = event['sequence']
                if event['event'] == 'tool_completed':
                    completed_tools.add(event['tool_name'])
                if event['event'] not in {'clock_sync', 'recording_session_ready'}:
                    print(json.dumps({k: event[k] for k in
                        ('sequence', 'event', 'message_index', 'role', 'tool_name', 'status')
                        if k in event}), flush=True)
                if event['event'] == 'agent_finished':
                    finished = required_tools <= completed_tools
                    if not finished:
                        print(json.dumps({'event': 'waiting_for_followup',
                            'missing_tools': sorted(required_tools-completed_tools)}), flush=True)
                if event['event'] in {'agent_failed', 'agent_stopped'}:
                    print(json.dumps({'event': 'waiting_for_followup', 'reason': event['event']}), flush=True)
        if finished:
            break
        time.sleep(2)
    if not finished:
        print('Recording deadline reached; retaining incomplete take', flush=True)
    time.sleep(8)  # Hold the completed page and final assistant response.
    end_samples = sync(3)
    dump(root/'clock-sync.json', {'start': start_samples, 'end': end_samples})
    (root/'stop').write_text('stop\n')
    recorder.wait(timeout=45)
    recorder_log.close()
    if recorder.returncode:
        raise RuntimeError('Recorder failed to finalize')
    for name in ['demo-events.jsonl', 'demo-conversation.json', 'status.json',
                 'console.log', 'runtime.log', 'workshop-screen.png']:
        receive(name, required=name in {'demo-events.jsonl', 'demo-conversation.json', 'status.json'})

    capture = json.loads((root/'capture-clock.json').read_text())
    events = [json.loads(line) for line in (root/'demo-events.jsonl').read_text().splitlines()]
    early = min(start_samples, key=lambda s: s['round_trip_seconds'])
    late = min(end_samples, key=lambda s: s['round_trip_seconds'])
    slope = ((late['host_midpoint_seconds']-early['host_midpoint_seconds']) /
             (late['device_uptime_seconds']-early['device_uptime_seconds']))

    def video_time(device):
        return (early['host_midpoint_seconds'] +
                (device-early['device_uptime_seconds'])*slope -
                capture['first_frame_host_seconds'])

    messages = {}
    for event in events:
        event['source_video_seconds'] = round(video_time(event['device_uptime_seconds']), 6)
        event['source_timecode'] = str(datetime.timedelta(seconds=event['source_video_seconds']))
        if 'message_index' not in event:
            continue
        index = event['message_index']
        message = messages.setdefault(index, {'message_index': index, 'role': event['role']})
        key = {'message_started': 'start_seconds', 'message_completed': 'end_seconds',
               'message_interrupted': 'interrupted_seconds',
               'message_first_streamed_text': 'first_streamed_text_seconds'}.get(event['event'])
        if key:
            message[key] = event['source_video_seconds']
        if 'text' in event:
            message['text'] = event['text']
            message['tool_names'] = re.findall(r'<function=([a-z_]+)>', event['text'])
        if 'images' in event:
            message['images'] = event['images']
    duration = float(json.loads(subprocess.check_output(['ffprobe', '-v', 'error',
        '-show_entries', 'format=duration', '-of', 'json', str(video)]))['format']['duration'])
    timeline = dict(schema_version=1, title='Bonsai Workshop tic-tac-toe — scrolling fixed',
        recorded_on=datetime.datetime.now(datetime.timezone.utc).date().isoformat(),
        source_video=video.name, source_duration_seconds=duration, complete=finished,
        time_origin='First captured video frame, PTS 0. All *_seconds markers use the uncut source timeline.',
        clock_sync=dict(method='Device uptime mapped linearly between minimum-round-trip start/end probes to the Mac monotonic recorder clock',
            start_round_trip_seconds=early['round_trip_seconds'], end_round_trip_seconds=late['round_trip_seconds'],
            approximate_clock_uncertainty_seconds=max(early['round_trip_seconds'],late['round_trip_seconds'])/2,
            device_to_host_clock_rate=slope,
            caveat='App events mark main-thread state changes, not an optical measurement of screen presentation. USB screen transport latency is not calibrated. Retain the recommended handles.'),
        editing=dict(recommended_realtime_handles_seconds=2,
            instructions='Keep model-loaded, user messages, every assistant/tool message start/end and first streamed text at normal speed with at least 2 seconds of handles. Speed up only the middle of long assistant generation/prefill intervals. Do not remove tool interactions, test results or the final snapshot/response.',
            accelerated_playback_suggestion=8),
        milestones=[e for e in events if e['event'] in {'model_load_started','model_loaded','tool_started','tool_completed','agent_finished','stop_requested','agent_failed'}],
        messages=[messages[i] for i in sorted(messages)], events=events)
    dump(root/'BonsaiPad-TicTacToe-Demo.timestamps.json', timeline)
    print(json.dumps({'event': 'recording_complete', 'duration_seconds': duration,
        'messages': len(messages), 'events': len(events),
        'timeline': str(root/'BonsaiPad-TicTacToe-Demo.timestamps.json')}), flush=True)


if __name__ == '__main__':
    main()
