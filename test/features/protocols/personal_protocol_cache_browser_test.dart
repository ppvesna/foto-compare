@TestOn('browser')
library;

import 'dart:async';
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
  for (final aiFirst in [true, false]) {
    test(
        'concurrent AI and decision survive reload and resend (AI first: $aiFirst)',
        () async {
      SharedPreferences.setMockInitialValues({});
      CheckHistoryService.checks.value = [];
      CheckHistoryService.lastCheck.value = null;
      final base = CheckProtocol(
        id: 'concurrent-metadata-$aiFirst',
        ownerUserId: 'synthetic-owner',
        createdAt: DateTime.utc(2026, 12, 19),
        score: 90,
        verdict: 'OK',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        stages: const [],
      );
      final image = Uint8List.fromList([1, 2, 3]);
      await PersonalProtocolCache.retain(base,
          reference: image, sample: image, preview: image);
      await CheckHistoryService.saveLast(
          PersonalProtocolCache.summary(base, uploaded: false));
      // Both callbacks captured the same base before either write completed.
      final ai = CheckProtocol.fromJson({
        ...base.toJson(),
        'revision': 2,
        'aiAnalysisPerformed': true,
        'aiVerdict': 'Warning',
        'aiReport': const AiAnalysis(
            verdict: 'Warning',
            score: 85,
            summary: 'Concurrent AI',
            issues: [],
            recommendations: []).toJson(),
      });
      final decision = CheckProtocol.fromJson({
        ...base.toJson(),
        'revision': 2,
        'inspectionDecision': 'blocked',
        'inspectionDecisionNote': 'Ink defect',
        'inspectionDecisionAt': '2026-12-19T10:00:00.000Z',
      });
      Future<CheckProtocol> retainAi() => PersonalProtocolCache.retain(ai,
          metadataEdit: PersonalProtocolMetadataEdit.ai);
      Future<CheckProtocol> retainDecision() =>
          PersonalProtocolCache.retain(decision,
              metadataEdit: PersonalProtocolMetadataEdit.decision);
      final saved = await Future.wait(aiFirst
          ? [retainAi(), retainDecision()]
          : [retainDecision(), retainAi()]);
      final combined = saved.last;
      final expected = {
        ...decision.toJson(),
        'revision': 3,
        'aiAnalysisPerformed': true,
        'aiVerdict': ai.aiVerdict,
        'aiReport': ai.aiReport!.toJson()
      };
      expect(combined.toJson(), expected);
      await CheckHistoryService.updateProtocol(
          PersonalProtocolCache.summary(combined, uploaded: false));
      final repository = GoogleDriveProtocolCloudRepository(
          storage: MockCloudStorage(location: AssetStorageLocation.googleDrive),
          ownerUserId: base.ownerUserId);
      // The first upload finishes while the second edit is already pending.
      await repository.saveProtocol(saved.first,
          referenceImage: image, sampleImage: image, previewPng: image);
      await PersonalProtocolCache.confirmed(saved.first);
      CheckHistoryService.checks.value = [];
      CheckHistoryService.lastCheck.value = null;
      await CheckHistoryService.load();
      final index = CheckHistoryService.checks.value.single;
      expect(index.cloudLocation, isEmpty);
      expect((await PersonalProtocolCache.hydrate(index)).toJson(), expected);
      expect(await PersonalProtocolCache.reference(index), image);
      final offline = GoogleDriveProtocolCloudRepository(
          storage: _FailingStorage(), ownerUserId: base.ownerUserId);
      await expectLater(
          PersonalProtocolCache.resend(index, offline), throwsStateError);
      await PersonalProtocolCache.resend(index, repository);
      await CheckHistoryService.load();
      expect(CheckHistoryService.checks.value.single.cloudLocation,
          'Google Drive');
      expect(await pending.read('${base.ownerUserId}/${base.id}'), isNull);
      expect(
          (await repository.listAccessibleProtocols()).single.protocol.toJson(),
          expected);
      await CheckHistoryService.clearLast();
    });
  }
  test('delayed old acknowledgement and failed newer upload remain retryable',
      () async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final old = CheckProtocol(
      id: 'delayed-ack',
      ownerUserId: 'synthetic-owner',
      createdAt: DateTime.utc(2026, 12, 19),
      score: 90,
      verdict: 'OK',
      refSize: '',
      cmpSize: '',
      labId: '',
      labMatch: null,
      stages: const [],
    );
    final image = Uint8List.fromList([1, 2, 3]);
    await PersonalProtocolCache.retain(old,
        reference: image, sample: image, preview: image);
    await CheckHistoryService.saveLast(
        PersonalProtocolCache.summary(old, uploaded: false));
    final repository = GoogleDriveProtocolCloudRepository(
        storage: MockCloudStorage(location: AssetStorageLocation.googleDrive),
        ownerUserId: old.ownerUserId);
    final uploaded = Completer<void>();
    final acknowledge = Completer<void>();
    final oldSend = () async {
      await repository.saveProtocol(old,
          referenceImage: image, sampleImage: image, previewPng: image);
      uploaded.complete();
      await acknowledge.future;
      return PersonalProtocolCache.confirmed(old);
    }();
    await uploaded.future;
    final newer = await PersonalProtocolCache.retain(
        CheckProtocol.fromJson({
          ...old.toJson(),
          'revision': 2,
          'inspectionDecision': 'blocked',
          'inspectionDecisionNote': 'New decision',
        }),
        metadataEdit: PersonalProtocolMetadataEdit.decision);
    await CheckHistoryService.updateProtocol(
        PersonalProtocolCache.summary(newer, uploaded: false));
    acknowledge.complete();
    // CompareScreen must not show Google Drive ✓ for this acknowledgement.
    expect(await oldSend, isFalse);
    final offline = GoogleDriveProtocolCloudRepository(
        storage: _FailingStorage(), ownerUserId: old.ownerUserId);
    await expectLater(
        PersonalProtocolCache.resend(newer, offline), throwsStateError);
    await CheckHistoryService.load();
    final index = CheckHistoryService.checks.value.single;
    // The library uses this persisted state to offer «Повторить отправку».
    expect(index.localSummary, isTrue);
    expect(index.cloudLocation, isEmpty);
    expect(index.revision, newer.revision);
    expect(
        (await PersonalProtocolCache.hydrate(index)).toJson(), newer.toJson());
    expect(
        (await repository.listAccessibleProtocols()).single.protocol.revision,
        old.revision);
    await PersonalProtocolCache.resend(index, repository);
    expect(
        CheckHistoryService.checks.value.single.cloudLocation, 'Google Drive');
    expect(
        (await repository.listAccessibleProtocols()).single.protocol.toJson(),
        newer.toJson());
    await CheckHistoryService.clearLast();
  });
  test('delete only the displayed scoped record and never a pending upload',
      () async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final shown = CheckProtocol(
      id: 'delete-shown',
      ownerUserId: 'delete-owner',
      createdAt: DateTime.utc(2026, 12, 19),
      score: 90,
      verdict: 'OK',
      refSize: '',
      cmpSize: '',
      labId: '',
      labMatch: null,
      stages: const [],
    );
    final key = '${shown.ownerUserId}/${shown.id}';
    addTearDown(() async {
      await pending.write(key, null);
      await CheckHistoryService.clearLast();
    });
    final older = CheckProtocol.fromJson({...shown.toJson(), 'id': 'older'});
    final otherUser = CheckProtocol.fromJson(
        {...shown.toJson(), 'ownerUserId': 'other-owner'});
    final otherScope = CheckProtocol.fromJson(
        {...shown.toJson(), 'organizationId': 'other-org'});
    for (final p in [
      older,
      otherUser,
      otherScope,
      PersonalProtocolCache.summary(shown)
    ]) {
      await CheckHistoryService.saveLast(p, retainAll: true);
    }
    Future<void> deleteShown() => CheckHistoryService.deleteProtocol(
        protocolId: shown.id, ownerUserId: shown.ownerUserId);
    final newer = CheckProtocol.fromJson({...shown.toJson(), 'revision': 2});
    await PersonalProtocolCache.retain(newer, sample: Uint8List.fromList([7]));
    // The full pending payload was written, but the index still says uploaded.
    await expectLater(deleteShown(), throwsStateError);
    await CheckHistoryService.updateProtocol(
        PersonalProtocolCache.summary(newer, uploaded: false));
    await expectLater(deleteShown(), throwsStateError);
    expect(await pending.read(key), isNotNull);
    expect(CheckHistoryService.checks.value, hasLength(4));
    expect(await PersonalProtocolCache.confirmed(newer), isTrue);
    // Another check becomes the most recent while the dialog is open.
    final latest = CheckProtocol.fromJson({
      ...shown.toJson(),
      'id': 'latest',
      'createdAt': '2026-12-20T00:00:00.000Z'
    });
    await CheckHistoryService.saveLast(latest, retainAll: true);
    await deleteShown();
    await CheckHistoryService.load();
    expect(
        CheckHistoryService.forScope(ownerUserId: shown.ownerUserId)
            .map((p) => p.id),
        ['latest', 'older']);
    expect(CheckHistoryService.forScope(ownerUserId: 'other-owner').single.id,
        shown.id);
    expect(
        CheckHistoryService.forScope(
                ownerUserId: shown.ownerUserId, organizationId: 'other-org')
            .single
            .id,
        shown.id);
    expect(CheckHistoryService.checks.value, hasLength(4));
    expect(CheckHistoryService.lastCheck.value?.id, latest.id);
  });
}

class _FailingStorage extends MockCloudStorage {
  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) async =>
      throw StateError('Offline');
}
