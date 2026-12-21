import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.lastCheck.value = null;
    CheckHistoryService.checks.value = const [];
  });

  test('loads a protocol saved with the legacy preference key', () async {
    final protocol = _protocol();
    SharedPreferences.setMockInitialValues({
      'last_check_protocol_v1': jsonEncode(protocol.toJson()),
    });

    await CheckHistoryService.load();

    expect(CheckHistoryService.lastCheck.value?.id, protocol.id);
    expect(CheckHistoryService.lastCheck.value?.jobNumber, protocol.jobNumber);
    expect(CheckHistoryService.lastCheck.value?.customerName, 'Весна');
    expect(CheckHistoryService.lastCheck.value?.customerConfirmed, isTrue);
    expect(CheckHistoryService.checks.value, hasLength(1));
    expect(CheckHistoryService.checks.value.single.stages.single.name, 'Цвет');
    expect(
      CheckHistoryService.forScope(ownerUserId: 'user-1'),
      isEmpty,
      reason: 'Старая общая история не должна приписываться '
          'вошедшему пользователю.',
    );
  });

  test(
      'failed durable write does not publish a saved row; retry remains possible',
      () async {
    final old = _protocol(id: 'old');
    await CheckHistoryService.saveLast(old);
    final store = _FailingHistoryStore({
      'flutter.check_protocols_v2': jsonEncode([old.toJson()])
    });
    SharedPreferencesStorePlatform.instance = store;
    await expectLater(
        CheckHistoryService.saveLast(_protocol(id: 'new')), throwsStateError);
    expect(CheckHistoryService.checks.value.single.id, 'old');
    expect(CheckHistoryService.lastCheck.value?.id, 'old');
    store.failIndex = false;
    await CheckHistoryService.saveLast(_protocol(id: 'new'));
    expect(CheckHistoryService.checks.value.map((p) => p.id), ['new', 'old']);
  });

  test('legacy cache failure cannot resurrect cleared durable history',
      () async {
    final old = _protocol(id: 'old');
    await CheckHistoryService.saveLast(old);
    final store = _FailingHistoryStore({
      'flutter.check_protocols_v2': jsonEncode([old.toJson()]),
      'flutter.last_check_protocol_v1': jsonEncode(old.toJson())
    })
      ..failIndex = false
      ..failLegacy = true;
    SharedPreferencesStorePlatform.instance = store;
    await CheckHistoryService.clearLast();
    await (await SharedPreferences.getInstance()).reload();
    await CheckHistoryService.load();
    expect(CheckHistoryService.checks.value, isEmpty);
    expect(CheckHistoryService.lastCheck.value, isNull);
  });

  test('concurrent saves keep both records', () async {
    await Future.wait([
      CheckHistoryService.saveLast(_protocol(id: 'one')),
      CheckHistoryService.saveLast(_protocol(id: 'two'))
    ]);
    await CheckHistoryService.load();
    expect(CheckHistoryService.checks.value.map((p) => p.id).toSet(),
        {'one', 'two'});
  });

  test('separates personal and organization history by user and workspace',
      () async {
    await CheckHistoryService.saveLast(
      _protocol(id: 'personal', ownerUserId: 'user-1'),
    );
    await CheckHistoryService.saveLast(
      _protocol(
        id: 'organization',
        ownerUserId: 'user-1',
        organizationId: 'organization-1',
      ),
    );
    await CheckHistoryService.saveLast(
      _protocol(id: 'other-user', ownerUserId: 'user-2'),
    );

    expect(
      CheckHistoryService.forScope(ownerUserId: 'user-1')
          .map((protocol) => protocol.id),
      ['personal'],
    );
    expect(
      CheckHistoryService.forScope(
        ownerUserId: 'user-1',
        organizationId: 'organization-1',
      ).map((protocol) => protocol.id),
      ['organization'],
    );
  });

  test('clearing one workspace preserves other workspace history', () async {
    await CheckHistoryService.saveLast(
      _protocol(id: 'personal', ownerUserId: 'user-1'),
    );
    await CheckHistoryService.saveLast(
      _protocol(
        id: 'organization',
        ownerUserId: 'user-1',
        organizationId: 'organization-1',
      ),
    );

    await CheckHistoryService.clearScope(ownerUserId: 'user-1');

    expect(CheckHistoryService.forScope(ownerUserId: 'user-1'), isEmpty);
    expect(
      CheckHistoryService.forScope(
        ownerUserId: 'user-1',
        organizationId: 'organization-1',
      ).single.id,
      'organization',
    );
  });

  test('updating an older decision preserves history order and other scopes',
      () async {
    final old = _protocol(id: 'old', ownerUserId: 'user-1');
    await CheckHistoryService.saveLast(old);
    await CheckHistoryService.saveLast(
        _protocol(id: 'new', ownerUserId: 'user-1'));
    await CheckHistoryService.saveLast(
        _protocol(id: 'old', ownerUserId: 'user-2'));
    final order = CheckHistoryService.checks.value
        .map((p) => '${p.ownerUserId}/${p.id}')
        .toList();
    await CheckHistoryService.updateProtocol(CheckProtocol.fromJson({
      ...old.toJson(),
      'inspectionDecision': 'approved',
    }));
    expect(
        CheckHistoryService.checks.value.map((p) => '${p.ownerUserId}/${p.id}'),
        order);
    expect(CheckHistoryService.lastCheck.value!.ownerUserId, 'user-2');
    expect(
        CheckHistoryService.forScope(ownerUserId: 'user-2')
            .single
            .inspectionDecision,
        'pending');
    await expectLater(
        CheckHistoryService.updateProtocol(
            _protocol(id: 'old', ownerUserId: 'stranger')),
        throwsStateError);
    CheckHistoryService.checks.value = const [];
    CheckHistoryService.lastCheck.value = null;
    await CheckHistoryService.load();
    expect(
        CheckHistoryService.forScope(ownerUserId: 'user-1')
            .last
            .inspectionDecision,
        'approved');
    expect(CheckHistoryService.lastCheck.value!.ownerUserId, 'user-2');
  });

  test('cloud preview keeps detail within the 1280 pixel boundary', () async {
    final source = img.Image(width: 2000, height: 1000)
      ..setPixelRgb(100, 100, 255, 0, 0);

    final preview = await ProtocolPreviewService.create(
      Uint8List.fromList(img.encodePng(source)),
    );
    final decoded = img.decodePng(preview!);

    expect(decoded, isNotNull);
    expect(decoded!.width, ProtocolPreviewService.maxDimension);
    expect(decoded.height, 640);
  });

  test('mock cloud protocol repository records metadata and preview', () async {
    final repository = MockProtocolCloudRepository();
    final preview = Uint8List.fromList([1, 2, 3]);

    await repository.saveProtocol(_protocol(), previewPng: preview);

    expect(repository.saves.single.protocol.id, 'protocol-1');
    expect(repository.saves.single.previewPng, preview);
    final records = await repository.listAccessibleProtocols();
    expect(records.single.protocol.jobNumber, '1001');
    expect(await repository.loadPreview(records.single), preview);
  });
}

