import 'dart:convert';
import 'dart:typed_data';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';
import 'check_history_service.dart';
import 'protocol_pending_native.dart'
    if (dart.library.js_interop) 'protocol_pending_web.dart' as pending;

/// Originals stay here until the cloud save commits. Only a small index remains afterwards.
class PersonalProtocolCache {
  static String _key(CheckProtocol p) => '${p.ownerUserId}/${p.id}';
  static final _locks = <String, Future<void>>{};
  static Future<void> _locked(CheckProtocol p, Future<void> Function() action) {
    final task = (_locks[_key(p)] ?? Future<void>.value())
        .catchError((Object _) {})
        .then((_) => action());
    _locks[_key(p)] = task;
    void release() {
      if (identical(_locks[_key(p)], task)) _locks.remove(_key(p));
    }

    task.then<void>((_) => release(),
        onError: (Object _, StackTrace __) => release());
    return task;
  }

  static Future<void> retain(CheckProtocol protocol,
          {Uint8List? reference, Uint8List? sample, Uint8List? preview}) =>
      _locked(protocol, () async {
        final old = await pending.read(_key(protocol));
        final data = old == null
            ? <String, dynamic>{}
            : Map<String, dynamic>.from(jsonDecode(old) as Map);
        if (preview == null && data['preview'] != null) {
          final previous = CheckProtocol.fromJson(
              Map<String, dynamic>.from(data['protocol'] as Map));
          if (!protocol.canInheritDifferenceMap(previous)) data.remove('preview');
        }
        data['protocol'] = protocol.toJson();
        if (reference != null) data['reference'] = base64Encode(reference);
        if (sample != null) data['sample'] = base64Encode(sample);
        if (preview != null) data['preview'] = base64Encode(preview);
        await pending.write(_key(protocol), jsonEncode(data));
      });

  static CheckProtocol summary(CheckProtocol p, {bool uploaded = true}) =>
      CheckProtocol(
        id: p.id,
        revision: p.revision,
        createdAt: p.createdAt,
        ownerUserId: p.ownerUserId,
        organizationId: '',
        jobId: p.jobId,
        jobNumber: p.jobNumber,
        referenceId: p.referenceId,
        referenceLabel: p.referenceLabel,
        sampleLabel: p.sampleLabel,
        sampleNo: p.sampleNo,
        sampleImageId: p.sampleImageId,
        sampleKey: p.sampleKey,
        attemptNumber: p.attemptNumber,
        executorName: p.executorName,
        inspectionDecision: p.inspectionDecision,
        inspectionDecisionAt: p.inspectionDecisionAt,
        archived: p.archived,
        score: 0,
        verdict: '',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        stages: const [],
        localSummary: true,
        cloudLocation: uploaded ? 'Google Drive' : '',
      );

  static Future<CheckProtocol> hydrate(CheckProtocol protocol) async {
    if (!protocol.localSummary || protocol.cloudLocation.isNotEmpty) {
      return protocol;
    }
    final raw = await pending.read(_key(protocol));
    if (raw == null) return protocol;
    return CheckProtocol.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw)['protocol'] as Map));
  }

  static Future<Uint8List?> reference(CheckProtocol protocol) async {
    final raw = await pending.read(_key(protocol));
    if (raw == null) return null;
    final encoded = jsonDecode(raw)['reference'] as String?;
    return encoded == null ? null : base64Decode(encoded);
  }

  static Future<void> confirmed(CheckProtocol protocol) =>
      _locked(protocol, () async {
        final current = CheckHistoryService.checks.value
            .where((p) =>
                p.id == protocol.id &&
                p.ownerUserId == protocol.ownerUserId &&
                p.organizationId.isEmpty)
            .firstOrNull;
        // A newer AI result or decision may already be awaiting upload. Never compact it.
        final raw = await pending.read(_key(protocol));
        if (current != null &&
            raw != null &&
            jsonEncode(jsonDecode(raw)['protocol']) ==
                jsonEncode(protocol.toJson())) {
          await CheckHistoryService.updateProtocol(summary(protocol));
          final deleted = await pending.deleteIfProtocolMatches(
              _key(protocol), jsonEncode(protocol.toJson()));
          if (!deleted) {
            // A different tab may have saved a newer report while the history
            // write was awaiting persistence. Keep its queue and restore a
            // pending index so load/hydrate can offer it for resend after reload.
            final latest = await pending.read(_key(protocol));
            if (latest != null) {
              final newer = CheckProtocol.fromJson(Map<String, dynamic>.from(
                  (jsonDecode(latest) as Map)['protocol'] as Map));
              await CheckHistoryService.updateProtocol(
                  summary(newer, uploaded: false));
            }
          }
        }
      });

  static Future<void> resend(
      CheckProtocol protocol, ProtocolCloudRepository repository) async {
    final raw = await pending.read(_key(protocol));
    if (raw == null) {
      throw StateError('Локальные исходники этой проверки отсутствуют.');
    }
    final data = jsonDecode(raw) as Map;
    final saved = CheckProtocol.fromJson(
        Map<String, dynamic>.from(data['protocol'] as Map));
    Uint8List? bytes(String key) =>
        data[key] == null ? null : base64Decode(data[key] as String);
    await repository.saveProtocol(saved,
        previewPng: bytes('preview'),
        referenceImage: bytes('reference'),
        sampleImage: bytes('sample'));
    await confirmed(saved);
  }
}
