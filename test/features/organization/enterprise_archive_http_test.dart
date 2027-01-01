@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:http/io_client.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/capabilities/storage/infrastructure/enterprise_cloud_storage.dart';
import 'package:photo_compare/features/organization/infrastructure/supabase_enterprise_connection_service.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class _RealHttp extends HttpOverrides {}

class _LocalPath extends PathProviderPlatform {
  final String path;
  _LocalPath(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final backend in ['filesystem', 'google-drive', 'google-drive-owner']) {
    _testArchiveBackend(backend);
  }
}

void _testArchiveBackend(String backend) {
  test(
      '$backend: real connector transfers 32 MiB ZIP and failed confirmation keeps queue',
      () async {
    const org = 'org-test';
    const job = '12345678-1234-4234-8234-123456789012';
    const endpoint = 'https://connector.example.invalid';
    const secret = 'synthetic-key-synthetic-key-synthetic-key';
    const scope =
        CloudAssetScope.organizationJob(organizationId: org, jobId: job);
    final dir =
        await Directory.systemTemp.createTemp('enterprise-archive-http');
    addTearDown(() => dir.delete(recursive: true));
    final process = await Process.start(
        'python3',
        [
          '-u',
          '-c',
          '''
import sys
from http.server import ThreadingHTTPServer
from server import Connector, make_handler
from test_google_drive_archives import FakeDrive
from google_drive_archives import GoogleDriveArchiveStore
api = FakeDrive()
drive = GoogleDriveArchiveStore('folder-id', lambda: api)
owner_api = FakeDrive(owner_organization='$org')
owner_drive = GoogleDriveArchiveStore('owner-folder', lambda: owner_api, owner_organization='$org')
connector = Connector(secret='$secret', audience='$endpoint',
    organization='$org', root=sys.argv[1], archive_backend='$backend',
    drive_store=drive, owner_drive_store=owner_drive)
server = ThreadingHTTPServer(('127.0.0.1', 0),
    make_handler(connector, 'https://app.example.invalid'))
print(server.server_port, flush=True)
server.serve_forever()
''',
          '${dir.path}/remote'
        ],
        workingDirectory: 'scripts/enterprise_connector');
    final stderr = process.stderr.transform(utf8.decoder).listen((_) {});
    addTearDown(() async {
      process.kill();
      await process.exitCode;
      await stderr.cancel();
    });
    final port = int.parse(await process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first
        .timeout(const Duration(seconds: 10)));
    final httpClient = IOClient(_RealHttp().createHttpClient(null));
    addTearDown(httpClient.close);
    var cards = 0;
    final cardRows = <Map<String, dynamic>>[];
    var failUploadConfirmation = false;
    var failDownloadIntegrity = false;
    var archiveUnavailable = false;
    var binaryUploads = 0;
    String? lastUploadDigest;
    http.Response jsonResponse(Object data, http.Request request) =>
        http.Response(jsonEncode(data), 200,
            headers: {'content-type': 'application/json'}, request: request);
    final platform = SupabaseClient('https://platform.invalid', 'public-anon',
        httpClient: MockClient((request) async {
      if (request.url.path.endsWith('/enterprise_connections_v1')) {
        return jsonResponse([
          {
            'kind': 'storage',
            'endpoint': endpoint,
            'enabled': true,
            'verified_at': '2026-01-01'
          }
        ], request);
      }
      if (request.url.path.endsWith('/enterprise_connection_ticket_v1')) {
        final args = jsonDecode(request.body) as Map;
        expect(args['target_organization'], org);
        expect(args['connection_kind'], 'storage');
        expect(args['target_job'], job);
        expect(args['scope_type'], 'organizationJob');
        final key = 'organizations/$org/jobs/$job/${args['asset_id']}';
        final encoded = base64Url
            .encode(utf8.encode(jsonEncode({
              'v': 1,
              'iss': 'trimatrix',
              'aud': endpoint,
              'org': org,
              'sub': 'owner',
              'kind': 'storage',
              'op': args['operation'],
              'key': key,
              'nonce': 'synthetic-test',
              'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 120,
            })))
            .replaceAll('=', '');
        final signature =
            Hmac(sha256, utf8.encode(secret)).convert(utf8.encode(encoded));
        return jsonResponse(
            {'endpoint': endpoint, 'ticket': '$encoded.$signature', 'key': key},
            request);
      }
      if (request.url.path.endsWith('/cloud_check_protocols')) {
        if (request.method == 'GET') {
          expect(request.url.queryParameters['organization_id'], 'eq.$org');
          return jsonResponse(cardRows, request);
        }
        cards++;
        cardRows
            .add(Map<String, dynamic>.from(jsonDecode(request.body) as Map));
        return http.Response('', 201, request: request);
      }
      throw StateError('Unexpected platform request: ${request.url.path}');
    }));
    addTearDown(platform.dispose);
    final service = SupabaseEnterpriseConnectionService(platform,
        transport: MockClient((request) async {
      // Only TLS termination is replaced in the test. The complete request
      // (signed ticket, headers and binary body) goes over a real HTTP socket.
      expect(request.url.host, 'connector.example.invalid');
      final binary = request.url.path.endsWith('/upload-binary');
      if (binary) {
        binaryUploads++;
        lastUploadDigest = sha256.convert(request.bodyBytes).toString();
        expect(request.headers['Content-Type'], 'application/octet-stream');
        expect(request.headers['X-Trimatrix-SHA256'],
            sha256.convert(request.bodyBytes).toString());
      }
      if (archiveUnavailable && request.url.path.endsWith('/download')) {
        return http.Response('offline', 503);
      }
      final response = await httpClient.post(
          Uri.http('127.0.0.1:$port', request.url.path),
          headers: request.headers,
          body: request.bodyBytes);
      if (binary && failUploadConfirmation) {
        // Simulate losing the acknowledgement after the server committed.
        return http.Response('offline', 502);
      }
      if (failDownloadIntegrity && request.url.path.endsWith('/download')) {
        final corrupted = Uint8List.fromList(response.bodyBytes)..[0] ^= 0xff;
        return http.Response.bytes(corrupted, response.statusCode,
            headers: response.headers);
      }
      return response;
    }));
    final storage = EnterpriseCloudStorage(
        legacy: MockCloudStorage(),
        service: service,
        organizationId: org,
        ownStorageEnabled: true);
    final archive = Archive()
      ..addFile(ArchiveFile(
          'sample.bin', 32 * 1024 * 1024, Uint8List(32 * 1024 * 1024))
        ..compression = CompressionType.none);
    final zip = Uint8List.fromList(ZipEncoder().encode(archive));
    expect(zip.length, greaterThanOrEqualTo(30 * 1024 * 1024));
    final digest = sha256.convert(zip).toString();
    final asset = await storage.upload(CloudAssetUpload(
        id: 'large.zip',
        name: 'large.zip',
        mimeType: 'application/zip',
        bytes: zip,
        scope: scope));
    final restored = await storage.download(asset.id, scope: scope);
    expect(sha256.convert(restored).toString(), digest);
    expect(
        ZipDecoder().decodeBytes(restored).files.single.size, 32 * 1024 * 1024);
    failDownloadIntegrity = true;
    await expectLater(
        storage.download(asset.id, scope: scope), throwsStateError);
    failDownloadIntegrity = false;
    // The local queue must survive an actual connector upload whose response
    // fails. The archive ID remains stable on retry.
    final previous = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _LocalPath('${dir.path}/local');
    addTearDown(() => PathProviderPlatform.instance = previous);
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final draft = CheckProtocol(
        id: CheckProtocol.newId(),
        createdAt: DateTime.utc(2026, 12, 30),
        ownerUserId: 'owner',
        organizationId: org,
        jobId: job,
        score: 90,
        verdict: 'OK',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        stages: const [
          CheckProtocolStage(
              name: 'OCR',
              status: 'OK',
              metric: 'Текст совпал',
              comment: 'Детали из ZIP')
        ],
        comparisonParameters: const {'camera': 'profile A'},
        inspectionDecision: 'blocked',
        inspectionDecisionNote: 'Проверить тираж',
        archiveState: 'draft');
    final image = Uint8List.fromList([1, 2, 3]);
    await PersonalProtocolCache.retain(draft,
        reference: image, sample: image, preview: image);
    await CheckHistoryService.saveLast(draft, retainAll: true);
    final queued =
        await PersonalProtocolCache.archive(draft, 'organizationDrive');
    final originalBundle = (await PersonalProtocolCache.localBundle(queued))!;
    final repo = SupabaseProtocolCloudRepository(platform,
        storage: storage, ownerUserId: 'owner', organizationId: org);
    failUploadConfirmation = true;
    await expectLater(
        PersonalProtocolCache.syncArchive(queued, repo), throwsStateError);
    expect(cards, 0);
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    SharedPreferences.resetStatic();
    await CheckHistoryService.load();
    final pending = CheckHistoryService.checks.value.single;
    expect(pending.archiveUploadPending, isTrue);
    expect(
        sha256
            .convert((await PersonalProtocolCache.localBundle(pending))!)
            .toString(),
        sha256.convert(originalBundle).toString());
    failUploadConfirmation = false;
    final confirmed = await PersonalProtocolCache.syncArchive(pending, repo);
    expect(confirmed.archiveUploadPending, isFalse);
    expect(cards, 1);
    expect(binaryUploads, 3);

    // A second device has no pending payload, nor a cached full protocol.
    PathProviderPlatform.instance = _LocalPath('${dir.path}/device-b');
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    await CheckHistoryService.load();
    expect(await PersonalProtocolCache.localBundle(confirmed), isNull);
    final secondDevice = SupabaseProtocolCloudRepository(platform,
        storage: EnterpriseCloudStorage(
            legacy: MockCloudStorage(),
            service: service,
            organizationId: org,
            ownStorageEnabled: false),
        ownerUserId: 'another-employee',
        organizationId: org);
    final remoteCards = await secondDevice.loadOrganizationProtocols(
        organizationId: org, protocolIds: {confirmed.id});
    final card = remoteCards[('owner', confirmed.id)]!;
    expect(card.archiveAssetId, isNotEmpty);
    expect(card.stages, isEmpty);
    expect(card.comparisonParameters, isEmpty);
    final opened = await secondDevice.openOrganizationProtocol(card);
    expect(opened.protocol.stages.single.comment, 'Детали из ZIP');
    expect(opened.protocol.comparisonParameters, draft.comparisonParameters);
    expect(opened.protocol.inspectionDecision, 'blocked');
    expect(opened.protocol.inspectionDecisionNote, 'Проверить тираж');
    expect(sha256.convert(opened.zip!).toString(), lastUploadDigest);
    expect(cardRows.single['protocol_data']['stages'], isEmpty);
    expect(cards, 1); // Reading must never upsert the full protocol.
    await expectLater(
        secondDevice.openOrganizationProtocol(CheckProtocol.fromJson({
          ...card.toJson(),
          'revision': card.revision + 1,
        })),
        throwsStateError);
    await expectLater(
        secondDevice.openOrganizationProtocol(CheckProtocol.fromJson({
          ...card.toJson(),
          'organizationId': 'other-organization',
        })),
        throwsStateError);
    archiveUnavailable = true;
    await expectLater(
        secondDevice.openOrganizationProtocol(card), throwsStateError);
    archiveUnavailable = false;
    expect((await secondDevice.openOrganizationProtocol(card)).protocol.id,
        confirmed.id);

    // Legacy protocols have full JSON in Supabase, not a ZIP identifier.
    final legacy = CheckProtocol.fromJson(
        {...draft.toJson(), 'id': CheckProtocol.newId(), 'archiveState': ''});
    cardRows.add({
      'owner_user_id': 'owner',
      'protocol_id': legacy.id,
      'job_id': job,
      'protocol_data': legacy.toJson()
    });
    final legacyCards = await secondDevice.loadOrganizationProtocols(
        organizationId: org, protocolIds: {legacy.id});
    archiveUnavailable = true;
    final old = await secondDevice
        .openOrganizationProtocol(legacyCards[('owner', legacy.id)]!);
    expect(old.zip, isNull);
    expect(old.protocol.toJson(), legacy.toJson());
    expect(cards, 1);
    stdout.writeln(
        'Dart HTTP ZIP: ${zip.length} bytes, SHA-256 $digest; queue retry confirmed');
  }, timeout: const Timeout(Duration(minutes: 2)));
}
