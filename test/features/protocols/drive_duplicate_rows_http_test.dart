import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';

class _Authorization implements GoogleDriveAuthorization {
  @override
  bool get configured => true;
  @override
  Future<void> disconnect() async {}
  @override
  Future<Map<String, String>> headers(
          {required bool promptIfNecessary}) async =>
      {'Authorization': 'Bearer test'};
}

void main() {
  test('Drive upload appProperties fit 124 UTF-8 bytes with UUIDs', () async {
    const owner = 'a4d40748-d330-49ef-a6c1-8c8ed322b646';
    const protocolId = 'c1051b63-cc45-4683-81e6-74ae9b52bba8';
    const referenceId = '06bf359f-1606-46d4-bb55-143ca16e71b1';
    final protocol = CheckProtocol(
        id: protocolId,
        ownerUserId: owner,
        referenceId: referenceId,
        createdAt: DateTime.utc(2026),
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const []);
    final uploaded = <String, Map<String, dynamic>>{};
    var folderProperties = 0;
    String? rowBody;
    final client = MockClient((req) async {
      if (req.method == 'GET' && req.url.path == '/drive/v3/files') {
        final q = req.url.queryParameters['q']!;
        return http.Response(
            jsonEncode({
              'files': [
                if (q.contains("name = 'Trimatrix'")) {'id': 'root'},
                if (rowBody != null && q.contains('trimatrixArchive'))
                  {'id': 'row'},
              ]
            }),
            200);
      }
      if (req.method == 'GET' && req.url.path == '/drive/v3/files/row') {
        return http.Response.bytes(utf8.encode(rowBody!), 200);
      }
      expect(req.method, 'POST');
      final isFile = req.url.path == '/upload/drive/v3/files';
      Map<String, dynamic> metadata;
      if (isFile) {
        final body = utf8.decode(req.bodyBytes, allowMalformed: true);
        final boundary = req.headers['content-type']!.split('boundary=').last;
        final parts = body.split('--$boundary');
        metadata = jsonDecode(parts[1].split('\r\n\r\n').last.trim());
        if (metadata['name'] == 'Запись индекса.json') {
          rowBody = parts[2].split('\r\n\r\n').last.trim();
        }
        uploaded[metadata['name'] as String] = metadata;
      } else {
        expect(req.url.path, '/drive/v3/files');
        metadata = jsonDecode(req.body);
      }
      final properties = (metadata['appProperties'] as Map?) ?? {};
      if (!isFile) folderProperties += properties.length;
      for (final entry in properties.entries) {
        final size = utf8.encode(entry.key as String).length +
            utf8.encode(entry.value as String).length;
        expect(size, lessThanOrEqualTo(124),
            reason: '${metadata['name']}: ${entry.key} = $size UTF-8 bytes');
      }
      return http.Response(
          jsonEncode({'id': 'file-${uploaded.length}-$folderProperties'}), 200);
    });
    final repo = GoogleDriveProtocolCloudRepository(
        storage: GoogleDriveCloudStorage(
            clientId: 'test',
            authorization: _Authorization(),
            httpClient: client),
        ownerUserId: owner);
    await repo.saveProtocol(protocol,
        referenceImage: Uint8List.fromList([0xff, 0xd8, 0xff, 1]),
        sampleImage: Uint8List.fromList([0xff, 0xd8, 0xff, 2]),
        previewPng: Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]));
    expect(folderProperties, greaterThan(0));
    expect(uploaded, hasLength(6));
    expect(uploaded['Протокол.txt']!['mimeType'], 'text/plain');
    expect(uploaded['Протокол.txt']!['appProperties']['trimatrixAssetId'],
        'users/$owner/protocol-$protocolId-report.txt');
    expect(uploaded['protocol.json']!['appProperties']['trimatrixAssetId'],
        'users/$owner/protocol-$protocolId-protocol.json');
    expect(
        uploaded['Запись индекса.json']!['appProperties'].keys,
        containsAll(
            ['trimatrixAssetId', 'trimatrixRecord', 'trimatrixArchive']));
  });

  test(
      'physical Drive duplicates agree across list, retry and ZIP, or report conflict',
      () async {
    String token(String key) => base64Url
        .encode(sha256.convert(utf8.encode('users/owner/$key')).bytes)
        .replaceAll('=', '');
    String mapId(int revision) => 'preview-${token('check/${sha256.convert([revision])}')}.png';
    final collection = token('archive-rows-v2');
    final logicalId = 'check-row-${token('check')}';
    final protocol = CheckProtocol(
        id: 'check',
        ownerUserId: 'owner',
        createdAt: DateTime.utc(2026),
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const []);
    Map<String, dynamic> row(int revision) => {
          'ownerUserId': 'owner',
          'protocol': {...protocol.toJson(), 'revision': revision},
          'referenceAssetId': 'ref',
          'sampleAssetId': 'sample',
          'previewAssetId': mapId(revision),
        };
    final files = {'physical-A': row(1), 'physical-B': row(2)};
    var reverse = false;
    final client = MockClient((req) async {
      // Idempotent retries must not POST or PATCH any files.
      expect(req.method, 'GET');
      if (req.url.path == '/drive/v3/files') {
        final args = req.url.queryParameters;
        final q = args['q']!;
        Iterable<String> ids = [];
        if (q.contains("key='trimatrixArchive' and value='$collection'")) {
          if (q.contains('trimatrixAssetId')) expect(q, contains(logicalId));
          ids = reverse ? files.keys.toList().reversed : files.keys;
          // Force the other physical copy onto the second page.
          return http.Response(
              jsonEncode({
                'files': [
                  {'id': args['pageToken'] == null ? ids.first : ids.last}
                ],
                if (args['pageToken'] == null) 'nextPageToken': 'second',
              }),
              200);
        }
        if (q.contains("name = 'Trimatrix'")) ids = ['root'];
        for (final id in ['ref', 'sample', mapId(1), mapId(2)]) {
          if (q.contains("value='$id'")) ids = [id];
        }
        // Old direct lookup deterministically returns the stale physical ID.
        if (!q.contains('trimatrixArchive') &&
            q.contains("value='$logicalId'")) {
          ids = ['physical-A'];
        }
        return http.Response(
            jsonEncode({
              'files': [
                for (final id in ids) {'id': id}
              ]
            }),
            200);
      }
      final id = req.url.pathSegments.last;
      if (files.containsKey(id)) {
        return http.Response.bytes(utf8.encode(jsonEncode(files[id])), 200);
      }
      return http.Response.bytes([id == mapId(2) ? 2 : 1], 200);
    });
    final repo = GoogleDriveProtocolCloudRepository(
        storage: GoogleDriveCloudStorage(
            clientId: 'test',
            authorization: _Authorization(),
            httpClient: client),
        ownerUserId: 'owner');
    for (final order in [false, true]) {
      reverse = order;
      files['physical-A'] = row(1);
      final current =
          (await repo.listAccessibleProtocols(limit: 1)).single.protocol;
      expect(current.revision, 2);
      final zip = ZipDecoder().decodeBytes(await repo.downloadBundle(protocol));
      expect(
          jsonDecode(utf8.decode(
              zip.findFile('protocol.json')!.content as List<int>))['revision'],
          2);
      expect(
          zip.files
              .singleWhere((f) => f.name.startsWith('Карта отличий.'))
              .content,
          [2]);
      files['physical-A'] = {...row(2), 'savedAt': 'another upload time'};
      await repo.saveProtocol(current, previewPng: Uint8List.fromList([2]));
      expect(await repo.listAccessibleProtocols(), hasLength(1));
      files['physical-A']!['previewAssetId'] = mapId(1);
      final conflict = throwsA(isA<StateError>()
          .having((e) => e.message, 'message', contains('Конфликт')));
      expect(
          (await repo.listAccessibleProtocols(limit: 1))
              .single
              .conflictRevision,
          2);
      await expectLater(repo.downloadBundle(protocol), conflict);
      await expectLater(repo.saveProtocol(current), conflict);
    }
  });
}
