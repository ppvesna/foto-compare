import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('real OAuth adapter requires a Trimatrix owner', () {
    expect(
        () => GoogleDriveCloudStorage(clientId: 'test'), throwsArgumentError);
  });
  test(
      'Drive account is explicitly bound per Trimatrix user and cached folders reset on change',
      () async {
    SharedPreferences.setMockInitialValues({});
    var email = 'a@example.invalid';
    final uploadedParents = <String>[];
    final authorization = _FakeGoogleDriveAuthorization();
    final client = MockClient((request) async {
      if (request.url.path == '/drive/v3/about') {
        return http.Response(
            jsonEncode({
              'user': {'emailAddress': email}
            }),
            200);
      }
      if (request.url.path == '/drive/v3/files' && request.method == 'GET') {
        return http.Response(
            jsonEncode({
              'files': request.url.queryParameters['q']!.contains('mimeType')
                  ? [
                      {'id': 'root-$email'}
                    ]
                  : []
            }),
            200);
      }
      if (request.url.path == '/upload/drive/v3/files') {
        final metadata = jsonDecode(utf8
            .decode(request.bodyBytes)
            .split('\r\n\r\n')[1]
            .split('\r\n--')[0]) as Map;
        uploadedParents.add((metadata['parents'] as List).single as String);
        return http.Response('{"id":"image"}', 200);
      }
      return http.Response('Unexpected request', 500);
    });
    GoogleDriveCloudStorage storage(String user) => GoogleDriveCloudStorage(
        clientId: 'test',
        ownerUserId: user,
        authorization: authorization,
        httpClient: client);
    final a = storage('trimatrix-a');
    final b = storage('trimatrix-b');
    final image = CloudAssetUpload(
        id: 'image',
        name: 'image.jpg',
        mimeType: 'image/jpeg',
        bytes: Uint8List.fromList([1]));
    await expectLater(a.authorizedHeaders(), throwsStateError);
    expect((await a.connect()).state, CloudConnectionState.connected);
    expect((await b.connection()).state, CloudConnectionState.disconnected);
    await expectLater(b.authorizedHeaders(), throwsStateError);
    await a.upload(image);
    expect(uploadedParents, ['root-a@example.invalid']);
    email = 'b@example.invalid';
    authorization.token = 'token-b';
    await expectLater(a.upload(image), throwsStateError);
    expect(uploadedParents, hasLength(1));
    expect((await a.connection()).state, CloudConnectionState.error);
    expect((await a.connect()).state, CloudConnectionState.connected);
    await a.upload(image);
    expect(uploadedParents.last, 'root-b@example.invalid');
    expect(await storage('trimatrix-a').authorizedHeaders(), isNotEmpty);
    await expectLater(b.authorizedHeaders(), throwsStateError);
  });
  test('Google Drive adapter connects and keeps assets in Trimatrix folder',
      () async {
    var folderCreated = false;
    var assetCreated = false;
    var assetDeleted = false;
    final client = MockClient((request) async {
      expect(request.headers['authorization'], 'Bearer test-token');
      if (request.url.path == '/drive/v3/about') {
        return http.Response(
          jsonEncode({
            'user': {'emailAddress': 'user@example.com'},
          }),
          200,
        );
      }
      if (request.url.path == '/drive/v3/files' && request.method == 'GET') {
        final query = request.url.queryParameters['q'] ?? '';
        if (query.contains('mimeType')) {
          return http.Response(
            jsonEncode({
              'files': folderCreated
                  ? [
                      {'id': 'folder-1', 'name': 'Trimatrix'},
                    ]
                  : [],
            }),
            200,
          );
        }
        return http.Response(
          jsonEncode({
            'files': assetCreated && !assetDeleted
                ? [
                    {'id': 'file-1'},
                  ]
                : [],
          }),
          200,
        );
      }
      if (request.url.path == '/drive/v3/files' && request.method == 'POST') {
        folderCreated = true;
        return http.Response(jsonEncode({'id': 'folder-1'}), 200);
      }
      if (request.url.path == '/upload/drive/v3/files' &&
          request.method == 'POST') {
        expect(request.bodyBytes, containsAllInOrder([1, 2, 3]));
        assetCreated = true;
        return http.Response(
          jsonEncode({'id': 'file-1', 'name': 'reference.png', 'size': '3'}),
          200,
        );
      }
      if (request.url.path == '/drive/v3/files/file-1' &&
          request.method == 'GET') {
        return http.Response.bytes([1, 2, 3], 200);
      }
      if (request.url.path == '/drive/v3/files/file-1' &&
          request.method == 'DELETE') {
        assetDeleted = true;
        return http.Response('', 204);
      }
      return http.Response('not found', 404);
    });
    final authorization = _FakeGoogleDriveAuthorization();
    final storage = GoogleDriveCloudStorage(
      clientId: 'client-id',
      authorization: authorization,
      httpClient: client,
    );

    final connection = await storage.connect();
    expect(connection.state, CloudConnectionState.connected);
    expect(connection.accountLabel, 'user@example.com');

    final asset = await storage.upload(
      CloudAssetUpload(
        id: 'reference-1',
        name: 'reference.png',
        mimeType: 'image/png',
        bytes: Uint8List.fromList([1, 2, 3]),
      ),
    );
    expect(asset.storageKey, 'file-1');
    expect(await storage.download('reference-1'), [1, 2, 3]);

    await storage.delete('reference-1');
    expect(assetDeleted, isTrue);
    await storage.disconnect();
    expect(authorization.disconnected, isTrue);
  });

  test('Google Drive adapter reports missing OAuth configuration', () async {
    final storage = GoogleDriveCloudStorage(
      clientId: '',
      authorization: _FakeGoogleDriveAuthorization(configured: false),
      httpClient: MockClient((_) async => http.Response('', 500)),
    );

    final connection = await storage.connect();

    expect(connection.state, CloudConnectionState.error);
    expect(connection.errorMessage, contains('OAuth Client ID'));
  });

  test(
      'nested upload sets leaf parent and download still finds nested and legacy assets',
      () async {
    final folders = <Map<String, dynamic>>[];
    var uploaded = false;
    final client = MockClient((request) async {
      if (request.url.path == '/drive/v3/files' && request.method == 'GET') {
        final q = request.url.queryParameters['q']!;
        if (q.contains("name = 'Trimatrix'")) {
          return http.Response(
              jsonEncode({
                'files': [
                  {'id': 'root'}
                ]
              }),
              200);
        }
        if (q.contains('trimatrixFolderId')) {
          return http.Response('{"files":[]}', 200);
        }
        expect(q, isNot(contains('in parents')));
        return http.Response(
            jsonEncode({
              'files': uploaded
                  ? [
                      {'id': 'nested-image'}
                    ]
                  : []
            }),
            200);
      }
      if (request.url.path == '/drive/v3/files' && request.method == 'POST') {
        folders.add(jsonDecode(request.body) as Map<String, dynamic>);
        return http.Response(
            jsonEncode({'id': 'folder-${folders.length}'}), 200);
      }
      if (request.url.path == '/upload/drive/v3/files') {
        final metadata = jsonDecode(utf8
            .decode(request.bodyBytes)
            .split('\r\n\r\n')[1]
            .split('\r\n--')[0]) as Map;
        expect(metadata['parents'], ['folder-2']);
        uploaded = true;
        return http.Response('{"id":"nested-image"}', 200);
      }
      if (request.url.path == '/drive/v3/files/nested-image') {
        return http.Response.bytes([1, 2, 3], 200);
      }
      return http.Response('Unexpected request', 500);
    });
    final storage = GoogleDriveCloudStorage(
        clientId: 'test',
        authorization: _FakeGoogleDriveAuthorization(),
        httpClient: client);
    await storage.upload(CloudAssetUpload(
        id: 'owner/image',
        name: 'image.jpg',
        mimeType: 'image/jpeg',
        bytes: Uint8List.fromList([1, 2, 3]),
        folders: const [
          CloudAssetFolder('refs', 'Эталоны'),
          CloudAssetFolder('ref/owner/id', 'Эталон 1')
        ]));
    expect(folders[0]['parents'], ['root']);
    expect(folders[1]['parents'], ['folder-1']);
    expect(folders[1]['appProperties']['trimatrixFolderId'], 'ref/owner/id');
    expect(await storage.download('owner/image'), [1, 2, 3]);
  });
}

class _FakeGoogleDriveAuthorization implements GoogleDriveAuthorization {
  @override
  final bool configured;
  bool disconnected = false;
  String token = 'test-token';

  _FakeGoogleDriveAuthorization({this.configured = true});

  @override
  Future<void> disconnect() async => disconnected = true;

  @override
  Future<Map<String, String>?> headers({
    required bool promptIfNecessary,
  }) async {
    if (!configured || disconnected) return null;
    return {'Authorization': 'Bearer $token'};
  }
}
