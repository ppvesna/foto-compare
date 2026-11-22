#!/usr/bin/env python3
"""Serve a built Flutter app locally, without the development module loader."""
import argparse
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import urlsplit


class PreviewHandler(SimpleHTTPRequestHandler):
    def end_headers(self):
        self.send_header('Cache-Control', 'no-store, max-age=0')
        self.send_header('Pragma', 'no-cache')
        self.send_header('Expires', '0')
        super().end_headers()

    def do_GET(self):
        path = Path(self.translate_path(urlsplit(self.path).path))
        if not path.exists() and not path.suffix:
            self.path = '/index.html'
        super().do_GET()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--port', type=int, default=57469)
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent / 'build' / 'web'
    if not (root / 'index.html').is_file():
        parser.error('Build the web app first: flutter build web --release --no-web-resources-cdn')
    handler = partial(PreviewHandler, directory=str(root))
    server = ThreadingHTTPServer(('127.0.0.1', args.port), handler)
    print(f'Trimatrix preview: http://localhost:{args.port}/', flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        server.server_close()


if __name__ == '__main__':
    main()
