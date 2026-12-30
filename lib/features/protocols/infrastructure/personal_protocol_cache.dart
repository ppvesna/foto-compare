import 'dart:convert';
import 'dart:typed_data';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';
import 'check_history_service.dart';
import 'protocol_pending_native.dart'
    if (dart.library.js_interop) 'protocol_pending_web.dart' as pending;

enum PersonalProtocolMetadataEdit { ai, decision }

/// Originals stay here until the cloud save commits. Only a small index remains afterwards.
class PersonalProtocolCache {
  static String _key(CheckProtocol p) => p.organizationId.isEmpty
      ? '${p.ownerUserId}/${p.id}'
      : 'organization/${p.organizationId}/${p.ownerUserId}/${p.id}';
  static final _locks = <String, Future<void>>{};
  static Future<T> _locked<T>(CheckProtocol p, Future<T> Function() action,
      {bool acrossTabs = false}) {
    final task = (_locks[_key(p)] ?? Future<void>.value())
        .catchError((Object _) {})
        .then((_) =>
            acrossTabs ? pending.withRetainLock(_key(p), action) : action());
    final barrier = task.then<void>((_) {});
    _locks[_key(p)] = barrier;
    void release() {
      if (identical(_locks[_key(p)], barrier)) _locks.remove(_key(p));
    }

    barrier.then<void>((_) => release(),
        onError: (Object _, StackTrace __) => release());
    return task;
  }

  static Future<CheckProtocol> retain(CheckProtocol protocol,
          {Uint8List? reference,
          Uint8List? sample,
          Uint8List? preview,
          PersonalProtocolMetadataEdit? metadataEdit}) =>
      _locked(
          protocol,
          () => _retainPayload(protocol,
              reference: reference,
              sample: sample,
              preview: preview,
              metadataEdit: metadataEdit),
          acrossTabs: true);

  static Future<CheckProtocol> _retainPayload(CheckProtocol protocol,
      {Uint8List? reference,
      Uint8List? sample,
      Uint8List? preview,
      PersonalProtocolMetadataEdit? metadataEdit}) async {
    final old = await pending.read(_key(protocol));
    final data = old == null
        ? <String, dynamic>{}
        : Map<String, dynamic>.from(jsonDecode(old) as Map);
    if (old != null) {
      final previous = CheckProtocol.fromJson(
          Map<String, dynamic>.from(data['protocol'] as Map));
      // Metadata edits carry only their own field group. A concurrent edit
      // may already have written the other group at the same revision.
      if (metadataEdit != null && previous.revision >= protocol.revision - 1) {
        final fields = metadataEdit == PersonalProtocolMetadataEdit.ai
            ? ['aiAnalysisPerformed', 'aiVerdict', 'aiReport']
            : [
                'inspectionDecision',
                'inspectionDecisionNote',
                'inspectionDecisionAt'
              ];
        final incoming = protocol.toJson();
        protocol = CheckProtocol.fromJson({
          ...previous.toJson(),
          'revision': previous.revision + 1,
          for (final field in fields) field: incoming[field],
        });
      }
      if (preview == null && !protocol.canInheritDifferenceMap(previous)) {
        data.remove('preview');
      }
    }
    data['protocol'] = protocol.toJson();
    if (reference != null) data['reference'] = base64Encode(reference);
    if (sample != null) data['sample'] = base64Encode(sample);
    if (preview != null) data['preview'] = base64Encode(preview);
    await pending.write(_key(protocol), jsonEncode(data));
    return protocol;
  }

  /// Keep the full organization index and originals on the device until
  /// the organization's own server has confirmed the exact revision.
  static Future<CheckProtocol> retainOrganization(
    CheckProtocol protocol, {
    Uint8List? reference,
    Uint8List? sample,
    Uint8List? preview,
  }) async {
    if (protocol.organizationId.isEmpty || protocol.ownerUserId.isEmpty) {
      throw StateError('Не задана область организации.');
    }
    return _locked(protocol, () async {
      final queued = await _retainPayload(
          CheckProtocol.fromJson({
            ...protocol.toJson(),
            'organizationUploadPending': true,
            'cloudLocation': '',
          }),
          reference: reference,
          sample: sample,
          preview: preview);
      await CheckHistoryService.saveLast(queued, retainAll: true);
      return queued;
    }, acrossTabs: true);
  }

  /// Send the persisted payload (not resized/aligned substitutes).
  /// Keep its originals locally even after acknowledgement.
  static Future<bool> syncOrganization(
          CheckProtocol protocol, ProtocolCloudRepository repository) =>
      _locked(protocol, () async {
        if (protocol.organizationId.isEmpty ||
            repository is! OrganizationProtocolUpload ||
            !await (repository as OrganizationProtocolUpload)
                .canUploadOrganizationProtocol()) {
          return false;
        }
        final raw = await pending.read(_key(protocol));
        if (raw == null) return false;
        final data = jsonDecode(raw) as Map;
        final queued = CheckProtocol.fromJson(
            Map<String, dynamic>.from(data['protocol'] as Map));
        if (!queued.organizationUploadPending ||
            queued.id != protocol.id ||
            queued.ownerUserId != protocol.ownerUserId ||
            queued.organizationId != protocol.organizationId) {
          return false;
        }
        Uint8List? bytes(String name) =>
            data[name] == null ? null : base64Decode(data[name] as String);
        final reference = bytes('reference'), sample = bytes('sample');
        if (reference == null || sample == null) {
          throw StateError('Локальные исходники проверки отсутствуют.');
        }
        final confirmed = CheckProtocol.fromJson({
          ...queued.toJson(),
          'organizationUploadPending': false,
          'cloudLocation': 'Сервер организации',
        });
        await repository.saveProtocol(confirmed,
            previewPng: bytes('preview'),
            referenceImage: reference,
            sampleImage: sample);
        await CheckHistoryService.updateProtocol(confirmed);
        data['protocol'] = confirmed.toJson();
        await pending.write(_key(queued), jsonEncode(data));
        return true;
      }, acrossTabs: true);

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

  /// True only when the acknowledged upload leaves no pending payload.
  static Future<bool> confirmed(CheckProtocol protocol) =>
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
              return false;
            }
          }
          return true;
        }
        return raw == null;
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
