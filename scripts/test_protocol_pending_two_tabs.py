"""Build and run the real two-tab pending-queue regression in isolated Chrome.

No Google/Supabase account or API keys. Only synthetic files in a temporary profile.
Run: python3 scripts/test_protocol_pending_two_tabs.py
"""
import argparse
import json
import os
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
import shutil
import subprocess
from tempfile import TemporaryDirectory
from threading import Event, Thread

ROOT = Path(__file__).resolve().parents[1]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--chrome', default=os.environ.get('CHROME_EXECUTABLE') or
                        shutil.which('chromium') or shutil.which('google-chrome') or
                        '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')
    args = parser.parse_args()
    if not Path(args.chrome).is_file():
        parser.error('Chrome not found; set CHROME_EXECUTABLE or use --chrome.')
    with TemporaryDirectory(prefix='trimatrix-pending-two-tabs-') as temporary:
        directory = Path(temporary)
        output = directory / 'web'
        print('Building isolated two-tab fixture…', flush=True)
        subprocess.run([
            'flutter', 'build', 'web', '--debug', '--no-web-resources-cdn',
            '--target=test/browser/protocol_pending_two_tabs_app.dart',
            '--output=' + str(output),
        ], cwd=ROOT, check=True)
        completed = Event()
        report = {}

        class Handler(SimpleHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def end_headers(self):
                self.send_header('Cache-Control', 'no-store')
                super().end_headers()

            def do_POST(self):
                if self.path != '/report':
                    self.send_error(404)
                    return
                report.update(json.loads(self.rfile.read(int(self.headers['Content-Length']))))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'ok')
                completed.set()

        server = ThreadingHTTPServer(('127.0.0.1', 0), partial(Handler, directory=str(output)))
        Thread(target=server.serve_forever, daemon=True).start()
        chrome = None
        try:
            with (directory / 'chrome.log').open('w') as log:
                chrome = subprocess.Popen([
                    args.chrome, '--headless', '--disable-gpu', '--no-first-run',
                    '--disable-background-networking', '--disable-popup-blocking',
                    '--user-data-dir=' + str(directory / 'profile'),
                    f'http://127.0.0.1:{server.server_port}/',
                ], stdout=log, stderr=subprocess.STDOUT)
                if not completed.wait(60):
                    raise RuntimeError('Two-tab test did not report within 60 seconds')
            if not report.get('passed'):
                raise RuntimeError(report.get('error', 'Missing test report'))
            print('PASS: real Chrome tabs A/B, persisted queue and reload', flush=True)
            for name in report['tests']:
                print('  ' + name, flush=True)
        finally:
            if chrome is not None:
                chrome.terminate()
                try:
                    chrome.wait(timeout=10)
                except subprocess.TimeoutExpired:
                    chrome.kill()
                    chrome.wait(timeout=10)
            server.shutdown()
            server.server_close()


if __name__ == '__main__':
    main()
