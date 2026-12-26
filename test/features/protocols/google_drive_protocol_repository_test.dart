import 'dart:typed_data';
import 'dart:convert';
import 'package:archive/archive.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';

void main() {
  test('personal Drive archive keeps protocol, sources, and preview', () async {
    final storage = MockCloudStorage(
      location: AssetStorageLocation.googleDrive,
      currentConnection: const CloudConnection(
        state: CloudConnectionState.connected,
      ),
    );
    final repository = GoogleDriveProtocolCloudRepository(
      storage: storage,
      ownerUserId: 'user-1',
    );
    final protocol = CheckProtocol(
      id: 'protocol-1',
      createdAt: DateTime.utc(2026, 10, 26),
      ownerUserId: 'user-1',
      score: 96,
      verdict: 'Проходит',
      refSize: '10x10',
      cmpSize: '10x10',
      labId: 'lab-1',
      labMatch: 97,
      stages: const [],
    );

    await repository.saveProtocol(
      protocol,
      previewPng: Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]),
      referenceImage: Uint8List.fromList([0xff, 0xd8, 0xff, 1]),
      sampleImage: Uint8List.fromList([0xff, 0xd8, 0xff, 2]),
    );

    final records = await repository.listAccessibleProtocols();
    expect(records, hasLength(1));
    expect(records.single.protocol.id, 'protocol-1');
    expect(records.single.referenceAssetId, contains('/reference/'));
    expect(records.single.sampleAssetId, contains('sample.jpg'));
    expect(await repository.loadPreview(records.single), isNotEmpty);

    final approved = CheckProtocol.fromJson({
      ...protocol.toJson(),
      'revision': 2,
      'inspectionDecision': 'approved',
      'inspectionDecisionAt': DateTime.utc(2026, 12, 19).toIso8601String(),
    });
    await repository.saveProtocol(approved);
    final updated = (await repository.listAccessibleProtocols()).single;
    expect(updated.protocol.inspectionDecision, 'approved');
    expect(updated.previewAssetId, records.single.previewAssetId);
    expect(updated.referenceAssetId, records.single.referenceAssetId);
    expect(updated.sampleAssetId, records.single.sampleAssetId);
    expect(await repository.loadPreview(updated), isNotEmpty);
    await expectLater(repository.saveProtocol(protocol), throwsStateError);
    expect(
        (await repository.listAccessibleProtocols())
            .single
            .protocol
            .inspectionDecision,
        'approved');
    await expectLater(
        repository.saveProtocol(CheckProtocol.fromJson(
            {...approved.toJson(), 'inspectionDecision': 'blocked'})),
        throwsStateError);
    await expectLater(
        repository.saveProtocol(
            CheckProtocol.fromJson({...approved.toJson(), 'revision': 3}),
            sampleImage: Uint8List.fromList([9])),
        throwsStateError);

    await expectLater(
        repository.saveProtocol(CheckProtocol.fromJson({
          ...approved.toJson(),
          'ownerUserId': 'other-user',
        })),
        throwsStateError);
    expect(
        (await repository.listAccessibleProtocols())
            .single
            .protocol
            .inspectionDecision,
        'approved');
  });
  test('two authors on one Drive keep separate indexes and same-named assets',
      () async {
    final storage =
        MockCloudStorage(location: AssetStorageLocation.googleDrive);
    final a =
        GoogleDriveProtocolCloudRepository(storage: storage, ownerUserId: 'a');
    final b =
        GoogleDriveProtocolCloudRepository(storage: storage, ownerUserId: 'b');
    CheckProtocol protocol(String owner) => CheckProtocol(
        id: 'same-id',
        createdAt: DateTime.utc(2026, 12, 7),
        ownerUserId: owner,
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const []);
    await a.saveProtocol(protocol('a'), previewPng: Uint8List.fromList([1]));
    await b.saveProtocol(protocol('b'), previewPng: Uint8List.fromList([2]));
    final ar = (await a.listAccessibleProtocols()).single;
    final br = (await b.listAccessibleProtocols()).single;
    expect(ar.ownerUserId, 'a');
    expect(br.ownerUserId, 'b');
    expect(ar.previewAssetId, isNot(br.previewAssetId));
    expect(await a.loadPreview(ar), [1]);
    expect(await b.loadPreview(br), [2]);
    expect(await a.loadPreview(br), isNull);
  });

  test(
      'legacy shared index imports only the current author without rewriting others',
      () async {
    final storage =
        MockCloudStorage(location: AssetStorageLocation.googleDrive);
    CheckProtocol protocol(String owner) => CheckProtocol(
        id: owner,
        createdAt: DateTime.utc(2026, 12, 7),
        ownerUserId: owner,
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const []);
    final legacy = Uint8List.fromList(utf8.encode(jsonEncode([
      for (final owner in ['a', 'b'])
        {'ownerUserId': owner, 'protocol': protocol(owner).toJson()}
    ])));
    await storage.upload(CloudAssetUpload(
        id: 'trimatrix-personal-protocol-index-v1.json',
        name: 'legacy',
        mimeType: 'application/json',
        bytes: legacy));
    final a =
        GoogleDriveProtocolCloudRepository(storage: storage, ownerUserId: 'a');
    expect((await a.listAccessibleProtocols()).single.ownerUserId, 'a');
    await a.saveProtocol(
        CheckProtocol.fromJson({...protocol('a').toJson(), 'revision': 2}));
    final updated = (await a.listAccessibleProtocols()).single;
    expect(updated.protocol.revision, 2);
    expect(await storage.download('trimatrix-personal-protocol-index-v1.json'),
        legacy);
    final b =
        GoogleDriveProtocolCloudRepository(storage: storage, ownerUserId: 'b');
    expect((await b.listAccessibleProtocols()).single.ownerUserId, 'b');
  });
  test(
      'two offline clients publishing from the same Drive snapshot retain both checks',
      () async {
    // Each device reads the same initially empty Drive. Replay their actual
    // writes to one backend, preserving both clients' request order.
    final devices = [_RecordingStorage(), _RecordingStorage()];
    for (final (i, device) in devices.indexed) {
      final client = GoogleDriveProtocolCloudRepository(
          storage: device, ownerUserId: 'owner');
      final protocol = CheckProtocol(
          id: 'device-$i',
          createdAt: DateTime.utc(2026),
          ownerUserId: 'owner',
          score: 90,
          verdict: 'OK',
          refSize: '1x1',
          cmpSize: '1x1',
          labId: '-',
          labMatch: null,
          stages: const []);
      await client.saveProtocol(protocol, previewPng: Uint8List.fromList([i]));
    }
    for (final order in [devices, devices.reversed]) {
      final drive =
          MockCloudStorage(location: AssetStorageLocation.googleDrive);
      for (final device in order) {
        for (final write in device.uploads) {
          await drive.upload(write);
        }
      }
      final reopened = GoogleDriveProtocolCloudRepository(
          storage: drive, ownerUserId: 'owner');
      final checks = await reopened.listAccessibleProtocols();
      expect(checks.map((r) => r.protocol.id),
          unorderedEquals(['device-0', 'device-1']));
      for (final check in checks) {
        expect(await reopened.loadPreview(check),
            [int.parse(check.protocol.id.split('-').last)]);
      }
    }
  });

  test(
      'one conflict survives archive reload while two healthy checks remain downloadable',
      () async {
    final initial = CheckProtocol(
        id: 'one',
        ownerUserId: 'owner',
        createdAt: DateTime.utc(2026),
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const []);
    final drive = _RecordingStorage();
    for (final decision in ['approved', 'blocked']) {
      final device = _RecordingStorage();
      final client = GoogleDriveProtocolCloudRepository(
          storage: device, ownerUserId: 'owner');
      await client.saveProtocol(CheckProtocol.fromJson(
          {...initial.toJson(), 'inspectionDecision': decision}));
      for (final write in device.uploads) {
        await drive.upload(write);
      }
    }
    final published = drive.uploads.where((u) => u.archiveCollection != null);
    expect(published.map((u) => u.id).toSet(), hasLength(2));
    expect(published.map((u) => u.archiveRecordId).toSet(), hasLength(1));
    final writer = GoogleDriveProtocolCloudRepository(
        storage: drive, ownerUserId: 'owner');
    for (final (index, id) in ['two', 'three'].indexed) {
      final image = Uint8List.fromList([index + 1]);
      await writer.saveProtocol(
          CheckProtocol.fromJson({...initial.toJson(), 'id': id}),
          sampleImage: image,
          previewPng: image,
          referenceImage: image);
    }
    final reopened = GoogleDriveProtocolCloudRepository(
        storage: drive, ownerUserId: 'owner');
    final checks = await reopened.listAccessibleProtocols();
    expect(checks.map((r) => r.protocol.id),
        unorderedEquals(['one', 'two', 'three']));
    expect(
        checks.singleWhere((r) => r.protocol.id == 'one').conflictRevision, 1);
    final conflict = throwsA(isA<StateError>()
        .having((e) => e.message, 'message', contains('Конфликт')));
    await expectLater(reopened.downloadBundle(initial), conflict);
    await expectLater(
        reopened.saveProtocol(
            CheckProtocol.fromJson({...initial.toJson(), 'revision': 2})),
        conflict);
    await expectLater(reopened.setArchived(initial, true), conflict);
    for (final (index, id) in ['two', 'three'].indexed) {
      final good = checks.singleWhere((r) => r.protocol.id == id);
      expect(good.conflictRevision, isNull);
      final zip = ZipDecoder()
          .decodeBytes(await reopened.downloadBundle(good.protocol));
      expect(
          jsonDecode(utf8.decode(
              zip.findFile('protocol.json')!.content as List<int>))['id'],
          id);
      expect(
          zip.files
              .singleWhere((f) => f.name.startsWith('Карта отличий.'))
              .content,
          [index + 1]);
    }
    final decisions = <String>[];
    await for (final bytes in drive.archiveRows(
        published.first.archiveCollection!,
        recordId: published.first.archiveRecordId)) {
      decisions.add(jsonDecode(utf8.decode(bytes))['protocol']
          ['inspectionDecision'] as String);
    }
    expect(decisions, unorderedEquals(['approved', 'blocked']));
  });

  for (final archiveFirst in [true, false]) {
    test(
        'same check keeps decision and archive flag when archive publishes ${archiveFirst ? "first" : "last"}',
        () async {
      final initial = _RecordingStorage();
      GoogleDriveProtocolCloudRepository client(MockCloudStorage drive) =>
          GoogleDriveProtocolCloudRepository(
              storage: drive, ownerUserId: 'owner');
      final v1 = CheckProtocol(
          id: 'same',
          ownerUserId: 'owner',
          createdAt: DateTime.utc(2026),
          score: 90,
          verdict: 'OK',
          refSize: '1x1',
          cmpSize: '1x1',
          labId: '-',
          labMatch: null,
          stages: const [],
          inspectionDecision: 'approved');
      final image = Uint8List.fromList([1]);
      await client(initial).saveProtocol(v1,
          referenceImage: image, sampleImage: image, previewPng: image);
      final a = _RecordingStorage(), b = _RecordingStorage();
      for (final device in [a, b]) {
        for (final write in initial.uploads) {
          await device.upload(write);
        }
        device.uploads.clear();
      }
      await client(a).setArchived(v1, true);
      await client(b).saveProtocol(CheckProtocol.fromJson(
          {...v1.toJson(), 'revision': 2, 'inspectionDecision': 'blocked'}));
      for (final device in archiveFirst ? [a, b] : [b, a]) {
        for (final write in device.uploads) {
          await initial.upload(write);
        }
      }
      final reopened = client(initial);
      final listed = (await reopened.listAccessibleProtocols()).single.protocol;
      expect((listed.revision, listed.inspectionDecision, listed.archived),
          (2, 'blocked', true));
      final bundle =
          ZipDecoder().decodeBytes(await reopened.downloadBundle(v1));
      final json = jsonDecode(
          utf8.decode(bundle.findFile('protocol.json')!.content as List<int>));
      expect((json['revision'], json['inspectionDecision'], json['archived']),
          (2, 'blocked', true));
      expect(a.uploads, hasLength(1));
      await reopened.setArchived(v1, false);
      final restored =
          (await reopened.listAccessibleProtocols()).single.protocol;
      expect(
          (restored.revision, restored.inspectionDecision, restored.archived),
          (2, 'blocked', false));
    });
  }

  test('concurrent saves in one author archive retain both checks', () async {
    final storage =
        MockCloudStorage(location: AssetStorageLocation.googleDrive);
    final repository =
        GoogleDriveProtocolCloudRepository(storage: storage, ownerUserId: 'a');
    CheckProtocol protocol(String id) => CheckProtocol(
        id: id,
        createdAt: DateTime.utc(2026, 12, 7),
        ownerUserId: 'a',
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const []);
    await Future.wait([
      repository.saveProtocol(protocol('one')),
      repository.saveProtocol(protocol('two'))
    ]);
    expect(
        (await repository.listAccessibleProtocols())
            .map((r) => r.protocol.id)
            .toSet(),
        {'one', 'two'});
  });

  test(
      'folders, immutable references, retries, archive and full ZIP preserve evidence',
      () async {
    final storage = _RecordingStorage();
    const owner = '00000000-0000-0000-0000-000000000001';
    final repository = GoogleDriveProtocolCloudRepository(
        storage: storage, ownerUserId: owner);
    final ref = Uint8List.fromList([0xff, 0xd8, 0xff, 3]);
    final sample = Uint8List.fromList([0xff, 0xd8, 0xff, 4]);
    final preview = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47]);
    final first = CheckProtocol(
        id: 'first',
        ownerUserId: owner,
        createdAt: DateTime.utc(2026, 12, 19),
        referenceId: 'ref',
        sampleNo: 7,
        sampleKey: 'job/7',
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const [],
        inspectionDecision: 'approved',
        executorName: 'Оператор',
        comparisonParameters: const {
          'density': [1, 2, 3, 4]
        },
        aiAnalysisPerformed: true,
        aiReport: const AiAnalysis(
            verdict: 'OK',
            score: 90,
            summary: 'AI summary',
            issues: [],
            recommendations: ['Recommendation']));
    await repository.saveProtocol(first,
        referenceImage: ref, sampleImage: sample, previewPng: preview);
    final original = (await repository.listAccessibleProtocols()).single;
    for (final upload in storage.uploads) {
      expect(
          utf8.encode(upload.id).length +
              utf8.encode('trimatrixAssetId').length,
          lessThanOrEqualTo(124));
      for (final folder in upload.folders) {
        expect(
            utf8.encode(folder.id).length +
                utf8.encode('trimatrixFolderId').length,
            lessThanOrEqualTo(124));
      }
    }
    expect(
        storage.uploads
            .firstWhere((u) => u.name.endsWith('карта отличий.png'))
            .folders
            .map((f) => f.name)
            .first,
        'Эталоны');
    expect(
        storage.uploads
            .firstWhere((u) => u.name.endsWith('карта отличий.png'))
            .folders,
        hasLength(4));
    expect(
        storage.uploads
            .firstWhere((u) => u.id == original.referenceAssetId)
            .folders,
        hasLength(2));
    final second = CheckProtocol.fromJson({
      ...first.toJson(),
      'id': 'second',
      'attemptNumber': 2,
      'inspectionDecision': 'pending'
    });
    await repository.saveProtocol(second,
        referenceImage: ref, sampleImage: sample, previewPng: preview);
    final records = await repository.listAccessibleProtocols();
    expect(records, hasLength(2));
    expect(records.first.referenceAssetId, original.referenceAssetId);
    expect(records.first.sampleAssetId, isNot(original.sampleAssetId));
    expect(records.first.protocol.inspectionDecision, 'pending');
    final archivedAttempt = CheckProtocol.fromJson({
      ...first.toJson(),
      'id': 'archived-later',
      'attemptNumber': 5,
      'archived': true
    });
    final otherAuthor = CheckProtocol.fromJson({
      ...archivedAttempt.toJson(),
      'ownerUserId': 'outsider',
      'attemptNumber': 99
    });
    expect(
        CheckProtocol.nextAttemptNumber(
            first, [archivedAttempt, second, otherAuthor]),
        6);
    await expectLater(repository.setArchived(second, true), throwsStateError);
    await repository.setArchived(first, true);
    var listed = await repository.listAccessibleProtocols();
    expect(
        listed.singleWhere((r) => r.protocol.id == 'first').protocol.archived,
        isTrue);
    final zip =
        ZipDecoder().decodeBytes(await repository.downloadBundle(first));
    expect(zip.files, hasLength(5));
    final report =
        utf8.decode(zip.findFile('Протокол.txt')!.content as List<int>);
    expect(report, contains('AI summary'));
    expect(report, contains('Оператор'));
    final data = jsonDecode(
        utf8.decode(zip.findFile('protocol.json')!.content as List<int>));
    expect(data['comparisonParameters']['density'], [1, 2, 3, 4]);
    expect(zip.findFile('Образец.jpg')!.content, sample);
    expect(await repository.loadReference(first), ref);
    await repository.setArchived(first, false);
    listed = await repository.listAccessibleProtocols();
    expect(
        listed.singleWhere((r) => r.protocol.id == 'first').protocol.archived,
        isFalse);
    await expectLater(
        repository.downloadBundle(CheckProtocol.fromJson(
            {...first.toJson(), 'ownerUserId': 'outsider'})),
        throwsStateError);
    // Same named reference with different pixels must not overwrite old proof.
    final third = CheckProtocol.fromJson({...first.toJson(), 'id': 'third'});
    await repository.saveProtocol(third,
        referenceImage: Uint8List.fromList([9]),
        sampleImage: sample,
        previewPng: preview);
    expect(await repository.loadReference(first), ref);
  });
}

class _RecordingStorage extends MockCloudStorage {
  final List<CloudAssetUpload> uploads = [];
  _RecordingStorage() : super(location: AssetStorageLocation.googleDrive);
  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) {
    uploads.add(upload);
    return super.upload(upload);
  }
}
