import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/capabilities/storage/infrastructure/enterprise_cloud_storage.dart';
import 'package:photo_compare/features/organization/domain/enterprise_connection.dart';
import 'package:photo_compare/features/organization/infrastructure/supabase_enterprise_connection_service.dart';
import 'package:photo_compare/features/organization/presentation/enterprise_connections_panel.dart';

class FakeEnterpriseService implements EnterpriseConnectionService {
  List<EnterpriseConnection> entries = [];
  bool failed = false;
  final calls = <String>[];
  @override
  Future<List<EnterpriseConnection>> load(String organizationId) async {
    if (failed) throw StateError('offline');
    return entries;
  }

  @override
  Future<void> save(String organizationId,
      {required String kind,
      required String endpoint,
      String secret = '',
      bool enabled = false}) async {
    calls.add('save:$kind:$enabled');
    entries = [
      EnterpriseConnection(
          kind: kind,
          endpoint: endpoint,
          enabled: enabled,
          verified: entries.any((c) => c.kind == kind && c.verified))
    ];
  }

  @override
  Future<void> verify(String organizationId, String kind) async {
    calls.add('verify:$kind');
    entries = [
      EnterpriseConnection(
          kind: kind,
          endpoint: entries.single.endpoint,
          enabled: false,
          verified: true)
    ];
  }

  @override
  Future<Map<String, dynamic>> request(
      String organizationId, String kind, String operation,
      {String? assetId,
      CloudAssetScope? scope,
      String? jobId,
      Map<String, dynamic> body = const {}}) async {
    if (failed) throw StateError('offline');
    calls.add('$operation:$assetId');
    return {'key': 'organizations/$organizationId/$assetId'};
  }

  @override
  Future<Uint8List> download(
      String organizationId, String assetId, CloudAssetScope scope) async {
    calls.add('download:$assetId');
    return Uint8List.fromList([7]);
  }
}

