#!/usr/bin/env python3
"""Trimatrix Enterprise connector v1. Run behind an HTTPS reverse proxy.
No platform JWT or provider credential is accepted from a browser.
"""
import base64
import hashlib
import hmac
import io
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import threading
import time
from contextlib import contextmanager, ExitStack
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.request import Request, build_opener, HTTPRedirectHandler
from google_drive_archives import (ArchiveRoutes, GoogleDriveApi, GoogleDriveArchiveStore,
                                   load_owner_config)

MAX_BODY = 24 * 1024 * 1024
MAX_ARCHIVE = 256 * 1024 * 1024
CHUNK = 1024 * 1024


class Connector:
    def __init__(self, *, secret, audience, organization, root, agent_url='', agent_token='',
                 archive_backend='filesystem', drive_store=None, owner_drive_store=None):
        if len(secret) < 32 or not audience.startswith('https://') or not organization:
            raise ValueError('Configure secret (32+ characters), HTTPS URL and organization')
        self.secret = secret.encode()
        self.audience = audience.rstrip('/')
        self.organization = organization
        self.root = Path(root).resolve()
        self.root.mkdir(parents=True, exist_ok=True)
        if archive_backend not in ('filesystem', 'google-drive', 'google-drive-owner') or (
                archive_backend == 'google-drive' and drive_store is None) or (
                archive_backend == 'google-drive-owner' and owner_drive_store is None):
            raise ValueError('Configure the archive backend and Drive credentials')
        if (owner_drive_store is not None and owner_drive_store.owner_organization != organization) or (
                drive_store is not None and drive_store.owner_organization is not None):
            raise ValueError('Drive backend does not match the organization or credential type')
        if (drive_store is not None and owner_drive_store is not None and
                drive_store.folder_id == owner_drive_store.folder_id):
            raise ValueError('Shared Drive and owner Drive must use distinct folders')
        self.archive_backend = archive_backend
        self.drive_store = drive_store
        self.owner_drive_store = owner_drive_store
        self.archive_routes = ArchiveRoutes(self.root)
        self.archive_locks = [threading.Lock() for _ in range(64)]
        self.agent_url = agent_url
        self.agent_token = agent_token

    def digest(self, value):
        return hmac.new(self.secret, value.encode(), hashlib.sha256).hexdigest()

    def authorize(self, ticket, kind, operation):
        encoded, signature = ticket.split('.')
        if not hmac.compare_digest(self.digest(encoded), signature):
            raise PermissionError('Invalid signature')
        payload = json.loads(base64.urlsafe_b64decode(encoded + '=' * (-len(encoded) % 4)))
        if (payload.get('v') != 1 or payload.get('iss') != 'trimatrix'
                or payload.get('aud') != self.audience or payload.get('org') != self.organization
                or payload.get('kind') != kind or payload.get('op') != operation
                or not isinstance(payload.get('exp'), int)
                or not time.time() <= payload['exp'] <= time.time() + 125
                or not payload.get('sub') or not payload.get('nonce')):
            raise PermissionError('Expired or mismatched ticket')
        return payload

    def path(self, key):
        if not isinstance(key, str) or not key.startswith('organizations/' + self.organization + '/'):
            raise PermissionError('Invalid organization path')
        segments = key.split('/')
        if any(s in ('.', '..') or not re.fullmatch(r'[A-Za-z0-9._-]+', s) for s in segments):
            raise PermissionError('Invalid path segment')
        path = self.root.joinpath(*segments)
        # Reject symlinks, including dangling links, before resolution.
        for parent in (path, *path.parents):
            if parent == self.root:
                break
            if parent.is_symlink():
                raise PermissionError('Symlink paths are prohibited')
        if not path.resolve().is_relative_to(self.root):
            raise PermissionError('Path leaves storage root')
        return path

    def archive_path(self, ticket, operation, key):
        payload = self.authorize(ticket, 'storage', operation)
        if key != payload.get('key'):
            raise PermissionError('Ticket does not cover this asset')
        path = self.path(payload['key'])
        if path.suffix.lower() != '.zip':
            raise PermissionError('Binary transport is for ZIP archives')
        return path

    def archive_lock(self, key):
        return self.archive_locks[hash(key) % len(self.archive_locks)]

    def require_drive(self, route=None):
        if route is None:
            store = self.owner_drive_store if self.archive_backend == 'google-drive-owner' else self.drive_store
        else:
            # Route by the originally reserved folder, not the current default.
            store = next((candidate for candidate in (self.drive_store, self.owner_drive_store)
                          if candidate is not None and candidate.folder_id == route[1]), None)
        if store is None:
            raise RuntimeError('Google Drive archive backend is unavailable')
        return store

    def find_drive_archive(self, key):
        # Search every configured provider before deciding that a key is new.
        # An unavailable provider or ambiguous result is never a cache miss.
        matches = []
        for store in (self.drive_store, self.owner_drive_store):
            if store is not None:
                matches.extend((store, route) for route in store.find_routes(key))
        if len(matches) > 1:
            raise RuntimeError('Ambiguous Drive archive route')
        return matches[0] if matches else None

    @contextmanager
    def open_archive(self, ticket, key):
        path = self.archive_path(ticket, 'download', key)
        with ExitStack() as resources:
            with self.archive_lock(key):
                route = self.archive_routes.get(key)
                found = (self.find_drive_archive(key)
                         if (route is None or not route[0]) and not path.exists() else None)
                if found is not None:
                    store, route = found
                    # The verified download is also the response body; do not
                    # fetch the large ZIP a second time just to restore SQLite.
                    source = resources.enter_context(store.open(key, route, MAX_ARCHIVE))
                    self.archive_routes.restore(key, route)
                elif route is not None:
                    source = resources.enter_context(self.require_drive(route).open(key, route, MAX_ARCHIVE))
                else:
                    source = resources.enter_context(path.open('rb'))
            yield source

    def upload_archive(self, ticket, key, stream, length, expected):
        path = self.archive_path(ticket, 'upload', key)
        if not 0 < length <= MAX_ARCHIVE or not re.fullmatch(r'[a-f0-9]{64}', expected or ''):
            raise ValueError('Invalid archive size or SHA-256')
        path.parent.mkdir(parents=True, exist_ok=True)
        temporary = None
        digest = hashlib.sha256()
        try:
            with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as target:
                temporary = target.name
                remaining = length
                while remaining:
                    chunk = stream.read(min(CHUNK, remaining))
                    if not chunk:
                        raise ValueError('Incomplete archive')
                    target.write(chunk)
                    digest.update(chunk)
                    remaining -= len(chunk)
                if not hmac.compare_digest(digest.hexdigest(), expected):
                    raise ValueError('Archive SHA-256 mismatch')
                target.flush()
                os.fsync(target.fileno())
            # Existing local archives retain their provider. A Drive route is
            # reserved before upload and never falls back to local storage.
            with self.archive_lock(key):
                route = self.archive_routes.get(key)
                if route is None and not path.exists() and self.archive_backend != 'filesystem':
                    route = self.require_drive().reserve(self.archive_routes, key)
                if (route is None or not route[0]) and not path.exists():
                    found = self.find_drive_archive(key)
                    if found is not None:
                        store, recovered = found
                        # Rebuild the route only after checking the actual bytes.
                        with store.open(key, recovered, MAX_ARCHIVE):
                            route = self.archive_routes.restore(key, recovered)
                if route is not None:
                    drive = self.require_drive(route)
                    route = drive.ensure_id(self.archive_routes, key, route)
                    drive.upload(key, route, temporary, length, digest.hexdigest())
                else:
                    os.replace(temporary, path)
        finally:
            if temporary is not None and os.path.exists(temporary):
                os.unlink(temporary)
        return {'key': key, 'size': length, 'sha256': digest.hexdigest()}

    def execute(self, kind, operation, ticket, body):
        payload = self.authorize(ticket, kind, operation)
        if operation == 'health':
            if kind == 'agent' and not self.agent_url:
                raise RuntimeError('Agent adapter is not configured')
            if kind == 'storage' and self.archive_backend != 'filesystem':
                self.require_drive().check()
            return {'protocol': 'trimatrix-connector-v1',
                    'proof': self.digest('trimatrix-connector-v1:' + payload['nonce'] + ':' + kind)}
        if kind == 'storage' and operation in ('upload', 'download', 'delete'):
            if body.get('key') != payload.get('key'):
                raise PermissionError('Ticket does not cover this asset')
            path = self.path(payload['key'])
            if path.suffix.lower() == '.zip':
                key = payload['key']
                if operation == 'upload':
                    data = base64.b64decode(body['bytes'], validate=True)
                    return self.upload_archive(ticket, key, io.BytesIO(data), len(data),
                                               hashlib.sha256(data).hexdigest())
                if operation == 'download':
                    with self.open_archive(ticket, key) as source:
                        if os.fstat(source.fileno()).st_size > MAX_BODY * 3 // 4:
                            raise ValueError('Asset exceeds transfer limit')
                        return {'bytes': base64.b64encode(source.read()).decode()}
                with self.archive_lock(key):
                    route = self.archive_routes.get(key)
                    if route is not None:
                        self.require_drive(route).delete(key, route)
                    else:
                        path.unlink(missing_ok=True)
                return {'deleted': True}
            if operation == 'upload':
                data = base64.b64decode(body['bytes'], validate=True)
                path.parent.mkdir(parents=True, exist_ok=True)
                # Dedicated OS account/root: do not allow other processes to mutate paths.
                with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as target:
                    temporary = target.name
                    target.write(data)
                try:
                    os.replace(temporary, path)
                finally:
                    if os.path.exists(temporary):
                        os.unlink(temporary)
                return {'key': payload['key'], 'size': len(data)}
            if operation == 'download':
                if path.stat().st_size > MAX_BODY * 3 // 4:
                    raise ValueError('Asset exceeds transfer limit')
                return {'bytes': base64.b64encode(path.read_bytes()).decode()}
            path.unlink(missing_ok=True)
            return {'deleted': True}
        if kind == 'agent' and operation == 'compare':
            if not self.agent_url.startswith('https://'):
                raise RuntimeError('Configure an HTTPS agent adapter')
            # This URL/key belongs to IT. It must implement the documented AI JSON contract.
            request = Request(self.agent_url, data=json.dumps(body).encode(), method='POST',
                              headers={'Content-Type': 'application/json',
                                       'Authorization': 'Bearer ' + self.agent_token,
                                       'Idempotency-Key': payload['nonce']})
            class NoRedirect(HTTPRedirectHandler):
                def redirect_request(self, *args, **kwargs):
                    return None
            with build_opener(NoRedirect).open(request, timeout=110) as response:
                result = json.loads(response.read(MAX_BODY + 1))
            analysis = result.get('analysis')
            if not isinstance(analysis, dict) or not isinstance(analysis.get('summary'), str):
                raise ValueError('Agent returned invalid analysis')
            return {'analysis': analysis}
        raise PermissionError('Unsupported operation')


