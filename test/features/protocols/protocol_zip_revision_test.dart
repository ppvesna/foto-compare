import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_bundle.dart';

class _PausedDownload extends MockCloudStorage {
  String? pauseId;
  final started = Completer<void>();
  final resume = Completer<void>();

  @override
  Future<Uint8List> download(String assetId,
      {CloudAssetScope scope = const CloudAssetScope.personal()}) async {
    if (assetId == pauseId) {
      pauseId = null;
      started.complete();
      await resume.future;
    }
    return super.download(assetId, scope: scope);
  }
}

void main() {
  final v1 = CheckProtocol(
      id: 'zip',
      ownerUserId: 'owner',
      createdAt: DateTime.utc(2026),
      score: 90,
      verdict: 'First',
      refSize: '',
      cmpSize: '',
      labId: '',
      labMatch: null,
      stages: const []);
  final v2 = CheckProtocol.fromJson(
      {...v1.toJson(), 'revision': 2, 'score': 70, 'verdict': 'Second'});
  final map1 = Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 13, 10, 26, 10, 1]);
  final map2 = Uint8List.fromList([...map1, 2]);
  GoogleDriveProtocolCloudRepository client(MockCloudStorage drive) =>
      GoogleDriveProtocolCloudRepository(storage: drive, ownerUserId: 'owner');
  Future<void> seed(GoogleDriveProtocolCloudRepository repo) =>
      repo.saveProtocol(v1,
          referenceImage: map1, sampleImage: map2, previewPng: map1);
  void expectSnapshot(Uint8List bytes, CheckProtocol protocol, Uint8List map) {
    final zip = ZipDecoder().decodeBytes(bytes);
    expect(
        jsonDecode(
            utf8.decode(zip.findFile('protocol.json')!.content as List<int>)),
        protocol.toJson());
    expect(utf8.decode(zip.findFile('Протокол.txt')!.content as List<int>),
        ProtocolBundle.report(protocol));
    expect(zip.findFile('Карта отличий.png')!.content, map);
  }

  test('readable report hides technical JSON but ZIP preserves all parameters',
      () {
    final protocol = CheckProtocol.fromJson({
      ...v1.toJson(),
      'cameraProfileName': 'Камера 1',
      'deltaEFormula': 'ΔE00',
      'apertureMm': 5,
      'captureLighting': 'D50',
      'captureFilter': 'Без фильтра',
      'comparisonAlgorithm': 'trimatrix',
      'comparisonParameters': {
        'cameraProfile': {
          'internalCoefficients': [1, 2, 3]
        },
        'referenceLayout': {
          'homography': [1, 0, 0]
        },
      },
    });
    final bytes = ProtocolBundle.full(protocol,
        reference: map1, sample: map2, preview: map1);
    expectSnapshot(bytes, protocol, map1);
    final zip = ZipDecoder().decodeBytes(bytes);
    final report =
        utf8.decode(zip.findFile('Протокол.txt')!.content as List<int>);
    expect(report, contains('Профиль камеры: Камера 1'));
    expect(report, contains('Формула цветового различия: ΔE00'));
    expect(report, contains('Освещение: D50'));
    expect(report, contains('Алгоритм: Trimatrix'));
    expect(report, isNot(contains('internalCoefficients')));
    expect(report, isNot(contains('homography')));
    expect(report, isNot(contains('referenceLayout')));
    expect(ProtocolBundle.readProtocol(bytes).comparisonParameters,
        protocol.comparisonParameters);
  });

  test(
      'a ZIP in progress keeps its resolved revision while a new map is published',
      () async {
    final drive = _PausedDownload();
    final repo = client(drive);
    await seed(repo);
    drive.pauseId =
        (await repo.listAccessibleProtocols()).single.previewAssetId!;
    final downloading = repo.downloadBundle(v1);
    await drive.started.future.timeout(const Duration(seconds: 5));
    try {
      await client(drive).saveProtocol(v2, previewPng: map2);
    } finally {
      drive.resume.complete();
    }
    expectSnapshot(await downloading, v1, map1);
    expectSnapshot(await repo.downloadBundle(v1), v2, map2);
  });

  test('wrong bytes returned under the selected map ID cannot enter the ZIP',
      () async {
    final drive = MockCloudStorage();
    final repo = client(drive);
    await seed(repo);
    final id = (await repo.listAccessibleProtocols()).single.previewAssetId!;
    await drive.upload(CloudAssetUpload(
        id: id, name: 'changed.png', mimeType: 'image/png', bytes: map2));
    await expectLater(repo.downloadBundle(v1), throwsStateError);
  });

  for (final (label, isReference) in [('Эталон', true), ('Образец', false)]) {
    test('ZIP rejects substituted $label bytes under the original ID',
        () async {
      final drive = MockCloudStorage();
      final repo = client(drive);
      await seed(repo);
      final row = (await repo.listAccessibleProtocols()).single;
      final id = isReference ? row.referenceAssetId! : row.sampleAssetId!;
      await drive.upload(CloudAssetUpload(
          id: id,
          name: 'replaced.png',
          mimeType: 'image/png',
          bytes: isReference ? map2 : map1));
      await expectLater(
          repo.downloadBundle(v1),
          throwsA(isA<StateError>()
              .having((error) => error.message, 'message', contains(label))));
    });
  }

  for (final fingerprinted in [true, false]) {
    test('AI then decision preserve map bytes (fingerprinted: $fingerprinted)',
        () async {
      final repo = client(MockCloudStorage());
      final first = CheckProtocol.fromJson({
        ...v1.toJson(),
        if (fingerprinted)
          'differenceMapDigest': sha256.convert(map1).toString()
      });
      await repo.saveProtocol(first,
          referenceImage: map1, sampleImage: map2, previewPng: map1);
      final id = (await repo.listAccessibleProtocols()).single.previewAssetId;
      final ai = CheckProtocol.fromJson({
        ...first.toJson(),
        'revision': 2,
        'aiAnalysisPerformed': true,
        'aiVerdict': 'OK',
        'aiReport': const AiAnalysis(
            verdict: 'OK',
            score: 93,
            summary: 'AI summary',
            issues: [],
            recommendations: []).toJson()
      });
      final decision = CheckProtocol.fromJson(
          {...ai.toJson(), 'revision': 3, 'inspectionDecision': 'blocked'});
      for (final updated in [ai, decision]) {
        await repo.saveProtocol(updated);
        expect(
            (await repo.listAccessibleProtocols()).single.previewAssetId, id);
        expectSnapshot(await repo.downloadBundle(updated), updated, map1);
      }
    });
  }

  test('legacy index without source digests still exports both originals',
      () async {
    final origin = client(MockCloudStorage());
    await seed(origin);
    final old = (await origin.listAccessibleProtocols()).single;
    final drive = MockCloudStorage();
    for (final (id, bytes) in [
      (old.referenceAssetId!, map1),
      (old.sampleAssetId!, map2),
      (old.previewAssetId!, map1)
    ]) {
      await drive.upload(CloudAssetUpload(
          id: id, name: id, mimeType: 'image/png', bytes: bytes));
    }
    await drive.upload(CloudAssetUpload(
        id: 'trimatrix-owner-protocol-index-v1.json',
        name: 'legacy',
        mimeType: 'application/json',
        bytes: Uint8List.fromList(utf8.encode(jsonEncode([
          {
            'ownerUserId': 'owner',
            'protocol': v1.toJson(),
            'referenceAssetId': old.referenceAssetId,
            'sampleAssetId': old.sampleAssetId,
            'previewAssetId': old.previewAssetId
          }
        ])))));
    final bytes = await client(drive).downloadBundle(v1);
    expectSnapshot(bytes, v1, map1);
    final zip = ZipDecoder().decodeBytes(bytes);
    expect(zip.findFile('Эталон.png')!.content, map1);
    expect(zip.findFile('Образец.png')!.content, map2);
  });

  test('a recalculation without its map cannot export the previous map',
      () async {
    final repo = client(MockCloudStorage());
    await seed(repo);
    await repo.saveProtocol(v2);
    await expectLater(repo.downloadBundle(v2), throwsStateError);
  });
}
