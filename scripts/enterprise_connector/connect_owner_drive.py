#!/usr/bin/env python3
"""One-time OAuth enrollment by the organization owner on a trusted desktop.

Uses a separate Desktop OAuth client and the drive.file scope only. The output
is a private connector configuration, not a browser token or a personal login.
"""
import argparse
import json
import os
import sys
from pathlib import Path

from google_drive_archives import (DRIVE_FILE_SCOPE, GoogleDriveApi,
                                   GoogleDriveArchiveStore, validate_owner_credentials)


def validate_output(output):
    output = Path(output)
    if os.path.lexists(output):
        raise FileExistsError('Refusing to overwrite an existing connector configuration')
    if not output.parent.is_dir():
        raise ValueError('Specify an existing private directory for the configuration')
    if any((parent / '.git').exists() for parent in output.resolve().parents):
        raise ValueError('Keep the OAuth configuration outside Git repositories')
    return output


def configure_owner_drive(output, organization, credentials, api_factory, folder_id=None):
    """Create (or re-authorize) the dedicated folder; never overwrite credentials."""
    output = validate_output(output)
    if not organization:
        raise ValueError('Specify the organization ID')
    validate_owner_credentials(credentials)
    if folder_id is None:
        folder_id = api_factory().create_owner_folder(organization)['id']
    store = GoogleDriveArchiveStore(folder_id, api_factory, owner_organization=organization)
    store.check()
    # Persist only the refresh credential; the connector obtains fresh access tokens.
    credentials = {k: credentials[k] for k in
                   ('type', 'refresh_token', 'client_id', 'client_secret', 'scopes', 'token_uri')}
    config = {'organization_id': organization, 'folder_id': folder_id,
              'credentials': credentials}
    fd = os.open(output, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600)
    try:
        with os.fdopen(fd, 'w', encoding='utf-8') as target:
            json.dump(config, target)
            target.write('\n')
            target.flush()
            os.fsync(target.fileno())
    except BaseException:
        output.unlink(missing_ok=True)
        raise
    return folder_id


def authorize(client_path):
    with open(client_path, encoding='utf-8') as source:
        client = json.load(source)
    if 'installed' not in client:
        raise ValueError('Use a separate Google Desktop OAuth client JSON')
    from google_auth_oauthlib.flow import InstalledAppFlow
    flow = InstalledAppFlow.from_client_config(client, scopes=[DRIVE_FILE_SCOPE],
                                               autogenerate_code_verifier=True)
    # Local loopback callback with OAuth state validation and PKCE. No public
    # connector callback, no implicit grant, no tokens in the Trimatrix UI.
    credentials = flow.run_local_server(host='127.0.0.1', port=0,
        prompt='consent', access_type='offline', include_granted_scopes='false')
    granted = credentials.granted_scopes or credentials.scopes or []
    if set(granted) != {DRIVE_FILE_SCOPE}:
        raise ValueError('Google granted unexpected permissions')
    info = json.loads(credentials.to_json())
    info['type'] = 'authorized_user'
    info['scopes'] = list(granted)
    return validate_owner_credentials(info)


def main():
    parser = argparse.ArgumentParser(description='Connect a private Trimatrix organization folder in owner My Drive')
    parser.add_argument('--client', required=True, help='Separate Desktop OAuth client JSON (not a token)')
    parser.add_argument('--organization', required=True, help='Organization ID in Trimatrix')
    parser.add_argument('--output', required=True, help='New private configuration file outside the repository')
    parser.add_argument('--existing-folder', help='Reauthorize the exact dedicated folder with the same OAuth client')
    args = parser.parse_args()
    try:
        validate_output(args.output)
    except (ValueError, FileExistsError) as error:
        parser.error(str(error))
    try:
        credentials = authorize(args.client)
        folder = configure_owner_drive(args.output, args.organization, credentials,
            lambda: GoogleDriveApi(owner_info=credentials), args.existing_folder)
    except Exception as error:
        # Provider exceptions may contain credentials or request details.
        print(f'Owner Drive setup failed ({type(error).__name__}). Check OAuth client, consent and folder permissions.',
              file=sys.stderr)
        return 1
    print(f'Organization folder ID: {folder}')
    print(f'Private configuration saved: {args.output}')
    print('Set TRIMATRIX_ARCHIVE_BACKEND=google-drive-owner and TRIMATRIX_OWNER_DRIVE_CONFIG_FILE on the connector.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
