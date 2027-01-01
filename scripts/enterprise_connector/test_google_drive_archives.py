import base64
import hashlib
import io
import json
import os
import sys
from pathlib import Path
import tempfile
import threading
import time
import unittest
from types import SimpleNamespace
from unittest.mock import patch
import zipfile
from http.server import ThreadingHTTPServer
from urllib.error import HTTPError
from urllib.request import Request, urlopen

from google_drive_archives import (GoogleDriveApi, GoogleDriveArchiveStore, DRIVE_FILE_SCOPE,
                                   organization_marker, load_owner_config)
from connect_owner_drive import authorize, configure_owner_drive
from server import Connector, make_handler


class FakeDrive:
    """Simulates the Drive API boundary; connector HTTP, routing and hashing are real."""

    def __init__(self, owner_organization=None):
        self.files = {}
        self.data = {}
        self.generated = 0
        self.uploads = 0
        self.offline = False
        self.lose_confirmation = False
        self.corrupt_download = False
        self.writable = True
        self.omit_checksum = False
        self.owner_organization = owner_organization
        self.folder_creations = 0
        self.shared = False

    def folder(self, folder_id):
        if self.offline:
            raise RuntimeError('Drive offline')
        if self.owner_organization is not None:
            return {'id': folder_id, 'ownedByMe': True, 'shared': self.shared,
                    'mimeType': 'application/vnd.google-apps.folder',
                    'appProperties': {'trimatrixOrganization': organization_marker(self.owner_organization)},
                    'capabilities': {'canAddChildren': self.writable, 'canListChildren': True}}
        return {'id': folder_id, 'driveId': 'shared-drive',
                'mimeType': 'application/vnd.google-apps.folder',
                'capabilities': {'canAddChildren': self.writable, 'canListChildren': True}}

    def create_owner_folder(self, organization):
        assert organization == self.owner_organization
        self.folder_creations += 1
        return self.folder(f'owner-folder-{self.folder_creations}')

    def generate_id(self):
        if self.offline:
            raise RuntimeError('Drive offline')
        self.generated += 1
        return f'drive-file-{self.generated}'

    def get(self, file_id):
        if self.offline:
            raise RuntimeError('Drive offline')
        return self.files.get(file_id)

    def find_archives(self, folder_id, key_hash, drive_id=None):
        if self.offline:
            raise RuntimeError('Drive offline')
        return [metadata for metadata in self.files.values()
                if folder_id in metadata.get('parents', []) and
                metadata.get('appProperties', {}).get('trimatrixKey') == key_hash and
                metadata.get('driveId') == drive_id]

    def upload(self, file_id, metadata, path, *, exists):
        assert exists == (file_id in self.files)
        self.uploads += 1
        data = Path(path).read_bytes()
        self.data[file_id] = data
        info = {**metadata, 'id': file_id, 'driveId': 'shared-drive',
                'size': str(len(data)), 'trashed': False}
        if self.owner_organization is not None:
            info.pop('driveId')
            info['ownedByMe'] = True
        if not self.omit_checksum:
            info['sha256Checksum'] = hashlib.sha256(data).hexdigest()
        self.files[file_id] = info
        if self.lose_confirmation:
            raise RuntimeError('Lost upload acknowledgement')
        return info

    def download(self, file_id, stream):
        data = self.data[file_id]
        if self.corrupt_download:
            data = bytes([data[0] ^ 1]) + data[1:]
        stream.write(data)

    def trash(self, file_id):
        self.files[file_id]['trashed'] = True


