import 'dart:convert';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';

class _Drive extends MockCloudStorage {
  final writes = <CloudAssetUpload>[];
  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) {
    writes.add(upload);
    return super.upload(upload);
  }
}

void main() {
  for (final independent in [false, true]) {
    for (final aiFirst in [false, true]) {
      test('metadata edits and retries: independent=$independent, AI first=$aiFirst', () async {
        final drive = _Drive();
        GoogleDriveProtocolCloudRepository client(_Drive storage) =>
            GoogleDriveProtocolCloudRepository(storage: storage, ownerUserId: 'owner');
        final base = CheckProtocol(id: 'metadata', ownerUserId: 'owner', createdAt: DateTime.utc(2026),
            score: 90, verdict: 'OK', refSize: '', cmpSize: '', labId: '', labMatch: null, stages: const [],
            inspectionDecision: 'approved', aiAnalysisPerformed: true, aiVerdict: 'OK',
            aiReport: const AiAnalysis(verdict:'OK', score: 90, summary:'First report', issues:[], recommendations:[]));
        final ai = CheckProtocol.fromJson({...base.toJson(), 'revision': 2, 'aiVerdict':'Warning',
          'aiReport': const AiAnalysis(verdict:'Warning', score: 85, summary:'Updated report', issues:[], recommendations:['Check print']).toJson()});
        final decision = CheckProtocol.fromJson({...base.toJson(), 'revision': 2, 'inspectionDecision':'blocked',
          'inspectionDecisionNote':'Ink defect', 'inspectionDecisionAt':'2026-12-19T10:00:00.000Z'});
        final image = Uint8List.fromList([1, 2, 3]);
        await client(drive).saveProtocol(base, referenceImage:image, sampleImage:image, previewPng:image);
        final original = List.of(drive.writes);
        for (final edit in aiFirst ? [ai, decision] : [decision, ai]) {
          if (independent) {
            final device = _Drive();
            for (final file in original) { await device.upload(file); }
            device.writes.clear();
            await client(device).saveProtocol(edit);
            for (final file in device.writes) { await drive.upload(file); }
          } else {
            await client(drive).saveProtocol(edit);
          }
        }
        final reopened = client(drive);
        final expected = {...decision.toJson(), 'aiVerdict':ai.aiVerdict, 'aiReport':ai.aiReport!.toJson()};
        Future<void> checkArchive() async {
          final record = (await reopened.listAccessibleProtocols()).single;
          expect(record.conflictRevision, isNull);
          expect(record.protocol.toJson(), expected);
          final zip = ZipDecoder().decodeBytes(await reopened.downloadBundle(base));
          expect(jsonDecode(utf8.decode(zip.findFile('protocol.json')!.content as List<int>)), expected);
        }
        await checkArchive();
        await reopened.saveProtocol(ai);
        await reopened.saveProtocol(decision);
        await checkArchive();
      });
    }
  }
}