def make_handler(connector, allowed_origin):
    class Handler(BaseHTTPRequestHandler):
        def log_message(self, *_):
            pass  # Never log Authorization headers or image bodies.

        def reply(self, status, data):
            content = json.dumps(data).encode()
            self.send_response(status)
            self.send_header('Content-Type', 'application/json')
            self.send_header('Cache-Control', 'no-store')
            self.send_header('Content-Length', str(len(content)))
            self.send_header('Access-Control-Allow-Origin', allowed_origin)
            self.send_header('Vary', 'Origin')
            self.end_headers()
            self.wfile.write(content)

        def do_OPTIONS(self):
            self.send_response(204)
            self.send_header('Access-Control-Allow-Origin', allowed_origin)
            self.send_header('Access-Control-Allow-Methods', 'POST, OPTIONS')
            self.send_header('Access-Control-Allow-Headers',
                             'Authorization, Content-Type, X-Trimatrix-Key, X-Trimatrix-SHA256')
            self.end_headers()

        def reply_archive(self, ticket, body):
            # Open once: a concurrent atomic replacement cannot change the
            # bytes associated with this file descriptor between hash and send.
            with connector.open_archive(ticket, body.get('key')) as source:
                size = os.fstat(source.fileno()).st_size
                if not 0 < size <= MAX_ARCHIVE:
                    self.reply(413, {'error': 'Archive exceeds transfer limit'})
                    return
                digest = hashlib.sha256()
                for chunk in iter(lambda: source.read(CHUNK), b''):
                    digest.update(chunk)
                source.seek(0)
                self.send_response(200)
                self.send_header('Content-Type', 'application/octet-stream')
                self.send_header('Content-Length', str(size))
                self.send_header('X-Trimatrix-SHA256', digest.hexdigest())
                self.send_header('Cache-Control', 'no-store')
                self.send_header('Access-Control-Allow-Origin', allowed_origin)
                self.send_header('Access-Control-Expose-Headers', 'X-Trimatrix-SHA256, Content-Length')
                self.send_header('Vary', 'Origin, Accept')
                self.end_headers()
                try:
                    shutil.copyfileobj(source, self.wfile, CHUNK)
                except (BrokenPipeError, ConnectionResetError, TimeoutError):
                    self.close_connection = True

        def do_POST(self):
            if self.headers.get('Origin') not in (None, allowed_origin):
                self.reply(403, {'error': 'Origin denied'})
                return
            try:
                length = int(self.headers.get('Content-Length', '0'))
                binary_upload = self.path == '/v1/storage/upload-binary'
                if not 0 < length <= (MAX_ARCHIVE if binary_upload else MAX_BODY):
                    self.reply(413, {'error': 'Body exceeds limit'})
                    return
                header = self.headers.get('Authorization', '')
                if binary_upload:
                    if not header.startswith('Bearer '):
                        raise PermissionError('Ticket required')
                    if self.headers.get_content_type() != 'application/octet-stream':
                        self.reply(415, {'error': 'Binary archive required'})
                        return
                    self.connection.settimeout(120)
                    result = connector.upload_archive(header[7:],
                        self.headers.get('X-Trimatrix-Key'), self.rfile, length,
                        self.headers.get('X-Trimatrix-SHA256'))
                    self.reply(200, result)
                    return
                match = re.fullmatch(r'/v1/(storage|agent)/(health|upload|download|delete|compare)', self.path)
                if not match:
                    self.reply(404, {'error': 'Unknown endpoint'})
                    return
                header = self.headers.get('Authorization', '')
                if not header.startswith('Bearer '):
                    raise PermissionError('Ticket required')
                body = json.loads(self.rfile.read(length))
                if (match.groups() == ('storage', 'download') and
                        self.headers.get('Accept') == 'application/octet-stream'):
                    self.reply_archive(header[7:], body)
                    return
                result = connector.execute(*match.groups(), header[7:], body)
                self.reply(200, result)
            except PermissionError:
                self.reply(403, {'error': 'Connector access denied'})
            except FileNotFoundError:
                self.reply(404, {'error': 'Asset not found'})
            except (ValueError, KeyError, TypeError):
                self.reply(400, {'error': 'Invalid connector request or result'})
            except Exception:
                self.reply(502, {'error': 'Enterprise service unavailable'})
    return Handler