class DriveArchiveTest(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.api = FakeDrive()
        self.store = GoogleDriveArchiveStore('folder-id', lambda: self.api)
        self.key = 'organizations/org-test/jobs/job-test/enterprise-v1-check.zip'
        self.old = 'organizations/org-test/jobs/job-test/enterprise-v1-old.zip'
        self.connector = self.make_connector('filesystem')

    def make_connector(self, backend, store=True):
        return Connector(secret='synthetic-key-' * 4, audience='https://connector.example.invalid',
                         organization='org-test', root=self.directory.name,
                         archive_backend=backend, drive_store=self.store if store else None)

    def ticket(self, key, operation='upload', organization='org-test'):
        data = {'v': 1, 'iss': 'trimatrix', 'aud': self.connector.audience,
                'org': organization, 'sub': 'employee', 'kind': 'storage',
                'op': operation, 'key': key, 'exp': int(time.time()) + 120,
                'nonce': 'synthetic-request'}
        encoded = base64.urlsafe_b64encode(json.dumps(data).encode()).decode().rstrip('=')
        return encoded + '.' + self.connector.digest(encoded)

    def upload_direct(self, key, data):
        return self.connector.upload_archive(self.ticket(key), key, io.BytesIO(data),
            len(data), hashlib.sha256(data).hexdigest())

    def read_direct(self, key):
        with self.connector.open_archive(self.ticket(key, 'download'), key) as f:
            return f.read()

    def test_resumable_upload_handles_308_without_location(self):
        try:
            import httplib2
            from google.auth.credentials import AnonymousCredentials
            from googleapiclient.discovery import build_from_document
            from googleapiclient.discovery_cache import get_static_doc
        except ModuleNotFoundError as error:
            self.skipTest(f'Install requirements-drive.txt: {error.name}')

        chunk_size = 8 * 1024 * 1024
        path = Path(self.directory.name) / 'resumable.zip'
        path.write_bytes(b'a' * chunk_size + b'b')
        chunks = []

        # Substitute only the wire responses, retaining the real httplib2
        # redirect handling, AuthorizedHttp and SDK resumable upload logic.
        def respond(http, connection, uri, method, body, headers):
            if method == 'POST':
                return httplib2.Response({'status': '200', 'location':
                    'https://drive.example.invalid/session'}), b''
            self.assertEqual(method, 'PUT')
            self.assertEqual(uri, '/session')
            chunks.append((headers['content-range'], body.read()))
            if len(chunks) == 1:
                # Drive's Resume Incomplete response has Range but no Location.
                return httplib2.Response({'status': '308',
                    'range': f'bytes=0-{chunk_size - 1}'}), b''
            return httplib2.Response({'status': '200', 'content-type': 'application/json'}), b'{"id":"resumable-file"}'

        doc = json.loads(get_static_doc('drive', 'v3'))
        doc['rootUrl'] = 'https://drive.example.invalid/'
        doc['baseUrl'] = doc['rootUrl'] + doc['servicePath']
        info = {'type': 'authorized_user', 'client_id': 'synthetic-client',
                'client_secret': 'synthetic-secret', 'refresh_token': 'synthetic-refresh',
                'token_uri': 'https://oauth2.googleapis.com/token', 'scopes': [DRIVE_FILE_SCOPE]}
        with patch.object(httplib2.Http, '_conn_request', autospec=True, side_effect=respond), \
                patch('google.oauth2.credentials.Credentials.from_authorized_user_info',
                   return_value=AnonymousCredentials()), patch('googleapiclient.discovery.build',
                   side_effect=lambda *args, **kwargs: build_from_document(doc, http=kwargs['http'])):
            api = GoogleDriveApi(owner_info=info)
            self.assertEqual(api.upload('resumable-file', {'name': 'resumable.zip'}, path,
                                        exists=False), {'id': 'resumable-file'})
        self.assertEqual(chunks, [(f'bytes 0-{chunk_size - 1}/{chunk_size + 1}', b'a' * chunk_size),
                                  (f'bytes {chunk_size}-{chunk_size}/{chunk_size + 1}', b'b')])

    def test_drive_lookup_exact_query_and_complete_pagination(self):
        api = object.__new__(GoogleDriveApi)
        calls = []
        pages = [{'files': [], 'nextPageToken': 'next'}, {'files': [{'id': 'match'}]}]
        def list_files(**params):
            calls.append(params)
            return SimpleNamespace(execute=lambda: pages.pop(0))
        api.files = SimpleNamespace(list=list_files)
        digest = hashlib.sha256(self.key.encode()).hexdigest()
        self.assertEqual(api.find_archives('folder-id', digest, 'shared-drive'), [{'id': 'match'}])
        self.assertEqual(calls[0]['q'],
            f"'folder-id' in parents and appProperties has {{ key='trimatrixKey' and value='{digest}' }}")
        self.assertEqual(calls[0]['corpora'], 'drive')
        self.assertEqual(calls[0]['driveId'], 'shared-drive')
        self.assertTrue(calls[0]['supportsAllDrives'])
        self.assertTrue(calls[0]['includeItemsFromAllDrives'])
        self.assertEqual(calls[1]['pageToken'], 'next')
        pages.append({'files': [], 'incompleteSearch': True})
        with self.assertRaises(RuntimeError):
            api.find_archives('owner-folder', digest)
        self.assertEqual(calls[-1]['corpora'], 'user')
        self.assertNotIn('driveId', calls[-1])

    def test_lost_index_restores_both_drive_routes_without_duplicates(self):
        owner = FakeDrive(owner_organization='org-test')
        owner_store = GoogleDriveArchiveStore('owner-folder', lambda: owner,
                                               owner_organization='org-test')
        def restart(backend):
            return Connector(secret='synthetic-key-' * 4, audience=self.connector.audience,
                organization='org-test', root=self.directory.name, archive_backend=backend,
                drive_store=self.store, owner_drive_store=owner_store)

        def zip_bytes(label):
            buffer = io.BytesIO()
            with zipfile.ZipFile(buffer, 'w') as archive:
                archive.writestr('protocol.json', json.dumps({'id': label}))
            return buffer.getvalue()

        shared_zip, owner_zip = zip_bytes('shared'), zip_bytes('owner')
        owner_key = self.key.replace('check.zip', 'owner.zip')
        self.upload_direct(self.old, b'legacy local archive')
        self.connector = restart('google-drive')
        self.upload_direct(self.key, shared_zip)
        shared_route = self.connector.archive_routes.get(self.key)
        self.connector = restart('google-drive-owner')
        self.upload_direct(owner_key, owner_zip)
        owner_route = self.connector.archive_routes.get(owner_key)

        # Lose only the test index; keep both remote objects and local files.
        self.connector.archive_routes.path.unlink()
        self.connector = restart('filesystem')
        self.assertIsNone(self.connector.archive_routes.get(self.key))
        # Exercise the actual HTTP connector after restart with an empty index.
        server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(self.connector, 'https://app.example.invalid'))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        url = f'http://127.0.0.1:{server.server_port}/v1/storage/'
        for key, expected, route in ((self.key, shared_zip, shared_route),
                                     (owner_key, owner_zip, owner_route)):
            request = Request(url + 'download', data=json.dumps({'key': key}).encode(),
                headers={'Authorization': 'Bearer ' + self.ticket(key, 'download'),
                         'Content-Type': 'application/json', 'Accept': 'application/octet-stream'})
            with urlopen(request, timeout=20) as response:
                self.assertEqual(response.headers['X-Trimatrix-SHA256'], hashlib.sha256(expected).hexdigest())
                self.assertEqual(response.read(), expected)
            self.assertEqual(self.connector.archive_routes.get(key), route)
            request = Request(url + 'upload-binary', data=expected, headers={
                'Authorization': 'Bearer ' + self.ticket(key),
                'Content-Type': 'application/octet-stream', 'X-Trimatrix-Key': key,
                'X-Trimatrix-SHA256': hashlib.sha256(expected).hexdigest()})
            with urlopen(request, timeout=20) as response:
                self.assertEqual(json.load(response)['key'], key)
        self.assertEqual(self.read_direct(self.old), b'legacy local archive')
        # Also recover when the first request after losing the index is a retry.
        self.connector.archive_routes.path.unlink()
        self.connector = restart('google-drive-owner')
        self.upload_direct(self.key, shared_zip)
        self.upload_direct(owner_key, owner_zip)
        self.assertEqual(self.connector.archive_routes.get(self.key), shared_route)
        self.assertEqual(self.connector.archive_routes.get(owner_key), owner_route)
        self.assertEqual((self.api.generated, owner.generated), (1, 1))
        self.assertEqual((self.api.uploads, owner.uploads), (1, 1))
        self.assertEqual((len(self.api.files), len(owner.files)), (1, 1))

    def test_lost_index_conflict_unavailable_or_corrupt_drive_blocks_creation(self):
        owner = FakeDrive(owner_organization='org-test')
        owner_store = GoogleDriveArchiveStore('owner-folder', lambda: owner,
                                               owner_organization='org-test')
        def restart():
            self.connector = Connector(secret='synthetic-key-' * 4, audience=self.connector.audience,
                organization='org-test', root=self.directory.name, archive_backend='google-drive-owner',
                drive_store=self.store, owner_drive_store=owner_store)

        self.connector = self.make_connector('google-drive')
        data = b'archive bytes'
        self.upload_direct(self.key, data)
        original_route = self.connector.archive_routes.get(self.key)
        self.connector.archive_routes.path.unlink()
        restart()

        def assert_blocked():
            with self.assertRaises(RuntimeError):
                self.read_direct(self.key)
            with self.assertRaises(RuntimeError):
                self.upload_direct(self.key, data)
            route = self.connector.archive_routes.get(self.key)
            self.assertFalse(route and route[0])  # no confirmed route from failed lookup
            self.assertFalse(self.connector.path(self.key).exists())
            self.assertEqual((self.api.generated, owner.generated), (1, 0))
            self.assertEqual((self.api.uploads, owner.uploads), (1, 0))

        # A match in Shared Drive does not permit guessing if owner Drive is offline.
        owner.offline = True
        assert_blocked()
        owner.offline = False
        # A second exact match in a different configured Drive is ambiguous.
        original = self.api.files[original_route[0]]
        duplicate = {**original, 'id': 'duplicate', 'parents': ['owner-folder'],
                     'ownedByMe': True}
        duplicate.pop('driveId')
        owner.files['duplicate'] = duplicate
        owner.data['duplicate'] = data
        assert_blocked()
        owner.files.clear()
        owner.data.clear()
        # Never trust a search result that does not actually belong to its
        # configured folder, even if it carries the expected private key.
        foreign = {**duplicate, 'parents': ['personal-folder']}
        with patch.object(owner, 'find_archives', return_value=[foreign]):
            assert_blocked()
        # Even a unique result must pass an actual content checksum check.
        self.api.corrupt_download = True
        assert_blocked()
        self.api.corrupt_download = False
        self.assertEqual(self.read_direct(self.key), data)
        self.upload_direct(self.key, data)
        self.assertEqual(self.connector.archive_routes.get(self.key), original_route)
        self.assertEqual((self.api.uploads, owner.uploads), (1, 0))

    def test_large_http_zip_retry_and_old_file_after_backend_switch(self):
        self.upload_direct(self.old, b'previous local ZIP')
        self.connector = self.make_connector('google-drive')
        self.connector.execute('storage', 'health', self.ticket('', 'health'), {})
        archive = io.BytesIO()
        with zipfile.ZipFile(archive, 'w', compression=zipfile.ZIP_STORED) as z:
            z.writestr('protocol.json', '{"id":"synthetic"}')
            z.writestr('sample.bin', b'x' * (32 * 1024 * 1024))
        data = archive.getvalue()
        digest = hashlib.sha256(data).hexdigest()
        server = ThreadingHTTPServer(('127.0.0.1', 0), make_handler(self.connector, 'https://app.example.invalid'))
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.server_close)
        self.addCleanup(server.shutdown)
        url = f'http://127.0.0.1:{server.server_port}/v1/storage/'

        def upload(key=self.key, ticket=None, payload=data):
            return urlopen(Request(url + 'upload-binary', data=payload, headers={
                'Authorization': 'Bearer ' + (ticket or self.ticket(key)),
                'Content-Type': 'application/octet-stream',
                'X-Trimatrix-Key': key, 'X-Trimatrix-SHA256': hashlib.sha256(payload).hexdigest()}), timeout=20)

        def download():
            return urlopen(Request(url + 'download', data=json.dumps({'key': self.key}).encode(),
                headers={'Authorization': 'Bearer ' + self.ticket(self.key, 'download'),
                         'Content-Type': 'application/json', 'Accept': 'application/octet-stream'}), timeout=20)

        self.api.lose_confirmation = True
        with self.assertRaises(HTTPError) as error:
            upload()
        self.assertEqual(error.exception.code, 502)
        self.assertFalse(self.connector.path(self.key).exists())
        self.api.lose_confirmation = False
        with upload() as response:
            self.assertEqual(json.load(response), {'key': self.key, 'size': len(data), 'sha256': digest})
        self.assertEqual(self.api.generated, 1)
        self.assertEqual(self.api.uploads, 1)
        with download() as response:
            self.assertEqual(response.headers['X-Trimatrix-SHA256'], digest)
            self.assertEqual(hashlib.sha256(response.read()).hexdigest(), digest)
        self.api.corrupt_download = True
        with self.assertRaises(HTTPError) as error:
            download()
        self.assertEqual(error.exception.code, 502)
        self.api.corrupt_download = False
        with self.assertRaises(HTTPError) as error:
            upload(key=self.key + '.other', ticket=self.ticket(self.key), payload=b'x')
        self.assertEqual(error.exception.code, 403)
        self.assertEqual(self.api.uploads, 1)
        # Restart, then switch defaults. Existing Drive IDs and local archives remain readable.
        self.connector = self.make_connector('filesystem')
        self.assertEqual(hashlib.sha256(self.read_direct(self.key)).hexdigest(), digest)
        self.assertEqual(self.read_direct(self.old), b'previous local ZIP')
        self.api.offline = True
        with self.assertRaises(RuntimeError):
            self.upload_direct(self.key, data)
        self.assertFalse(self.connector.path(self.key).exists())
        self.api.offline = False
        self.connector = self.make_connector('filesystem', store=False)
        with self.assertRaises(RuntimeError):
            self.read_direct(self.key)
        self.assertEqual(self.read_direct(self.old), b'previous local ZIP')

    def test_health_requires_writable_shared_drive_and_scope(self):
        self.connector = self.make_connector('google-drive')
        self.api.writable = False
        with self.assertRaises(RuntimeError):
            self.connector.execute('storage', 'health', self.ticket('', 'health'), {})
        with self.assertRaises(PermissionError):
            self.connector.upload_archive(self.ticket(self.key, organization='other-org'),
                self.key, io.BytesIO(b'x'), 1, hashlib.sha256(b'x').hexdigest())
        self.assertEqual(self.api.generated, 0)

    def test_failed_first_drive_request_retains_provider_on_retry(self):
        self.connector = self.make_connector('google-drive')
        self.api.offline = True
        with self.assertRaises(RuntimeError):
            self.upload_direct(self.key, b'new archive')
        self.connector = self.make_connector('filesystem')
        with self.assertRaises(RuntimeError):
            self.upload_direct(self.key, b'new archive')
        self.assertFalse(self.connector.path(self.key).exists())
        self.api.offline = False
        self.upload_direct(self.key, b'new archive')
        self.assertEqual(self.read_direct(self.key), b'new archive')
        self.assertEqual(self.api.generated, 1)

    def test_missing_drive_checksum_readback_and_legacy_json(self):
        self.connector = self.make_connector('google-drive')
        self.api.omit_checksum = True
        body = {'key': self.key, 'bytes': base64.b64encode(b'ZIP').decode()}
        self.connector.execute('storage', 'upload', self.ticket(self.key), body)
        restored = self.connector.execute('storage', 'download', self.ticket(self.key, 'download'), {'key': self.key})
        self.assertEqual(base64.b64decode(restored['bytes']), b'ZIP')
        self.connector.execute('storage', 'delete', self.ticket(self.key, 'delete'), {'key': self.key})
        with self.assertRaises(FileNotFoundError):
            self.read_direct(self.key)
        self.assertTrue(self.api.files['drive-file-1']['trashed'])
        self.assertFalse(self.connector.path(self.key).exists())

    def test_nonarchive_assets_and_existing_zip_keep_local_provider(self):
        self.upload_direct(self.old, b'previous')
        self.connector = self.make_connector('google-drive')
        self.upload_direct(self.old, b'updated old')
        key = 'organizations/org-test/jobs/job-test/references/reference.png'
        self.connector.execute('storage', 'upload', self.ticket(key),
            {'key': key, 'bytes': base64.b64encode(b'photo').decode()})
        self.assertEqual(self.connector.path(key).read_bytes(), b'photo')
        self.assertEqual(self.read_direct(self.old), b'updated old')
        self.assertEqual(self.api.generated, 0)

    def test_owner_oauth_configuration_is_private_scoped_and_reusable(self):
        owner = FakeDrive(owner_organization='org-test')
        info = {'type': 'authorized_user', 'client_id': 'synthetic-client',
                'client_secret': 'synthetic-secret', 'refresh_token': 'synthetic-refresh',
                'token_uri': 'https://oauth2.googleapis.com/token',
                'scopes': [DRIVE_FILE_SCOPE], 'token': 'temporary-access-token'}
        output = Path(self.directory.name) / 'owner.json'
        with self.assertRaises(ValueError):
            configure_owner_drive(output, 'org-test',
                {**info, 'scopes': ['https://www.googleapis.com/auth/drive']}, lambda: owner)
        self.assertEqual(owner.folder_creations, 0)
        folder = configure_owner_drive(output, 'org-test', info, lambda: owner)
        self.assertEqual(folder, 'owner-folder-1')
        config = load_owner_config(output, 'org-test')
        self.assertEqual(config['credentials']['scopes'], [DRIVE_FILE_SCOPE])
        self.assertNotIn('token', config['credentials'])
        self.assertEqual(output.stat().st_mode & 0o777, 0o600)
        with self.assertRaises(ValueError):
            load_owner_config(output, 'other-org')
        with self.assertRaises(FileExistsError):
            configure_owner_drive(output, 'org-test', info, lambda: owner)
        renewed = output.with_name('renewed.json')
        self.assertEqual(configure_owner_drive(renewed, 'org-test', info, lambda: owner, folder), folder)
        self.assertEqual(owner.folder_creations, 1)
        os.chmod(renewed, 0o644)
        with self.assertRaises(ValueError):
            load_owner_config(renewed, 'org-test')

    def test_owner_authorization_requests_only_drive_file_and_offline_consent(self):
        client = Path(self.directory.name) / 'desktop.json'
        client.write_text(json.dumps({'installed': {}}))
        info = {'client_id': 'synthetic-client', 'client_secret': 'synthetic-secret',
                'refresh_token': 'synthetic-refresh',
                'token_uri': 'https://oauth2.googleapis.com/token'}
        calls = []
        granted = [DRIVE_FILE_SCOPE]
        def run_local_server(**kwargs):
            calls.append(kwargs)
            return SimpleNamespace(granted_scopes=granted, scopes=granted,
                                   to_json=lambda: json.dumps(info))
        def from_client_config(config, **kwargs):
            calls.append(kwargs)
            return SimpleNamespace(run_local_server=run_local_server)
        module = SimpleNamespace(InstalledAppFlow=SimpleNamespace(from_client_config=from_client_config))
        with patch.dict(sys.modules, {'google_auth_oauthlib.flow': module}):
            authorized = authorize(client)
            self.assertEqual(authorized['scopes'], [DRIVE_FILE_SCOPE])
            self.assertEqual(calls[0], {'scopes': [DRIVE_FILE_SCOPE], 'autogenerate_code_verifier': True})
            self.assertEqual(calls[1]['host'], '127.0.0.1')
            self.assertEqual(calls[1]['access_type'], 'offline')
            self.assertEqual(calls[1]['prompt'], 'consent')
            self.assertEqual(calls[1]['include_granted_scopes'], 'false')
            granted.append('https://www.googleapis.com/auth/drive')
            with self.assertRaises(ValueError):
                authorize(client)

    def test_owner_drive_and_shared_drive_keep_distinct_routes_and_private_folder(self):
        self.upload_direct(self.old, b'local ZIP')
        self.connector = self.make_connector('google-drive')
        self.upload_direct(self.key, b'Shared Drive ZIP')
        owner = FakeDrive(owner_organization='org-test')
        owner_store = GoogleDriveArchiveStore('owner-folder-1', lambda: owner,
                                               owner_organization='org-test')
        def connector(backend):
            return Connector(secret='synthetic-key-' * 4, audience=self.connector.audience,
                organization='org-test', root=self.directory.name, archive_backend=backend,
                drive_store=self.store, owner_drive_store=owner_store)
        self.connector = connector('google-drive-owner')
        self.connector.execute('storage', 'health', self.ticket('', 'health'), {})
        new_key = self.key.replace('check.zip', 'owner.zip')
        owner.lose_confirmation = True
        with self.assertRaises(RuntimeError):
            self.upload_direct(new_key, b'owner archive')
        owner.lose_confirmation = False
        self.upload_direct(new_key, b'owner archive')
        self.assertEqual(owner.uploads, 1)
        self.assertEqual(owner.generated, 1)
        self.assertEqual(self.read_direct(new_key), b'owner archive')
        self.assertEqual(self.read_direct(self.key), b'Shared Drive ZIP')
        self.assertEqual(self.read_direct(self.old), b'local ZIP')
        self.connector = connector('google-drive')
        self.assertEqual(self.read_direct(new_key), b'owner archive')
        owner.offline = True
        with self.assertRaises(RuntimeError):
            self.upload_direct(new_key, b'owner archive')
        self.assertFalse(self.connector.path(new_key).exists())
        self.assertEqual(self.api.uploads, 1)
        owner.offline = False
        # A foreign folder/organization or personal file cannot be used even
        # if the OAuth client has previously accessed it.
        owner.shared = True
        with self.assertRaises(RuntimeError):
            self.read_direct(new_key)
        owner.shared = False
        owner.owner_organization = 'other-org'
        with self.assertRaises(RuntimeError):
            self.read_direct(new_key)
        owner.owner_organization = 'org-test'
        owner.files['drive-file-1']['parents'] = ['personal-folder']
        with self.assertRaises(RuntimeError):
            self.read_direct(new_key)
        with self.assertRaises(RuntimeError):
            self.connector.execute('storage', 'delete', self.ticket(new_key, 'delete'), {'key': new_key})
        self.assertFalse(owner.files['drive-file-1']['trashed'])
        self.assertEqual(self.read_direct(self.key), b'Shared Drive ZIP')


if __name__ == '__main__':
    unittest.main()
