import base64
import hashlib
import io
import os
import zipfile
import json
from pathlib import Path
import tempfile
import threading
import time
import unittest
from urllib.request import Request, urlopen
from urllib.error import HTTPError
from http.server import ThreadingHTTPServer
from server import Connector, make_handler


class ConnectorTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.connector = Connector(secret='synthetic-key-' * 4, audience='https://connector.example.invalid',
            organization='org-test', root=self.directory.name)
        self.key = 'organizations/org-test/jobs/job-test/enterprise-v1-image.png'

    def tearDown(self):
        self.directory.cleanup()

    def ticket(self, kind='storage', operation='upload', **overrides):
        payload = {'v': 1, 'iss': 'trimatrix', 'aud': self.connector.audience, 'org': 'org-test',
            'sub': 'user-test', 'kind': kind, 'op': operation, 'key': self.key,
            'exp': int(time.time()) + 120, 'nonce': 'synthetic-request'}
        payload.update(overrides)
        encoded = base64.urlsafe_b64encode(json.dumps(payload).encode()).decode().rstrip('=')
        return encoded + '.' + self.connector.digest(encoded)

    def test_roundtrip_and_delete(self):
        self.connector.execute('storage', 'upload', self.ticket(), {'key': self.key, 'bytes': base64.b64encode(b'image').decode()})
        result = self.connector.execute('storage', 'download', self.ticket(operation='download'), {'key': self.key})
        self.assertEqual(base64.b64decode(result['bytes']), b'image')
        self.connector.execute('storage', 'delete', self.ticket(operation='delete'), {'key': self.key})
        self.assertFalse(self.connector.path(self.key).exists())

    def test_signed_health_proof(self):
        result = self.connector.execute('storage', 'health', self.ticket(operation='health'), {})
        self.assertEqual(result['proof'], self.connector.digest('trimatrix-connector-v1:synthetic-request:storage'))

    def test_tampering_expiry_and_scope(self):
        for overrides in ({'exp': 1}, {'exp': int(time.time()) + 900}, {'aud': 'https://other.invalid'},
                {'org': 'other-org'}, {'op': 'delete'}, {'kind': 'agent'}, {'iss': 'other'}, {'v': 2}):
            with self.subTest(overrides=overrides), self.assertRaises(PermissionError):
                self.connector.authorize(self.ticket(**overrides), 'storage', 'upload')
        with self.assertRaises(PermissionError):
            self.connector.authorize(self.ticket()[:-1] + 'x', 'storage', 'upload')

    def test_key_swap_rejected(self):
        with self.assertRaises(PermissionError):
            self.connector.execute('storage', 'delete', self.ticket(operation='delete'), {'key': self.key + 'other'})

    def test_paths_reject_traversal_and_symlinks(self):
        for key in ('organizations/other/file', 'organizations/org-test/../escape',
                    'organizations/org-test//file', '/etc/passwd', 'organizations/org-test/a\\b'):
            with self.subTest(key=key), self.assertRaises(PermissionError):
                self.connector.path(key)
        self.connector.path(self.key).parent.mkdir(parents=True)
        link = self.connector.path(self.key).parent / 'link'
        link.symlink_to('/tmp')
        with self.assertRaises(PermissionError):
            self.connector.path('organizations/org-test/jobs/job-test/link/file')

    def test_agent_health_requires_configuration(self):
        with self.assertRaises(RuntimeError):
            self.connector.execute('agent', 'health', self.ticket(kind='agent', operation='health'), {})

    def test_real_http_authorization_and_cors(self):
        server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(self.connector, 'https://app.example.invalid'))
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            url = f'http://127.0.0.1:{server.server_port}/v1/storage/health'
            request = Request(url, data=b'{}', headers={'Authorization': 'Bearer ' + self.ticket(operation='health'),
                'Origin': 'https://app.example.invalid'})
            with urlopen(request) as response:
                self.assertEqual(response.status, 200)
                self.assertEqual(response.headers['Cache-Control'], 'no-store')
            with self.assertRaises(HTTPError) as error:
                urlopen(Request(url, data=b'{}', headers={'Origin': 'https://evil.invalid'}))
            self.assertEqual(error.exception.code, 403)
        finally:
            server.shutdown()
            server.server_close()
            worker.join()

    def test_large_zip_http_roundtrip_sha256_and_failed_replacement(self):
        origin = 'https://app.example.invalid'
        self.key = 'organizations/org-test/jobs/job-test/enterprise-v1-check.zip'
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_STORED) as zip_file:
            zip_file.writestr('protocol.json', '{"id":"synthetic"}')
            zip_file.writestr('sample.bin', os.urandom(32 * 1024 * 1024))
        original = archive.getvalue()
        self.assertGreaterEqual(len(original), 30 * 1024 * 1024)
        sha = hashlib.sha256(original).hexdigest()
        server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(self.connector, origin))
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        url = f'http://127.0.0.1:{server.server_port}/v1/storage/'
        def upload(data, digest, *, key=None, ticket=None):
            return urlopen(Request(url + 'upload-binary', data=data, headers={
                'Authorization': 'Bearer ' + (ticket or self.ticket()),
                'Origin': origin, 'Content-Type': 'application/octet-stream',
                'X-Trimatrix-Key': key or self.key, 'X-Trimatrix-SHA256': digest,
            }), timeout=20)
        def download():
            request = Request(url + 'download', data=json.dumps({'key': self.key}).encode(),
                headers={'Authorization': 'Bearer ' + self.ticket(operation='download'),
                         'Origin': origin, 'Content-Type': 'application/json',
                         'Accept': 'application/octet-stream'})
            with urlopen(request, timeout=20) as response:
                self.assertEqual(response.headers['Content-Type'], 'application/octet-stream')
                self.assertEqual(response.headers['X-Trimatrix-SHA256'], sha)
                self.assertEqual(int(response.headers['Content-Length']), len(original))
                self.assertIn('X-Trimatrix-SHA256', response.headers['Access-Control-Expose-Headers'])
                return response.read()
        try:
            with upload(original, sha) as response:
                self.assertEqual(json.load(response),
                                 {'key': self.key, 'size': len(original), 'sha256': sha})
            # A corrupt replacement and a ticket for another file must not
            # change the committed archive.
            with self.assertRaises(HTTPError) as error:
                upload(b'corrupted replacement', sha).close()
            self.assertEqual(error.exception.code, 400)
            with self.assertRaises(HTTPError) as error:
                upload(b'x', hashlib.sha256(b'x').hexdigest(), key=self.key + '.other').close()
            self.assertEqual(error.exception.code, 403)
            with self.assertRaises(HTTPError) as error:
                upload(b'x', hashlib.sha256(b'x').hexdigest(),
                       ticket=self.ticket(operation='download')).close()
            self.assertEqual(error.exception.code, 403)
            restored = download()
            self.assertEqual(hashlib.sha256(restored).hexdigest(), sha)
            self.assertEqual(len(restored), len(original))
            with zipfile.ZipFile(io.BytesIO(restored)) as zip_file:
                self.assertIsNone(zip_file.testzip())
                self.assertEqual(zip_file.read('protocol.json'), b'{"id":"synthetic"}')
            # Legacy format still works when selected by the old client.
            self.key = 'organizations/org-test/jobs/job-test/legacy.zip'
            headers = {'Authorization': 'Bearer ' + self.ticket(),
                       'Content-Type': 'application/json', 'Origin': origin}
            with urlopen(Request(url + 'upload', data=json.dumps({
                    'key': self.key, 'bytes': base64.b64encode(b'old archive').decode()
                    }).encode(), headers=headers), timeout=20) as response:
                self.assertEqual(response.status, 200)
            headers['Authorization'] = 'Bearer ' + self.ticket(operation='download')
            with urlopen(Request(url + 'download',
                    data=json.dumps({'key': self.key}).encode(), headers=headers), timeout=20) as response:
                self.assertEqual(base64.b64decode(json.load(response)['bytes']), b'old archive')
            print(f'HTTP ZIP: {len(original)} bytes, SHA-256 {sha}, restored SHA-256 identical')
        finally:
            server.shutdown()
            server.server_close()
            worker.join()


if __name__ == '__main__':
    unittest.main()
