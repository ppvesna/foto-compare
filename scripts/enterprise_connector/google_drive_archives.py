"""Organization ZIP backend. Google credentials never leave the connector."""
import hashlib
import json
import os
import re
import sqlite3
import stat
import tempfile
from contextlib import contextmanager
from pathlib import Path

DRIVE_FILE_SCOPE = 'https://www.googleapis.com/auth/drive.file'
FOLDER_MIME = 'application/vnd.google-apps.folder'


def organization_marker(organization):
    return hashlib.sha256(organization.encode()).hexdigest()


def validate_owner_credentials(info):
    if (not isinstance(info, dict) or info.get('type') != 'authorized_user' or
            set(info.get('scopes') or []) != {DRIVE_FILE_SCOPE} or
            not all(isinstance(info.get(k), str) and info[k] for k in
                    ('refresh_token', 'client_id', 'client_secret')) or
            info.get('token_uri') != 'https://oauth2.googleapis.com/token'):
        raise ValueError('Owner OAuth requires an offline drive.file-only credential')
    return info


def load_owner_config(path, organization):
    path = Path(path)
    if os.name == 'posix' and stat.S_IMODE(path.stat().st_mode) & 0o077:
        raise ValueError('Owner OAuth configuration must be private (chmod 600)')
    with path.open(encoding='utf-8') as source:
        config = json.load(source)
    if (config.get('organization_id') != organization or
            not re.fullmatch(r'[A-Za-z0-9_-]+', config.get('folder_id') or '')):
        raise ValueError('Owner Drive configuration belongs to another organization')
    validate_owner_credentials(config.get('credentials'))
    return config


class GoogleDriveApi:
    """One independent Drive client per operation (httplib2 is not thread safe)."""

    fields = 'id,name,mimeType,parents,driveId,ownedByMe,trashed,size,sha256Checksum,appProperties'
    folder_fields = ('id,mimeType,driveId,ownedByMe,shared,trashed,appProperties,'
                     'capabilities(canAddChildren,canListChildren)')

    def __init__(self, credentials_file=None, *, owner_info=None):
        # Optional dependencies are only needed with the Google Drive backend.
        import httplib2
        from google_auth_httplib2 import AuthorizedHttp
        from googleapiclient.discovery import build
        from googleapiclient.errors import HttpError
        from googleapiclient.http import MediaFileUpload, MediaIoBaseDownload
        if owner_info is not None:
            from google.oauth2.credentials import Credentials
            credentials = Credentials.from_authorized_user_info(
                validate_owner_credentials(owner_info), scopes=[DRIVE_FILE_SCOPE])
        else:
            from google.oauth2 import service_account
            credentials = service_account.Credentials.from_service_account_file(
                credentials_file, scopes=['https://www.googleapis.com/auth/drive'])
        http = httplib2.Http(timeout=30)
        # Drive uses 308 Resume Incomplete, not a redirect, for resumable uploads.
        http.redirect_codes = http.redirect_codes - {308}
        self.files = build('drive', 'v3',
            http=AuthorizedHttp(credentials, http=http),
            cache_discovery=False).files()
        self.HttpError = HttpError
        self.MediaFileUpload = MediaFileUpload
        self.MediaIoBaseDownload = MediaIoBaseDownload

    def folder(self, folder_id):
        return self.files.get(fileId=folder_id, supportsAllDrives=True,
            fields=self.folder_fields).execute()

    def create_owner_folder(self, organization):
        return self.files.create(body={
            'name': f'Trimatrix — {organization} — Archives',
            'mimeType': FOLDER_MIME,
            'appProperties': {'trimatrixOrganization': organization_marker(organization)},
        }, fields=self.folder_fields, supportsAllDrives=True).execute()

    def generate_id(self):
        return self.files.generateIds(count=1, space='drive', type='files').execute()['ids'][0]

    def get(self, file_id):
        try:
            return self.files.get(fileId=file_id, supportsAllDrives=True,
                                  fields=self.fields).execute()
        except self.HttpError as error:
            if error.resp.status == 404:
                return None
            raise

    def find_archives(self, folder_id, key_hash, drive_id=None):
        # Exact parent and private app property only; do not search by name.
        # Include trashed matches so a lost index cannot resurrect a deleted ZIP.
        if not re.fullmatch(r'[A-Za-z0-9_-]+', folder_id or '') or not re.fullmatch(r'[a-f0-9]{64}', key_hash):
            raise ValueError('Invalid Drive archive lookup')
        params = dict(q=f"'{folder_id}' in parents and appProperties has {{ key='trimatrixKey' and value='{key_hash}' }}",
                      spaces='drive', corpora='drive' if drive_id else 'user',
                      fields=f'nextPageToken,incompleteSearch,files({self.fields})',
                      supportsAllDrives=True, includeItemsFromAllDrives=bool(drive_id), pageSize=100)
        if drive_id:
            params['driveId'] = drive_id
        matches = []
        seen_tokens = set()
        while True:
            page = self.files.list(**params).execute()
            if page.get('incompleteSearch'):
                raise RuntimeError('Drive archive search was incomplete')
            matches.extend(page.get('files', []))
            token = page.get('nextPageToken')
            if not token:
                return matches
            if token in seen_tokens:
                raise RuntimeError('Drive archive search pagination did not complete')
            seen_tokens.add(token)
            params['pageToken'] = token

    def upload(self, file_id, metadata, path, *, exists):
        media = self.MediaFileUpload(str(path), mimetype='application/zip',
                                    chunksize=8 * 1024 * 1024, resumable=True)
        if exists:
            request = self.files.update(fileId=file_id,
                body={k: v for k, v in metadata.items() if k != 'parents'},
                media_body=media, fields=self.fields, supportsAllDrives=True)
        else:
            request = self.files.create(body={**metadata, 'id': file_id},
                media_body=media, fields=self.fields, supportsAllDrives=True)
        result = None
        while result is None:
            _, result = request.next_chunk(num_retries=2)
        return result

    def download(self, file_id, stream):
        request = self.files.get_media(fileId=file_id, supportsAllDrives=True)
        downloader = self.MediaIoBaseDownload(stream, request,
                                              chunksize=8 * 1024 * 1024)
        done = False
        while not done:
            _, done = downloader.next_chunk(num_retries=2)

    def trash(self, file_id):
        self.files.update(fileId=file_id, supportsAllDrives=True,
                          body={'trashed': True}).execute()