void main() {
  const scope =
      CloudAssetScope.organizationJob(organizationId: 'org', jobId: 'job');
  CloudAssetUpload upload(String id) => CloudAssetUpload(
      id: id,
      name: 'image.png',
      mimeType: 'image/png',
      bytes: Uint8List.fromList([1, 2]),
      scope: scope);
  test('provider marker preserves legacy downloads and avoids outage fallback',
      () async {
    final legacy = MockCloudStorage();
    await legacy.upload(upload('old'));
    final service = FakeEnterpriseService()
      ..entries = [
        const EnterpriseConnection(
            kind: 'storage',
            endpoint: 'https://connector.invalid',
            enabled: true,
            verified: true)
      ];
    final storage = EnterpriseCloudStorage(
        legacy: legacy,
        service: service,
        organizationId: 'org',
        ownStorageEnabled: true);
    expect(await storage.download('old', scope: scope), [1, 2]);
    final asset = await storage.upload(upload('new'));
    expect(asset.id, 'enterprise-v1-new');
    expect(await storage.download(asset.id, scope: scope), [7]);
    expect(() => legacy.download(asset.id, scope: scope), throwsStateError);
    service.failed = true;
    await expectLater(storage.upload(upload('failed')), throwsStateError);
    await expectLater(
        legacy.download('failed', scope: scope), throwsStateError);
  });
  test(
      'disabled own storage rejects new files but reads both existing providers',
      () async {
    final legacy = MockCloudStorage();
    final service = FakeEnterpriseService();
    final storage = EnterpriseCloudStorage(
        legacy: legacy,
        service: service,
        organizationId: 'org',
        ownStorageEnabled: false);
    await legacy.upload(upload('old'));
    expect(
        (await storage.connection()).state, CloudConnectionState.disconnected);
    expect(storage.location, AssetStorageLocation.device);
    await expectLater(storage.upload(upload('new')), throwsStateError);
    await expectLater(legacy.download('new', scope: scope), throwsStateError);
    expect(await storage.download('old', scope: scope), [1, 2]);
    expect(await storage.download('enterprise-v1-old', scope: scope), [7]);
  });
  test(
      'external connector receives only scoped ticket, server key replaces client key',
      () async {
    final platform = SupabaseClient('https://platform.invalid', 'public-anon',
        httpClient: MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/enterprise_connection_ticket_v1');
      final body = jsonDecode(request.body) as Map;
      expect(body['target_organization'], 'org');
      expect(body['scope_type'], 'organizationJob');
      return http.Response(
          jsonEncode({
            'endpoint': 'https://connector.invalid',
            'ticket': 'short-ticket.signature',
            'key': 'authorized-key'
          }),
          200,
          headers: {'content-type': 'application/json'},
          request: request);
    }));
    addTearDown(platform.dispose);
    final service = SupabaseEnterpriseConnectionService(platform,
        transport: MockClient((request) async {
      expect(request.headers['Authorization'], 'Bearer short-ticket.signature');
      expect(request.headers.values.join(), isNot(contains('public-anon')));
      expect(request.url.toString(),
          'https://connector.invalid/v1/storage/download');
      expect((jsonDecode(request.body) as Map)['key'], 'authorized-key');
      return http.Response(
          jsonEncode({
            'bytes': base64Encode([9])
          }),
          200);
    }));
    expect(await service.download('org', 'file', scope), [9]);
  });
  test(
      'ZIP accepts verified binary response and legacy JSON from older connector',
      () async {
    final bytes = Uint8List.fromList([80, 75, 3, 4, 5]);
    final digest = sha256.convert(bytes).toString();
    var legacy = false;
    var wrongDigest = false;
    final platform = SupabaseClient('https://platform.invalid', 'public-anon',
        httpClient: MockClient((request) async {
      final args = jsonDecode(request.body) as Map;
      expect(args['operation'], 'download');
      expect(args['asset_id'], 'archive.zip');
      return http.Response(
          jsonEncode({
            'endpoint': 'https://connector.invalid',
            'ticket': 'signed-ticket',
            'key': 'organizations/org/jobs/job/archive.zip',
          }),
          200,
          headers: {'content-type': 'application/json'},
          request: request);
    }));
    addTearDown(platform.dispose);
    final service = SupabaseEnterpriseConnectionService(platform,
        transport: MockClient((request) async {
      expect(request.headers['Accept'], 'application/octet-stream');
      expect((jsonDecode(request.body) as Map)['key'],
          'organizations/org/jobs/job/archive.zip');
      if (legacy) {
        return http.Response(jsonEncode({'bytes': base64Encode(bytes)}), 200,
            headers: {'content-type': 'application/json'});
      }
      return http.Response.bytes(bytes, 200, headers: {
        'content-type': 'application/octet-stream',
        'content-length': bytes.length.toString(),
        'x-trimatrix-sha256': wrongDigest ? '0' * 64 : digest,
      });
    }));
    expect(await service.download('org', 'archive.zip', scope), bytes);
    wrongDigest = true;
    await expectLater(
        service.download('org', 'archive.zip', scope), throwsStateError);
    legacy = true;
    expect(await service.download('org', 'archive.zip', scope), bytes);
  });

  testWidgets('configuration requires save then health check before activation',
      (tester) async {
    final service = FakeEnterpriseService();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: EnterpriseConnectionsPanel(
                    organizationId: 'org',
                    service: service,
                    onChanged: () async {})))));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<OutlinedButton>(
                find.widgetWithText(OutlinedButton, 'Включить').first)
            .onPressed,
        isNull);
    await tester.enterText(
        find.byType(TextField).at(0), 'https://connector.invalid');
    await tester.enterText(find.byType(TextField).at(1),
        'synthetic-key-synthetic-key-synthetic-key');
    await tester.tap(find.text('Сохранить').first);
    await tester.pumpAndSettle();
    expect(service.calls, ['save:storage:false']);
    expect(
        tester.widget<TextField>(find.byType(TextField).at(1)).controller!.text,
        isEmpty);
    await tester.tap(find.text('Проверить связь').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Включить').first);
    await tester.pumpAndSettle();
    expect(service.calls,
        ['save:storage:false', 'verify:storage', 'save:storage:true']);
  });
}
