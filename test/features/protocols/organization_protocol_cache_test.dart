import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_bundle.dart';
import 'package:photo_compare/features/references/infrastructure/reference_storage.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:archive/archive.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_pending_native.dart'
    if (dart.library.js_interop) 'package:photo_compare/features/protocols/infrastructure/protocol_pending_web.dart'
    as pending;

class _LocalPath extends PathProviderPlatform {
  final String path;
  _LocalPath(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _OrganizationServer
    implements ProtocolCloudRepository, OrganizationProtocolUpload {
  bool connected = false;
  bool fails = false;
  int uploads = 0;
  CheckProtocol? receivedProtocol;
  Uint8List? reference, sample, preview;
  @override
  Future<bool> canUploadOrganizationProtocol() async => connected;
  @override
  Future<void> saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
  }) async {
    uploads++;
    if (fails) throw StateError('Server offline');
    receivedProtocol = protocol;
    reference = referenceImage;
    sample = sampleImage;
    preview = previewPng;
  }

  @override
  Future<List<CloudProtocolRecord>> listAccessibleProtocols(
          {int limit = 30}) async =>
      [];
  @override
  Future<Uint8List?> loadPreview(CloudProtocolRecord record) async => null;
}

// Restore the persisted index without relying on either in-memory cache.
Future<void> _reloadHistory() async {
  CheckHistoryService.checks.value = [];
  CheckHistoryService.lastCheck.value = null;
  SharedPreferences.resetStatic();
  await CheckHistoryService.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'organization originals and pending status survive reload and server failure',
      () async {
    if (!kIsWeb) {
      final dir = await Directory.systemTemp.createTemp('org-check-cache-test');
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _LocalPath(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = old;
        await dir.delete(recursive: true);
      });
    }
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final check = CheckProtocol(
        id: CheckProtocol.newId(),
        ownerUserId: 'owner',
        organizationId: 'organization',
        jobId: 'job',
        createdAt: DateTime.utc(2026, 12, 30),
        score: 85,
        verdict: 'Внимание',
        refSize: '3000x3000',
        cmpSize: '3000x3000',
        labId: '',
        labMatch: null,
        stages: const []);
    // A confirmed organization check deliberately retains its originals.
    // Clean up this unique fixture only, including IndexedDB on Chrome.
    addTearDown(() async {
      await pending.write(
          'organization/${check.organizationId}/${check.ownerUserId}/${check.id}',
          null);
    });
    final ref = Uint8List.fromList([1, 2, 3]);
    final sample = Uint8List.fromList([4, 5, 6]);
    final preview = Uint8List.fromList([7, 8]);
    final queued = await PersonalProtocolCache.retainOrganization(check,
        reference: ref, sample: sample, preview: preview);
    final server = _OrganizationServer();
    expect(queued.organizationUploadPending, isTrue);
    expect(
        await PersonalProtocolCache.syncOrganization(queued, server), isFalse);
    expect(server.uploads, 0);
    await _reloadHistory();
    final restored = CheckHistoryService.forScope(
            ownerUserId: 'owner', organizationId: 'organization')
        .single;
    expect(restored.organizationUploadPending, isTrue);
    expect(restored.score, 85);
    expect(await PersonalProtocolCache.reference(restored), ref);
    expect(CheckHistoryService.forScope(ownerUserId: 'owner'), isEmpty);
    await expectLater(
        CheckHistoryService.deleteProtocol(
            protocolId: restored.id,
            ownerUserId: 'owner',
            organizationId: 'organization'),
        throwsStateError);
    server.connected = true;
    server.fails = true;
    await expectLater(PersonalProtocolCache.syncOrganization(restored, server),
        throwsStateError);
    await _reloadHistory();
    expect(CheckHistoryService.checks.value.single.organizationUploadPending,
        isTrue);
    server.fails = false;
    expect(
        await PersonalProtocolCache.syncOrganization(restored, server), isTrue);
    expect(server.receivedProtocol, isNotNull);
    expect(server.receivedProtocol!.organizationUploadPending, isFalse);
    expect(server.receivedProtocol!.organizationId, 'organization');
    expect(server.reference, ref);
    expect(server.sample, sample);
    expect(server.preview, preview);
    await _reloadHistory();
    expect(CheckHistoryService.checks.value.single.organizationUploadPending,
        isFalse);
    expect(CheckHistoryService.checks.value.single.cloudLocation,
        'Сервер организации');
    expect(await PersonalProtocolCache.reference(restored), ref);
    expect(await PersonalProtocolCache.syncOrganization(restored, server),
        isFalse);
    expect(server.uploads, 2);
  });
  test('discard releases only draft payload and preserves production history',
      () async {
    if (!kIsWeb) {
      final dir = await Directory.systemTemp.createTemp('org-discard-test');
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _LocalPath(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = old;
        await dir.delete(recursive: true);
      });
    }
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final ref = Uint8List.fromList([1, 2, 3]);
    final sample = Uint8List.fromList([4, 5, 6]);
    final map = Uint8List.fromList([7, 8, 9]);
    final at = DateTime.utc(2026, 12, 30);
    final owner = CheckProtocol.newId();
    final references =
        ReferenceStorage(ownerUserId: owner, organizationId: 'organization');
    final reference = await references.saveProfile(bytes: ref, label: 'Job');
    await references.bindToJob(jobId: 'job', referenceId: reference.id);
    addTearDown(references.clear);

    String key(CheckProtocol p) => p.organizationId.isEmpty
        ? '${p.ownerUserId}/${p.id}'
        : 'organization/${p.organizationId}/${p.ownerUserId}/${p.id}';
    Future<CheckProtocol> draft(
        {String? id, String org = 'organization'}) async {
      final check = CheckProtocol(
        id: id ?? CheckProtocol.newId(),
        ownerUserId: owner,
        organizationId: org,
        jobId: 'job',
        referenceId: reference.id,
        createdAt: at,
        score: 85,
        verdict: 'Внимание',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        inspectionDecision: 'blocked',
        inspectionDecisionNote: 'Не соответствует',
        inspectionDecisionAt: at,
        comparisonParameters: const {'detail': 'comparison'},
        stages: const [
          CheckProtocolStage(name: 'OCR', status: 'OK', metric: '', comment: '')
        ],
        archiveState: 'draft',
      );
      addTearDown(() => pending.write(key(check), null));
      await PersonalProtocolCache.retain(check,
          reference: ref, sample: sample, preview: map);
      await CheckHistoryService.saveLast(check, retainAll: true);
      return check;
    }

    final refused = await draft();
    final other = await draft();
    final personal = await draft(id: refused.id, org: '');
    final savedDraft = await draft();
    final saved = await PersonalProtocolCache.archive(savedDraft, 'device');
    final queuedDraft = await draft();
    final queued =
        await PersonalProtocolCache.archive(queuedDraft, 'organizationDrive');
    final untouched = {
      for (final p in [other, personal, saved, queued])
        key(p): await pending.read(key(p)),
    };
    final discarded = await PersonalProtocolCache.discardDraft(refused);
    expect(discarded.isDiscarded, isTrue);
    expect(discarded.inspectionDecision, 'blocked');
    expect(discarded.inspectionDecisionNote, 'Не соответствует');
    expect(discarded.inspectionDecisionAt, at);
    expect(discarded.score, 85);
    expect(discarded.comparisonParameters, isEmpty);
    expect(discarded.stages, isEmpty);
    final compact = (await pending.read(key(refused)))!;
    expect((jsonDecode(compact) as Map).keys, ['protocol']);
    expect(await PersonalProtocolCache.reference(refused), isNull);
    expect(await PersonalProtocolCache.localBundle(refused), isNull);

    // A repeat refusal or a stale tab carrying the old photos must not
    // recreate the payload or discard an already saved/queued archive.
    expect((await PersonalProtocolCache.discardDraft(refused)).isDiscarded,
        isTrue);
    expect(
        (await PersonalProtocolCache.retain(refused,
                reference: ref, sample: sample, preview: map))
            .isDiscarded,
        isTrue);
    expect(await pending.read(key(refused)), compact);
    expect(
        (await PersonalProtocolCache.discardDraft(savedDraft))
            .isExplicitlySaved,
        isTrue);
    expect(
        (await PersonalProtocolCache.discardDraft(queuedDraft))
            .archiveUploadPending,
        isTrue);
    for (final entry in untouched.entries) {
      expect(await pending.read(entry.key), entry.value);
    }
    expect((await references.loadForJob('job'))!.bytes, ref);

    await _reloadHistory();
    final restored = CheckHistoryService.forScope(
        ownerUserId: owner, organizationId: 'organization');
    expect(restored.length, 4);
    final card = restored.singleWhere((p) => p.id == refused.id);
    expect(card.toJson(), discarded.toJson());
    expect(restored.singleWhere((p) => p.id == queued.id).archiveUploadPending,
        isTrue);
    expect(CheckHistoryService.forScope(ownerUserId: owner).single.isDraft,
        isTrue);
    expect(await PersonalProtocolCache.reference(card), isNull);
    expect(await PersonalProtocolCache.localBundle(saved), isNotNull);
    expect(await PersonalProtocolCache.localBundle(queued), isNotNull);

    final decided = await PersonalProtocolCache.retain(
        CheckProtocol.fromJson({
          ...refused.toJson(),
          'revision': refused.revision + 1,
          'inspectionDecisionNote': 'Уточнение оператора',
        }),
        metadataEdit: PersonalProtocolMetadataEdit.decision,
        reference: ref,
        sample: sample,
        preview: map);
    await CheckHistoryService.updateProtocol(decided);
    expect(decided.isDiscarded, isTrue);
    expect(decided.inspectionDecision, 'blocked');
    expect(decided.inspectionDecisionNote, 'Уточнение оператора');
    expect((jsonDecode((await pending.read(key(refused)))!) as Map).keys,
        ['protocol']);

    // The same path is used for a personal refusal, with no scope leakage.
    expect((await PersonalProtocolCache.discardDraft(personal)).isDiscarded,
        isTrue);
    expect(await PersonalProtocolCache.reference(personal), isNull);
    await _reloadHistory();
    expect(CheckHistoryService.forScope(ownerUserId: owner).single.isDiscarded,
        isTrue);
    expect(
        CheckHistoryService.forScope(
                ownerUserId: owner, organizationId: 'organization')
            .singleWhere((p) => p.id == refused.id)
            .toJson(),
        decided.toJson());
    expect((await references.loadForJob('job'))!.bytes, ref);
  });
  test('manual save, discard, automatic save and failed archive upload',
      () async {
    if (!kIsWeb) {
      final dir = await Directory.systemTemp.createTemp('org-archive-test');
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _LocalPath(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = old;
        await dir.delete(recursive: true);
      });
    }
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final ref = Uint8List.fromList([1, 2, 3]);
    final sample = Uint8List.fromList([4, 5, 6]);
    final map = Uint8List.fromList([7, 8]);
    final server = _OrganizationServer()..connected = true;
    Future<CheckProtocol> draft() async {
      final check = CheckProtocol(
        id: CheckProtocol.newId(),
        ownerUserId: 'owner',
        organizationId: 'organization',
        jobId: 'job',
        createdAt: DateTime.utc(2026, 12, 30),
        score: 85,
        verdict: 'Внимание',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        stages: const [],
        archiveState: 'draft',
      );
      addTearDown(() =>
          pending.write('organization/organization/owner/${check.id}', null));
      await PersonalProtocolCache.retain(check,
          reference: ref, sample: sample, preview: map);
      await CheckHistoryService.saveLast(check, retainAll: true);
      return check;
    }

    final manual = await draft();
    final stillDraft = await PersonalProtocolCache.archiveAfterComparison(
        manual, 'organizationDrive',
        autoSave: false);
    expect(stillDraft.isDraft, isTrue);
    expect(await PersonalProtocolCache.localBundle(manual), isNull);
    expect((await PersonalProtocolCache.syncArchive(manual, server)).isDraft,
        isTrue);
    expect(server.uploads, 0);
    final saved =
        await PersonalProtocolCache.archive(manual, 'organizationDrive');
    expect(saved.archiveUploadPending, isTrue);
    final zip = (await PersonalProtocolCache.localBundle(saved))!;
    expect(ZipDecoder().decodeBytes(zip).files.length, 5);
    expect(ProtocolBundle.extract(zip, 'Эталон.'), ref);
    expect(ProtocolBundle.extract(zip, 'Образец.'), sample);
    expect(ProtocolBundle.extract(zip, 'Карта отличий.'), map);
    final again =
        await PersonalProtocolCache.archive(manual, 'organizationDrive');
    expect(again.id, saved.id);
    expect(
        CheckHistoryService.checks.value.where((p) => p.id == saved.id).length,
        1);
    server.fails = true;
    await expectLater(
        PersonalProtocolCache.syncArchive(saved, server), throwsStateError);
    await _reloadHistory();
    final restored = CheckHistoryService.checks.value.single;
    expect(restored.archiveUploadPending, isTrue);
    expect(await PersonalProtocolCache.localBundle(restored), zip);
    server.fails = false;
    final confirmed = await PersonalProtocolCache.syncArchive(restored, server);
    expect(confirmed.archiveUploadPending, isFalse);
    expect(confirmed.cloudLocation, 'Сервер организации');
    expect(server.receivedProtocol!.id, saved.id);
    await PersonalProtocolCache.syncArchive(restored, server);
    expect(server.uploads, 2);

    final refused = await draft();
    final discarded = await PersonalProtocolCache.discardDraft(refused);
    expect(discarded.isDiscarded, isTrue);
    expect(await PersonalProtocolCache.localBundle(discarded), isNull);
    expect(
        (await PersonalProtocolCache.syncArchive(discarded, server))
            .isDiscarded,
        isTrue);
    expect(server.uploads, 2);

    final automatic = await draft();
    final scope = StorageSettingsScope.organization('organization');
    await StorageSettingsService.save(
        StorageSettings.defaults.copyWith(autoSave: true),
        scope: scope);
    final settings = await StorageSettingsService.load(scope: scope);
    final local = await PersonalProtocolCache.archiveAfterComparison(
        automatic, settings.primaryLocation.name,
        autoSave: settings.autoSave);
    expect(local.isExplicitlySaved, isTrue);
    expect(local.archiveUploadPending, isFalse);
    expect(await PersonalProtocolCache.localBundle(local), isNotNull);
    expect(server.uploads, 2);
  });
}