class ArchiveRoutes:
    """Persistent exact-key routing, including uploads with lost acknowledgements.

    The Drive ID is reserved before sending any bytes; retries never create a
    second object. Keep this index with the connector's storage root.
    """

    def __init__(self, root):
        self.path = Path(root) / '.trimatrix-drive-archives.sqlite3'

    @contextmanager
    def _db(self):
        db = sqlite3.connect(str(self.path), timeout=30)
        try:
            with db:
                db.execute('CREATE TABLE IF NOT EXISTS routes (key TEXT PRIMARY KEY, '
                           'file_id TEXT NOT NULL, folder_id TEXT NOT NULL)')
                yield db
        finally:
            db.close()

    def get(self, key):
        if not self.path.exists():
            return None
        with self._db() as db:
            return db.execute('SELECT file_id, folder_id FROM routes WHERE key=?',
                              (key,)).fetchone()

    def reserve(self, key, file_id, folder_id):
        with self._db() as db:
            db.execute('INSERT OR IGNORE INTO routes VALUES (?, ?, ?)',
                       (key, file_id, folder_id))
            return db.execute('SELECT file_id, folder_id FROM routes WHERE key=?',
                              (key,)).fetchone()

    def assign_id(self, key, file_id):
        with self._db() as db:
            db.execute("UPDATE routes SET file_id=? WHERE key=? AND file_id=''",
                       (file_id, key))
            return db.execute('SELECT file_id, folder_id FROM routes WHERE key=?',
                              (key,)).fetchone()

    def restore(self, key, route):
        with self._db() as db:
            db.execute('INSERT OR IGNORE INTO routes VALUES (?, ?, ?)', (key, *route))
            db.execute("UPDATE routes SET file_id=?, folder_id=? WHERE key=? AND file_id=''",
                       (*route, key))
            stored = db.execute('SELECT file_id, folder_id FROM routes WHERE key=?',
                                (key,)).fetchone()
            if stored != route:
                raise RuntimeError('Archive route changed during recovery')
            return stored


