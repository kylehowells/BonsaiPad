#!/usr/bin/env python3
"""Call the explicitly enabled App Xplorer bridge through paired USB forwarding."""
import argparse
import json
import pathlib
import time
import urllib.parse
import urllib.request


def request(base, endpoint, parameters=None):
    url = base + endpoint.lstrip('/')
    if parameters:
        url += '?' + urllib.parse.urlencode(parameters, quote_via=urllib.parse.quote)
    with urllib.request.urlopen(url, timeout=30) as response:
        data = response.read()
        content_type = response.headers.get_content_type()
    return json.loads(data) if content_type == 'application/json' else data


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('endpoint', help='e.g. linux/run, preview/open, preview/evaluate, screenshot')
    parser.add_argument('parameters', nargs='*', help='name=value parameters')
    parser.add_argument('--connection', type=pathlib.Path, required=True,
                        help='app-xplorer.json copied from the app Diagnostics folder')
    parser.add_argument('--port', type=int, default=19878, help='Local USB-forwarded port')
    parser.add_argument('--wait-seconds', type=int, default=950)
    parser.add_argument('--output', type=pathlib.Path)
    args = parser.parse_args()
    connection = json.loads(args.connection.read_text())
    remote = urllib.parse.urlsplit(connection['base_url'])
    base = urllib.parse.urlunsplit(('http', f'127.0.0.1:{args.port}', remote.path, '', ''))
    parameters = dict(item.split('=', 1) for item in args.parameters)
    result = request(base, args.endpoint, parameters)
    if args.endpoint in ('linux/run', 'preview/evaluate', 'agent/tool') and isinstance(result, dict) and 'id' in result:
        deadline = time.monotonic() + args.wait_seconds
        while result.get('state') != 'finished':
            if time.monotonic() >= deadline:
                raise SystemExit(f"Job {result['id']} is still running on the device; poll jobs/status with this id.")
            time.sleep(0.25)
            result = request(base, 'jobs/status', {'id': result['id']})
    data = result if isinstance(result, bytes) else (json.dumps(result, indent=2) + '\n').encode()
    if args.output:
        args.output.write_bytes(data)
    elif isinstance(result, bytes):
        raise SystemExit('Use --output for a binary response.')
    else:
        print(data.decode(), end='')


if __name__ == '__main__':
    main()