class _FailingHistoryStore extends InMemorySharedPreferencesStore {
  bool failIndex = true;
  bool failLegacy = false;
  _FailingHistoryStore(super.data) : super.withData();
  @override
  Future<bool> setValue(String valueType, String key, Object value) {
    if (failIndex && key == 'flutter.check_protocols_v2' ||
        failLegacy && key == 'flutter.last_check_protocol_v1') {
      return Future.value(false);
    }
    return super.setValue(valueType, key, value);
  }

  @override
  Future<bool> remove(String key) {
    if (failLegacy && key == 'flutter.last_check_protocol_v1') {
      return Future.value(false);
    }
    return super.remove(key);
  }
}

CheckProtocol _protocol({
  String id = 'protocol-1',
  String ownerUserId = '',
  String organizationId = '',
}) =>
    CheckProtocol(
      id: id,
      createdAt: DateTime.utc(2026, 7, 18, 10, 30),
      ownerUserId: ownerUserId,
      organizationId: organizationId,
      jobId: 'job-1',
      jobNumber: '1001',
      customerId: 'customer-1',
      customerName: 'Весна',
      customerConfirmed: true,
      score: 98.5,
      verdict: 'PASS',
      refSize: '100×100',
      cmpSize: '100×100',
      labId: 'abcd1234',
      referenceId: 'reference-1',
      referenceLabel: 'Эталон 1',
      sampleLabel: 'Отпечаток 1',
      sampleImageId: 'sample-1',
      sampleNo: 1,
      labMatch: 99.0,
      stages: const [
        CheckProtocolStage(
          name: 'Цвет',
          status: 'OK',
          metric: 'Delta E 1.2',
          comment: 'В норме',
        ),
      ],
    );
