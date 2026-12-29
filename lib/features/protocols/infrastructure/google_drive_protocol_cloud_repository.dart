import 'dart:convert';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

import '../../../capabilities/storage/storage.dart';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';
import 'protocol_bundle.dart';

class GoogleDriveProtocolCloudRepository
    implements ProtocolCloudRepository, PersonalProtocolArchive {
  static const _legacyIndexAssetId =
      'trimatrix-personal-protocol-index-v1.json';
  String get _indexAssetId => 'trimatrix-$ownerUserId-protocol-index-v1.json';
  String _assetId(String suffix) => 'users/$ownerUserId/$suffix';
  String _token(String value) => base64Url
      .encode(sha256.convert(utf8.encode(_assetId(value))).bytes)
      .replaceAll('=', '');

  String _previewId(String protocolId, String digest) =>
      'preview-${_token('$protocolId/$digest')}.png';

  Object? _ordered(Object? value) {
    if (value is Map) {
      final keys = value.keys.map((k) => k.toString()).toList()..sort();
      return {for (final key in keys) key: _ordered(value[key])};
    }
    if (value is List) return value.map(_ordered).toList();
    return value;
  }

  String _payload(CheckProtocol p) =>
      jsonEncode(_ordered({...p.toJson(), 'archived': false}));

  static const _aiFields = ['aiAnalysisPerformed', 'aiVerdict', 'aiReport'];
  static const _decisionFields = ['inspectionDecision', 'inspectionDecisionNote', 'inspectionDecisionAt'];

  bool _equal(Object? a, Object? b) =>
      jsonEncode(_ordered(a)) == jsonEncode(_ordered(b));

  // Three-way merge: a report (including its verdict) and a decision
  // (including note and timestamp) are each indivisible.
  CheckProtocol? _mergeMetadata(CheckProtocol? base, CheckProtocol left, CheckProtocol right) {
    if (base == null) return null;
    Map<String, dynamic> comparison(CheckProtocol p) => p.toJson()
      ..removeWhere((k, _) => _aiFields.contains(k) || _decisionFields.contains(k) ||
          k == 'revision' || k == 'archived');
    if (!_equal(comparison(left), comparison(right)) ||
        !_equal(comparison(base), comparison(left))) return null;
    final result = left.toJson();
    for (final fields in [_aiFields, _decisionFields]) {
      Map<String, dynamic> group(CheckProtocol p) {
        final data = p.toJson();
        return {for (final k in fields) k: data[k]};
      }
      final a = group(left), b = group(right), original = group(base);
      if (_equal(a, b) || _equal(b, original)) continue;
      if (!_equal(a, original)) return null;
      result.addAll(b);
    }
    return CheckProtocol.fromJson(result);
  }

  final DriveArchiveStorage storage;
  String get _collection => _token('archive-rows-v2');
  String _rowId(String protocolId) => 'check-row-${_token(protocolId)}';
  String get _archiveFlags => _token('archive-flags-v1');
  String _flagId(String id) => 'archive-flag-${_token(id)}';
  final String ownerUserId;

  static final Map<String, Future<void>> _queues = {};
  Future<void> get _pendingSave => _queues[ownerUserId] ?? Future<void>.value();
  set _pendingSave(Future<void> value) {
    _queues[ownerUserId] = value;
    void release() {
      if (identical(_queues[ownerUserId], value)) _queues.remove(ownerUserId);
    }

    value.then<void>((_) => release(),
        onError: (Object _, StackTrace __) => release());
  }

  GoogleDriveProtocolCloudRepository({
    required this.storage,
    required this.ownerUserId,
  });

  @override
  Future<void> saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
  }) {
    final task = _pendingSave
        .catchError((Object _) {})
        .then((_) => storage.withCurrentAccount(() => _saveProtocol(
              protocol,
              previewPng: previewPng,
              referenceImage: referenceImage,
              sampleImage: sampleImage,
            )));
    _pendingSave = task;
    return task;
  }

  Future<void> _saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
  }) async {
    if (protocol.ownerUserId != ownerUserId ||
        protocol.organizationId.isNotEmpty ||
        protocol.localSummary) {
      throw StateError('Можно сохранять только собственные личные проверки.');
    }
    final history = <int, CheckProtocol>{};
    final previous = await _findRecord(protocol.id, history: history);
    final current = previous == null
        ? null
        : CheckProtocol.fromJson(
            Map<String, dynamic>.from(previous['protocol'] as Map));
    if (current != null) {
      if (protocol.revision < current.revision) {
        throw StateError('В облаке уже есть более свежая версия проверки.');
      }
      if (protocol.revision == current.revision && _payload(protocol) != _payload(current)) {
        final base = history[protocol.revision - 1] ??
            await _legacyBase(protocol.id, protocol.revision - 1);
        final merged = _mergeMetadata(base, current, protocol);
        if (merged == null) throw StateError('Конфликт данных проверки ${protocol.id}, ревизия ${protocol.revision}.');
        protocol = merged;
      }
    }
    final digest =
        previewPng == null ? null : sha256.convert(previewPng).toString();
    if (digest != null &&
        protocol.differenceMapDigest != null &&
        protocol.differenceMapDigest != digest) {
      throw StateError(
          'Карта отличий не соответствует ревизии ${protocol.revision}.');
    }
    final referenceDigest = referenceImage == null
        ? null
        : sha256.convert(referenceImage).toString();
    final sampleDigest =
        sampleImage == null ? null : sha256.convert(sampleImage).toString();
    for (final entry in {
      'referenceDigest': referenceDigest,
      'sampleDigest': sampleDigest
    }.entries) {
      if (entry.value != null &&
          previous?[entry.key] != null &&
          entry.value != previous![entry.key]) {
        throw StateError(
            'Исходник этой попытки уже сохранён. Для нового изображения выполните повторную проверку.');
      }
    }
    if (previous != null &&
        previous['protocol']['revision'] == protocol.revision) {
      // An acknowledged first publication may be retried after a network error,
      // including a row written with the older asset naming convention.
      for (final (bytes, field) in [
        (referenceImage, 'referenceAssetId'),
        (sampleImage, 'sampleAssetId'),
        (previewPng, 'previewAssetId'),
      ]) {
        if (bytes == null) continue;
        final asset = previous[field] as String?;
        if (asset == null ||
            sha256.convert(await storage.download(asset)) !=
                sha256.convert(bytes)) {
          throw StateError(
              'Конфликт данных проверки ${protocol.id}, ревизия ${protocol.revision}.');
        }
      }
      if (_payload(current!) == _payload(protocol)) return;
    }
    protocol = CheckProtocol.fromJson({
      ...protocol.toJson(),
      'archived':
          (previous?['protocol'] as Map?)?['archived'] ?? protocol.archived
    });
    final referenceKey = referenceImage == null
        ? ((previous?['referenceFolderKey'] as String?) ?? protocol.referenceId)
        : '${protocol.referenceId}-$referenceDigest';
    final referenceFolders = [
      const CloudAssetFolder('references-v1', 'Эталоны'),
      CloudAssetFolder(_token('reference/$referenceKey'),
          '${protocol.referenceLabel} · ${referenceKey.isEmpty ? protocol.id : referenceKey.substring(0, referenceKey.length > 12 ? 12 : referenceKey.length)}'),
    ];
    final sampleKey = protocol.sampleKey.isEmpty
        ? '${protocol.jobId}/${protocol.sampleNo}'
        : protocol.sampleKey;
    final folders = [
      ...referenceFolders,
      CloudAssetFolder(_token('reference/$referenceKey/sample/$sampleKey'),
          'Образец №${protocol.sampleNo}'),
      CloudAssetFolder(_token('check/${protocol.id}'),
          'Проверка №${protocol.attemptNumber} · ${protocol.createdAt.toLocal().toIso8601String()}'),
    ];
    final previousMap = previous?['previewAssetId'] as String?;
    String? previewAssetId;
    if (current != null && protocol.canInheritDifferenceMap(current)) {
      previewAssetId = previousMap;
    }
    if (previewPng != null) {
      previewAssetId = _previewId(protocol.id, digest!);
      await storage.upload(
        CloudAssetUpload(
          id: previewAssetId,
          name: '${protocol.sampleLabel} — карта отличий.png',
          mimeType: 'image/png',
          bytes: previewPng,
          folders: folders,
        ),
      );
    }

    final referenceAssetId = await _uploadImage(
      protocol: protocol,
      kind: 'reference',
      label: protocol.referenceLabel,
      bytes: referenceImage,
      folders: referenceFolders,
      assetId: _assetId('reference/${_token(referenceKey)}/source'),
    );
    final sampleAssetId = await _uploadImage(
      protocol: protocol,
      kind: 'sample',
      assetId: sampleImage == null
          ? null
          : 'source-${_token('${protocol.id}/$sampleDigest')}-sample.${detectImageAssetFormat(sampleImage).extension}',
      label: protocol.sampleLabel,
      bytes: sampleImage,
      folders: folders,
    );

    final row = {
      'protocol': protocol.toJson(),
      'ownerUserId': ownerUserId,
      'referenceFolderKey': referenceKey,
      'referenceDigest': referenceDigest ?? previous?['referenceDigest'],
      'sampleDigest': sampleDigest ?? previous?['sampleDigest'],
      'previewAssetId': previewAssetId,
      'referenceAssetId': referenceAssetId ?? previous?['referenceAssetId'],
      'sampleAssetId': sampleAssetId ?? previous?['sampleAssetId'],
    };
    for (final entry in {
      'protocol.json':
          const JsonEncoder.withIndent('  ').convert(protocol.toJson()),
      'Протокол.txt': ProtocolBundle.report(protocol),
    }.entries) {
      // Drive appProperties count UTF-8 bytes, including the property key.
      final internalName = entry.key == 'Протокол.txt' ? 'report.txt' : entry.key;
      await storage.upload(CloudAssetUpload(
          id: _assetId('protocol-${protocol.id}-$internalName'),
          name: entry.key,
          mimeType:
              entry.key.endsWith('.json') ? 'application/json' : 'text/plain',
          bytes: Uint8List.fromList(utf8.encode(entry.value)),
          folders: folders));
    }
    await storage.upload(
      CloudAssetUpload(
        id: 'check-variant-${_token(jsonEncode(_ordered(row)))}',
        archiveRecordId: _rowId(protocol.id),
        name: 'Запись индекса.json',
        archiveCollection: _collection,
        folders: folders,
        mimeType: 'application/json',
        bytes: Uint8List.fromList(utf8.encode(jsonEncode(
            {...row, 'savedAt': DateTime.now().toUtc().toIso8601String()}))),
      ),
    );
    // Observe conflicting variants published after the initial read as well.
    await _currentRows(id: protocol.id);
  }

  @override
  Future<List<CloudProtocolRecord>> listAccessibleProtocols({
    int limit = 30,
  }) async {
    if (limit <= 0) return [];
    final conflicts = <String, int>{};
    final rows = await _currentRows(conflicts: conflicts);
    if (rows.length < limit) {
      for (final legacy in await _loadLegacyIndex()) {
        rows.putIfAbsent(
            (legacy['protocol'] as Map)['id'] as String, () => legacy);
      }
    }
    final visibleIds = rows.keys.take(limit).toSet();
    final flags = <String, bool>{};
    if (visibleIds.isNotEmpty) {
      await for (final bytes in storage.archiveRows(_archiveFlags)) {
        final (id, archived) = _decodeFlag(bytes);
        if (visibleIds.contains(id)) flags.putIfAbsent(id, () => archived);
        if (flags.length == visibleIds.length) break;
      }
    }
    return rows.values.take(limit).map((record) {
      final protocol = CheckProtocol.fromJson(
        {
          ...Map<String, dynamic>.from(record['protocol'] as Map),
          if (flags.containsKey(record['protocol']['id']))
            'archived': flags[record['protocol']['id']]
        },
      );
      final conflictRevision = conflicts[protocol.id];
      if (conflictRevision != null) {
        return CloudProtocolRecord(
            protocol: protocol,
            ownerUserId: ownerUserId,
            conflictRevision: conflictRevision);
      }
      return CloudProtocolRecord(
        protocol: protocol,
        ownerUserId: record['ownerUserId'] as String? ?? ownerUserId,
        previewAssetId: record['previewAssetId'] as String?,
        previewObjectPath: record['previewAssetId'] as String?,
        referenceAssetId: record['referenceAssetId'] as String?,
        referenceObjectPath: record['referenceAssetId'] as String?,
        sampleAssetId: record['sampleAssetId'] as String?,
        sampleObjectPath: record['sampleAssetId'] as String?,
      );
    }).toList();
  }

  @override
  Future<Uint8List?> loadPreview(CloudProtocolRecord record) async {
    final id = record.previewAssetId;
    if (id == null || id.isEmpty || record.ownerUserId != ownerUserId) {
      return null;
    }
    return storage.download(id);
  }

  Future<String?> _uploadImage({
    required CheckProtocol protocol,
    required String kind,
    required String label,
    required Uint8List? bytes,
    required List<CloudAssetFolder> folders,
    String? assetId,
  }) async {
    if (bytes == null) return null;
    final format = detectImageAssetFormat(bytes);
    final id = assetId ??
        _assetId('protocol-${protocol.id}-$kind.${format.extension}');
    await storage.upload(
      CloudAssetUpload(
        id: id,
        name: '$label.${format.extension}',
        mimeType: format.mimeType,
        bytes: bytes,
        folders: folders,
      ),
    );
    return id;
  }

  Map<String, dynamic> _decodeRow(Uint8List bytes) {
    final row = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (row['ownerUserId'] != ownerUserId ||
        row['protocol']['ownerUserId'] != ownerUserId) {
      throw StateError('Нет доступа к этой записи индекса.');
    }
    return row;
  }

  // Drive does not enforce uniqueness of appProperties. Resolve physical files
  // by protocol and revision before applying a limit or reading bundle assets.
  Future<Map<String, Map<String, dynamic>>> _currentRows(
      {String? id, Map<String, int>? conflicts, Map<int, CheckProtocol>? history}) async {
    final groups = <String, Map<int, List<Map<String, dynamic>>>>{};
    final latest = <String, Map<String, dynamic>>{};
    await for (final bytes in storage.archiveRows(_collection,
        recordId: id == null ? null : _rowId(id))) {
      final row = _decodeRow(bytes);
      final protocol = row['protocol'] as Map;
      final key = protocol['id'] as String;
      if (id != null && id != key) throw const FormatException('Invalid protocol ID');
      final revision = protocol['revision'] as int? ?? 1;
      (groups.putIfAbsent(key, () => {}).putIfAbsent(revision, () => [])).add(row);
    }
    for (final entry in groups.entries) {
      final revisions = entry.value.keys.toList()..sort();
      CheckProtocol? previous;
      for (final revision in revisions) {
        final copies = entry.value[revision]!;
        var row = copies.first;
        var protocol = CheckProtocol.fromJson(row['protocol']);
        for (final other in copies.skip(1)) {
          final a = Map.of(row)..remove('savedAt')..remove('protocol');
          final b = Map.of(other)..remove('savedAt')..remove('protocol');
          if (_equal(a, b)) {
            if (_equal(row['protocol'], other['protocol'])) continue;
            final base = previous?.revision == revision - 1 ? previous :
                await _legacyBase(entry.key, revision - 1);
            final merged = _mergeMetadata(base, protocol, CheckProtocol.fromJson(other['protocol']));
            if (merged != null) {
              protocol = merged;
              row = {...row, 'protocol': merged.toJson()};
              continue;
            }
          }
          if (conflicts == null) throw StateError('Конфликт данных проверки ${entry.key}, ревизия $revision.');
          conflicts[entry.key] = revision;
        }
        previous = protocol;
        history?[revision] = protocol;
        latest[entry.key] = row;
      }
    }
    return latest;
  }

  Future<CheckProtocol?> _legacyBase(String id, int revision) async {
    if (revision < 1) return null;
    for (final row in await _loadLegacyIndex()) {
      if (row['protocol']['id'] == id && (row['protocol']['revision'] ?? 1) == revision) {
        return CheckProtocol.fromJson(row['protocol']);
      }
    }
    return null;
  }

  Future<Map<String, dynamic>?> _findRecord(String id, {Map<int, CheckProtocol>? history}) async {
    final current = (await _currentRows(id: id, history: history))[id];
    if (current != null) return current;
    return (await _loadLegacyIndex())
        .where((r) => (r['protocol'] as Map?)?['id'] == id)
        .firstOrNull;
  }

  Future<Map<String, dynamic>> _recordFor(CheckProtocol protocol) async {
    if (protocol.ownerUserId != ownerUserId ||
        protocol.organizationId.isNotEmpty) {
      throw StateError('Нет доступа к этой проверке.');
    }
    final record = await _findRecord(protocol.id);
    if (record == null) {
      throw StateError('Проверка отсутствует в облачном архиве.');
    }
    return record;
  }

  @override
  Future<Uint8List?> loadReference(CheckProtocol protocol) async {
    final record = await _recordFor(protocol);
    final id = record['referenceAssetId'] as String?;
    return id == null ? null : storage.download(id);
  }

  (String, bool) _decodeFlag(Uint8List bytes) {
    final flag = jsonDecode(utf8.decode(bytes)) as Map;
    if (flag['ownerUserId'] != ownerUserId) {
      throw StateError('Нет доступа к состоянию архива.');
    }
    return (flag['protocolId'] as String, flag['archived'] as bool);
  }

  Future<bool?> _archiveFlag(String id) async {
    try {
      final (storedId, archived) =
          _decodeFlag(await storage.download(_flagId(id)));
      if (storedId != id) throw const FormatException('Invalid archive flag');
      return archived;
    } on StateError catch (error) {
      if (!error.toString().toLowerCase().contains('not found')) rethrow;
      return null;
    }
  }

  @override
  Future<void> setArchived(CheckProtocol protocol, bool archived) {
    final task = _pendingSave
        .catchError((Object _) {})
        .then((_) => storage.withCurrentAccount(() async {
              final record = await _recordFor(protocol);
              final currentDecision =
                  (record['protocol'] as Map)['inspectionDecision'];
              if (archived &&
                  currentDecision != 'approved' &&
                  currentDecision != 'blocked') {
                throw StateError('Сначала назначьте решение по проверке.');
              }
              await storage.upload(CloudAssetUpload(
                id: _flagId(protocol.id),
                archiveCollection: _archiveFlags,
                folders: const [
                  CloudAssetFolder('archive-flags-v1', 'Состояние архива')
                ],
                name: '${protocol.id}.json',
                mimeType: 'application/json',
                bytes: Uint8List.fromList(utf8.encode(jsonEncode({
                  'ownerUserId': ownerUserId,
                  'protocolId': protocol.id,
                  'archived': archived,
                }))),
              ));
            }));
    _pendingSave = task;
    return task;
  }

  @override
  Future<Uint8List> downloadBundle(CheckProtocol protocol) async {
    final record = await _recordFor(protocol);
    final archived = await _archiveFlag(protocol.id);
    final current = CheckProtocol.fromJson({
      ...Map<String, dynamic>.from(record['protocol'] as Map),
      if (archived != null) 'archived': archived,
    });
    final files = <String, Uint8List>{
      'protocol.json': Uint8List.fromList(utf8.encode(
          const JsonEncoder.withIndent('  ').convert(current.toJson()))),
      'Протокол.txt':
          Uint8List.fromList(utf8.encode(ProtocolBundle.report(current))),
    };
    for (final entry in {
      'referenceAssetId': 'Эталон',
      'sampleAssetId': 'Образец',
      'previewAssetId': 'Карта отличий'
    }.entries) {
      final id = record[entry.key] as String?;
      if (id == null) {
        throw StateError(
            'Неполная старая проверка: отсутствует ${entry.value}. Полный комплект скачать невозможно.');
      }
      final bytes = await storage.download(id);
      final sourceDigest = switch (entry.key) {
        'referenceAssetId' => record['referenceDigest'],
        'sampleAssetId' => record['sampleDigest'],
        _ => null,
      };
      if (sourceDigest != null &&
          sha256.convert(bytes).toString() != sourceDigest) {
        throw StateError(
            'Файл «${entry.value}» не соответствует ревизии ${current.revision}. ZIP не создан.');
      }
      if (entry.key == 'previewAssetId') {
        final digest = sha256.convert(bytes).toString();
        final expected = current.differenceMapDigest;
        final matches = expected == null
            ? id == _previewId(current.id, digest)
            : expected == digest;
        if (!matches) {
          throw StateError(
              'Не удалось подтвердить карту отличий для ревизии ${current.revision}. ZIP не создан.');
        }
      }
      files['${entry.value}.${detectImageAssetFormat(bytes).extension}'] =
          bytes;
    }
    return ProtocolBundle.encode(files);
  }

  Future<List<Map<String, dynamic>>> _readIndex(String id) async {
    final bytes = await storage.download(id);
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! List) {
      throw const FormatException('Invalid protocol archive');
    }
    return decoded
        .whereType<Map>()
        .map((v) => Map<String, dynamic>.from(v))
        .where((record) => record['ownerUserId'] == ownerUserId)
        .toList();
  }

  Future<List<Map<String, dynamic>>> _loadLegacyIndex() async {
    try {
      return await _readIndex(_indexAssetId);
    } on StateError catch (error) {
      if (!error.toString().toLowerCase().contains('not found')) rethrow;
    }
    // Import only this author's legacy rows; never overwrite a shared old index.
    try {
      return await _readIndex(_legacyIndexAssetId);
    } on StateError catch (error) {
      if (!error.toString().toLowerCase().contains('not found')) rethrow;
      return [];
    }
  }
}
