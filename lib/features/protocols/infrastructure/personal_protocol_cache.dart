import 'dart:convert';
import 'dart:typed_data';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';
import 'check_history_service.dart';
import 'protocol_bundle.dart';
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
      // A stale tab must not recreate the discarded originals. A decision
      // already in flight can still update the production card below.
      if (previous.isDiscarded &&
          (metadataEdit != PersonalProtocolMetadataEdit.decision ||
              previous.revision < protocol.revision - 1)) {
        return previous;
      }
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
      if (previous.isDiscarded) {
        await pending.write(
            _key(protocol), jsonEncode({'protocol': protocol.toJson()}));
        return protocol;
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

  static Future<CheckProtocol> archiveAfterComparison(
      CheckProtocol protocol, String destination,
      {required bool autoSave}) async {
    if (!autoSave && !protocol.isExplicitlySaved) return protocol;
    return archive(protocol, destination);
  }

  /// Persist a complete archive under the existing scoped cache key. The
  /// destination is captured at save time so a later settings change cannot
  /// redirect an already queued check.
  static Future<CheckProtocol> archive(
          CheckProtocol protocol, String destination) =>
      _locked(protocol, () async {
        final data = await _readPayload(protocol);
        final current = _protocol(data);
        if (current.isDiscarded) throw StateError('Черновик отклонён.');
        if (current.isExplicitlySaved &&
            current.archiveDestination == destination &&
            data['bundleRevision'] == current.revision &&
            data['bundle'] != null) {
          await CheckHistoryService.saveLast(current, retainAll: true);
          return current;
        }
        final saved = CheckProtocol.fromJson({
          ...current.toJson(),
          'archiveState': 'saved',
          'archiveDestination': destination,
          'organizationUploadPending': destination == 'organizationDrive',
          'cloudLocation': '',
        });
        final ref = _bytes(data, 'reference');
        final sample = _bytes(data, 'sample');
        final preview = _bytes(data, 'preview');
        if (ref == null || sample == null || preview == null) {
          throw StateError(
              'Не все исходники и карта отличий проверки доступны.');
        }
        data['bundle'] = base64Encode(ProtocolBundle.full(saved,
            reference: ref, sample: sample, preview: preview));
        data['bundleRevision'] = saved.revision;
        data['protocol'] = saved.toJson();
        await pending.write(_key(saved), jsonEncode(data));
        await CheckHistoryService.saveLast(saved, retainAll: true);
        return saved;
      }, acrossTabs: true);

  static Future<CheckProtocol> discardDraft(CheckProtocol protocol) =>
      _locked(protocol, () async {
        final data = await _readPayload(protocol);
        final current = _protocol(data);
        // Check the persisted state, not the potentially stale screen state.
        if ((!current.isDraft && !current.isDiscarded) ||
            current.organizationUploadPending ||
            current.archiveDestination.isNotEmpty ||
            current.archiveAssetId.isNotEmpty ||
            current.cloudLocation.isNotEmpty ||
            current.localSummary ||
            data['bundle'] != null) {
          return current;
        }
        final discarded = CheckProtocol.fromJson({
          ...current.toJson()
            ..remove('aiReport')
            ..remove('differenceMapDigest'),
          'archiveState': 'discarded',
          'comparisonParameters': <String, dynamic>{},
          'stages': [],
        });
        // Replace the payload atomically; keep only the production metadata
        // and a discard marker, never the originals or difference map.
        await pending.write(
            _key(current), jsonEncode({'protocol': discarded.toJson()}));
        await CheckHistoryService.updateProtocol(discarded);
        return discarded;
      }, acrossTabs: true);

  static Future<Uint8List?> localBundle(CheckProtocol protocol) async {
    final raw = await pending.read(_key(protocol));
    if (raw == null) return null;
    final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
    final current = _protocol(data);
    return current.isExplicitlySaved &&
            data['bundleRevision'] == current.revision
        ? _bytes(data, 'bundle')
        : null;
  }

  static Future<CheckProtocol> syncArchive(
          CheckProtocol protocol, ProtocolCloudRepository repository) =>
      _locked(protocol, () async {
        final data = await _readPayload(protocol);
        final current = _protocol(data);
        if (!current.archiveUploadPending) {
          if (current.isExplicitlySaved)
            await CheckHistoryService.saveLast(current, retainAll: true);
          return current;
        }
        if (data['bundleRevision'] != current.revision ||
            data['bundle'] == null) {
          throw StateError('Архив проверки ещё не подготовлен.');
        }
        final org = current.archiveDestination == 'organizationDrive';
        if (org &&
            (repository is! OrganizationProtocolUpload ||
                !await (repository as OrganizationProtocolUpload)
                    .canUploadOrganizationProtocol())) {
          return current;
        }
        if (!org && repository is! PersonalProtocolArchive) return current;
        final confirmed = CheckProtocol.fromJson({
          ...current.toJson(),
          'cloudLocation': org ? 'Сервер организации' : 'Google Drive',
          'organizationUploadPending': false,
        });
        await repository.saveProtocol(confirmed,
            previewPng: _bytes(data, 'preview'),
            referenceImage: _bytes(data, 'reference'),
            sampleImage: _bytes(data, 'sample'));
        data['protocol'] = confirmed.toJson();
        await pending.write(_key(confirmed), jsonEncode(data));
        await CheckHistoryService.updateProtocol(confirmed);
        return confirmed;
      }, acrossTabs: true);

  static Future<Map<String, dynamic>> _readPayload(
      CheckProtocol protocol) async {
    final raw = await pending.read(_key(protocol));
    if (raw == null)
      throw StateError('Локальные исходники проверки отсутствуют.');
    return Map<String, dynamic>.from(jsonDecode(raw) as Map);
  }

  static CheckProtocol _protocol(Map<String, dynamic> data) =>
      CheckProtocol.fromJson(
          Map<String, dynamic>.from(data['protocol'] as Map));
  static Uint8List? _bytes(Map<String, dynamic> data, String key) =>
      data[key] == null ? null : base64Decode(data[key] as String);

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
      CheckProtocol protocol, ProtocolCloudRepository repository) async {
    if (protocol.isExplicitlySaved) {
      return !(await syncArchive(protocol, repository)).archiveUploadPending;
    }
    if (protocol.isDraft || protocol.isDiscarded) return false;
    return _locked(protocol, () async {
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
  }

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
    if (protocol.isDraft || protocol.isDiscarded) {
      throw StateError('Черновик не сохранён.');
    }
    if (protocol.isExplicitlySaved) {
      await syncArchive(protocol, repository);
      return;
    }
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