class GoogleDriveArchiveStore:
    def __init__(self, folder_id, api_factory, *, owner_organization=None):
        if not re.fullmatch(r'[A-Za-z0-9_-]+', folder_id or ''):
            raise ValueError('Configure a Google Drive folder ID')
        self.folder_id = folder_id
        self.api_factory = api_factory
        self.owner_organization = owner_organization

    def check(self):
        self._check_folder(self.api_factory(), self.folder_id)

    def _check_folder(self, api, folder_id):
        folder = api.folder(folder_id)
        caps = folder.get('capabilities', {})
        if (folder.get('id') != folder_id or folder.get('trashed') or
                folder.get('mimeType') != FOLDER_MIME or not caps.get('canAddChildren') or
                not caps.get('canListChildren')):
            raise RuntimeError('Drive folder is unavailable or not writable')
        if self.owner_organization is None:
            if not folder.get('driveId'):
                raise RuntimeError('Shared Drive folder required')
        elif (folder.get('driveId') or folder.get('ownedByMe') is not True or
                folder.get('shared') is not False or
                folder.get('appProperties', {}).get('trimatrixOrganization') !=
                organization_marker(self.owner_organization)):
            raise RuntimeError('Dedicated private organization folder required in owner My Drive')
        return folder

    @staticmethod
    def _key_hash(key):
        return hashlib.sha256(key.encode()).hexdigest()

    def _identity(self, metadata, key, route):
        file_id, folder_id = route
        if (metadata.get('id') != file_id or metadata.get('trashed') or
                metadata.get('mimeType') != 'application/zip' or
                folder_id not in metadata.get('parents', []) or
                (not metadata.get('driveId') if self.owner_organization is None else
                 metadata.get('driveId') or metadata.get('ownedByMe') is not True) or
                metadata.get('appProperties', {}).get('trimatrixKey') != self._key_hash(key)):
            raise RuntimeError('Drive archive identity mismatch')

    def find_routes(self, key):
        api = self.api_factory()
        folder = self._check_folder(api, self.folder_id)
        matches = api.find_archives(self.folder_id, self._key_hash(key), folder.get('driveId'))
        routes = []
        for metadata in matches:
            file_id = metadata.get('id')
            if (not re.fullmatch(r'[A-Za-z0-9_-]+', file_id or '') or
                    metadata.get('mimeType') != 'application/zip' or
                    metadata.get('driveId') != folder.get('driveId')):
                raise RuntimeError('Drive archive search result has invalid identity')
            route = (file_id, self.folder_id)
            self._identity(metadata, key, route)
            routes.append(route)
        return routes

    def reserve(self, routes, key):
        return routes.reserve(key, '', self.folder_id)

    def ensure_id(self, routes, key, route):
        if route[0]:
            return route
        if route[1] != self.folder_id:
            raise RuntimeError('The reserved Drive folder is no longer configured')
        if self.owner_organization is not None:
            self.check()
        return routes.assign_id(key, self.api_factory().generate_id())

    def upload(self, key, route, path, length, digest):
        api = self.api_factory()
        file_id, folder_id = route
        if self.owner_organization is not None:
            self._check_folder(api, folder_id)
        previous = api.get(file_id)
        if previous is not None:
            self._identity(previous, key, route)
            if (previous.get('appProperties', {}).get('trimatrixSha256') == digest and
                    int(previous.get('size', -1)) == length and
                    (previous.get('sha256Checksum') or digest) == digest):
                if not previous.get('sha256Checksum'):
                    with self.open(key, route, length):
                        pass
                return
        elif folder_id != self.folder_id:
            raise RuntimeError('The reserved Drive folder is no longer configured')
        metadata = {'name': Path(key).name, 'parents': [folder_id],
                    'mimeType': 'application/zip',
                    'appProperties': {'trimatrixKey': self._key_hash(key),
                                      'trimatrixSha256': digest}}
        result = api.upload(file_id, metadata, path, exists=previous is not None)
        self._identity(result, key, route)
        if (result.get('appProperties', {}).get('trimatrixSha256') != digest or
                int(result.get('size', -1)) != length or
                (result.get('sha256Checksum') or digest) != digest):
            raise RuntimeError('Drive did not confirm archive integrity')
        if not result.get('sha256Checksum'):
            with self.open(key, route, length):
                pass

    @contextmanager
    def open(self, key, route, max_bytes):
        if not route[0]:
            raise FileNotFoundError('Drive archive has not been uploaded')
        api = self.api_factory()
        if self.owner_organization is not None:
            self._check_folder(api, route[1])
        metadata = api.get(route[0])
        if metadata is None or metadata.get('trashed'):
            raise FileNotFoundError('Drive archive not found')
        self._identity(metadata, key, route)
        size = int(metadata.get('size', -1))
        expected = metadata.get('appProperties', {}).get('trimatrixSha256', '')
        if (not 0 < size <= max_bytes or not re.fullmatch(r'[a-f0-9]{64}', expected) or
                (metadata.get('sha256Checksum') or expected) != expected):
            raise RuntimeError('Invalid Drive archive size or checksum')
        with tempfile.TemporaryFile() as target:
            api.download(route[0], target)
            if target.tell() != size:
                raise RuntimeError('Incomplete Drive archive')
            target.seek(0)
            digest = hashlib.sha256()
            for chunk in iter(lambda: target.read(1024 * 1024), b''):
                digest.update(chunk)
            if digest.hexdigest() != expected:
                raise RuntimeError('Drive archive checksum mismatch')
            target.seek(0)
            yield target

    def delete(self, key, route):
        if not route[0]:
            return
        api = self.api_factory()
        if self.owner_organization is not None:
            self._check_folder(api, route[1])
        metadata = api.get(route[0])
        if metadata is None or metadata.get('trashed'):
            return
        self._identity(metadata, key, route)
        api.trash(route[0])
