"""Run JS math and real Worker smoke tests in an isolated headless Chrome.

Requires flutter build web. Uses synthetic images only; no app account or data.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event, Thread
from urllib.parse import parse_qs, urlparse
import json
import subprocess

ROOT = Path(__file__).resolve().parents[1]
CHROME = Path('/Applications/Google Chrome.app/Contents/MacOS/Google Chrome')


def main():
    completed = Event()
    report = {}

    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass

        def do_GET(self):
            url = urlparse(self.path)
            if url.path == '/report':
                report.update(json.loads(parse_qs(url.query)['result'][0]))
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b'ok')
                completed.set()
                return
            paths = {
                '/': ROOT / 'test/web/trimatrix_worker_smoke.html',
                '/trimatrix_algorithm_test.js': ROOT / 'test/web/trimatrix_algorithm_test.js',
                '/compare_worker.js': ROOT / 'build/web/compare_worker.js',
                '/trimatrix_algorithm.js': ROOT / 'build/web/trimatrix_algorithm.js',
            }
            path = paths.get(url.path)
            if path is None or not path.is_file():
                self.send_error(404)
                return
            self.send_response(200)
            self.send_header('Content-Type', 'text/html' if url.path == '/' else 'text/javascript')
            self.send_header('Cache-Control', 'no-store')
            self.end_headers()
            self.wfile.write(path.read_bytes())
            self.wfile.flush()
            # Keep document load pending until the async worker tests report.
            # --dump-dom then observes the final state, not the initial page.
            if url.path == '/':
                completed.wait(60)

    server = ThreadingHTTPServer(('127.0.0.1', 0), Handler)
    thread = Thread(target=server.serve_forever, daemon=True)
    thread.start()
    try:
        with TemporaryDirectory(prefix='trimatrix-test-') as profile:
            subprocess.run([
                str(CHROME), '--headless', '--disable-gpu', '--no-first-run',
                '--disable-background-networking', f'--user-data-dir={profile}',
                '--dump-dom', f'http://127.0.0.1:{server.server_port}/',
            ], capture_output=True, timeout=70, check=True)
        if not report.get('passed'):
            raise RuntimeError(report.get('error', 'Browser test did not report completion'))
        print(f"PASS: {len(report['tests'])} Trimatrix math and browser Worker tests")
        for name in report['tests']:
            print(f'  {name}')
    finally:
        server.shutdown()
        server.server_close()


if __name__ == '__main__':
    main()