if __name__ == '__main__':
    organization = os.environ['TRIMATRIX_ORGANIZATION_ID']
    credentials = os.environ.get('TRIMATRIX_GOOGLE_DRIVE_CREDENTIALS_FILE', '')
    folder_id = os.environ.get('TRIMATRIX_GOOGLE_DRIVE_FOLDER_ID', '')
    if bool(credentials) != bool(folder_id):
        raise ValueError('Configure both Google Drive credentials and folder ID')
    drive_store = (GoogleDriveArchiveStore(folder_id, lambda: GoogleDriveApi(credentials))
                   if credentials else None)
    owner_config_path = os.environ.get('TRIMATRIX_OWNER_DRIVE_CONFIG_FILE', '')
    owner_config = load_owner_config(owner_config_path, organization) if owner_config_path else None
    owner_drive_store = (GoogleDriveArchiveStore(owner_config['folder_id'],
        lambda: GoogleDriveApi(owner_info=owner_config['credentials']),
        owner_organization=organization) if owner_config else None)
    connector = Connector(secret=os.environ['TRIMATRIX_CONNECTOR_SECRET'],
        audience=os.environ['TRIMATRIX_CONNECTOR_URL'], organization=organization,
        root=os.environ['TRIMATRIX_STORAGE_ROOT'], agent_url=os.environ.get('TRIMATRIX_AGENT_URL', ''),
        agent_token=os.environ.get('TRIMATRIX_AGENT_TOKEN', ''),
        archive_backend=os.environ.get('TRIMATRIX_ARCHIVE_BACKEND', 'filesystem'),
        drive_store=drive_store, owner_drive_store=owner_drive_store)
    ThreadingHTTPServer(('127.0.0.1', int(os.environ.get('PORT', '8090'))),
        make_handler(connector, os.environ['TRIMATRIX_APP_ORIGIN'])).serve_forever()
