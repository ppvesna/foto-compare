@TestOn('browser')
library;

import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_pending_web.dart'
    as pending;

void main() {
  test(
      'pending images survive failure; cloud success leaves only metadata; stale success retains newer AI',
      () async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final p = CheckProtocol(
        id: 'synthetic-cache-test',
        ownerUserId: 'synthetic-owner',
        createdAt: DateTime.utc(2026, 12, 19),
        score: 90,
        verdict: 'OK',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        stages: const [],
        comparisonParameters: const {'cameraProfile': 'immutable snapshot'},
        aiAnalysisPerformed: true,
        aiReport: const AiAnalysis(
            verdict: 'OK',
            score: 90,
            summary: 'First AI',
            issues: [],
            recommendations: []));
    final image = Uint8List(6 * 1024 * 1024)..[0] = 123;
    await PersonalProtocolCache.retain(p,
        reference: image,
        sample: Uint8List.fromList([2]),
        preview: Uint8List.fromList([3]));
    await CheckHistoryService.saveLast(
        PersonalProtocolCache.summary(p, uploaded: false),
        retainAll: true);
    final repository = GoogleDriveProtocolCloudRepository(
        storage: _FailingStorage(), ownerUserId: p.ownerUserId);
    await expectLater(
        PersonalProtocolCache.resend(p, repository), throwsStateError);
    expect((await PersonalProtocolCache.reference(p))!.length, image.length);
    final updated = CheckProtocol.fromJson({
      ...p.toJson(),
      'revision': 2,
      'aiReport': const AiAnalysis(
          verdict: 'OK',
          score: 91,
          summary: 'New AI',
          issues: [],
          recommendations: []).toJson()
    });
    await PersonalProtocolCache.retain(updated);
    await PersonalProtocolCache.confirmed(p);
    expect(
        (await PersonalProtocolCache.hydrate(
                CheckHistoryService.checks.value.single))
            .aiReport
            ?.summary,
        'New AI');
    final working = GoogleDriveProtocolCloudRepository(
        storage: MockCloudStorage(location: AssetStorageLocation.googleDrive),
        ownerUserId: p.ownerUserId);
    await PersonalProtocolCache.resend(updated, working);
    final local = CheckHistoryService.checks.value.single;
    expect(local.localSummary, isTrue);
    expect(local.cloudLocation, 'Google Drive');
    expect(local.aiReport, isNull);
    expect(local.comparisonParameters, isEmpty);
    expect(await pending.read('${p.ownerUserId}/${p.id}'), isNull);
    expect(
        (await working.listAccessibleProtocols())
            .single
            .protocol
            .aiReport
            ?.summary,
        'New AI');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('check_protocols_v2'), isNot(contains('New AI')));
    expect(prefs.getString('check_protocols_v2'),
        isNot(contains(base64Encode(image))));
    await CheckHistoryService.clearLast();
  });
}

class _FailingStorage extends MockCloudStorage {
  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) async =>
      throw StateError('Offline');
}
