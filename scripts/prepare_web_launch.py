#!/usr/bin/env python3
"""Validate local Google settings and release only this project's preview port."""
import argparse
import json
import os
from pathlib import Path
import shlex
import signal
import subprocess
import time

ROOT = Path(__file__).resolve().parent.parent
PORT = '63921'


def output(*args):
    return subprocess.run(args, capture_output=True, text=True, check=False).stdout


def listeners():
    return set(output('lsof', '-nP', '-t', '-iTCP:' + PORT,
                      '-sTCP:LISTEN').split())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check-only', action='store_true')
    args = parser.parse_args()
    try:
        config = json.loads((ROOT / 'docs/setup/google_cloud.local.json').read_text())
        keys = ('GOOGLE_OAUTH_CLIENT_ID', 'GOOGLE_PICKER_API_KEY',
                'GOOGLE_CLOUD_PROJECT_NUMBER')
        if not isinstance(config, dict) or not all(isinstance(config.get(key), str) and config[key].strip()
                   for key in keys):
            raise ValueError('Missing Google settings')
    except (OSError, ValueError):
        parser.exit(1, 'Google configuration is missing or incomplete. '
                    'See docs/setup/GOOGLE_DRIVE.md.\n')

    pids = listeners()
    for pid in pids:
        command = shlex.split(output('ps', '-p', pid, '-o', 'command=').strip())
        cwd = output('lsof', '-a', '-p', pid, '-d', 'cwd', '-Fn').splitlines()
        expected = ['scripts/serve_web_preview.py', '--port', PORT]
        absolute = [str(ROOT / expected[0]), '--port', PORT]
        if (not command or command[1:] not in
                (expected, absolute, expected[:1], absolute[:1])
                or 'n' + str(ROOT) not in cwd
                or not Path(command[0]).name.lower().startswith('python')):
            parser.exit(1, 'Port 63921 is occupied by another process. '
                        'Stop its debug session before pressing F5 again.\n')
    if args.check_only:
        print('Google configuration OK; port is free or used only by this preview.')
        return
    for pid in pids:
        os.kill(int(pid), signal.SIGINT)
    deadline = time.monotonic() + 5
    while listeners() and time.monotonic() < deadline:
        time.sleep(0.1)
    if listeners():
        parser.exit(1, 'Port 63921 is still occupied; launch cancelled.\n')
    print('Ready: http://localhost:63921/')


if __name__ == '__main__':
    main()
