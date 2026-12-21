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

  final CloudStorage storage;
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
    final task =
        _pendingSave.catchError((Object _) {}).then((_) => _saveProtocol(
              protocol,
              previewPng: previewPng,
              referenceImage: referenceImage,
              sampleImage: sampleImage,
            ));
    _pendingSave = task;
    return task;
  }

  Future<void> _saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
    bool? archivedOverride,
  }) async {
    if (protocol.ownerUserId != ownerUserId ||
        protocol.organizationId.isNotEmpty ||
        protocol.localSummary) {
      throw StateError('Можно сохранять только собственные личные проверки.');
    }
    final records = await _loadIndex();
    final previous = records
        .where((record) => (record['protocol'] as Map?)?['id'] == protocol.id)
        .firstOrNull;
    if (previous != null) {
      final current = CheckProtocol.fromJson(
          Map<String, dynamic>.from(previous['protocol'] as Map));
      if (protocol.revision < current.revision ||
          (protocol.revision == current.revision &&
              _payload(protocol) != _payload(current))) {
        throw StateError(
            'В облаке уже есть другая версия проверки. Обновите список перед изменением; локальная копия сохранена.');
      }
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
    protocol = CheckProtocol.fromJson({
      ...protocol.toJson(),
      'archived': archivedOverride ??
          (previous?['protocol'] as Map?)?['archived'] ??
          protocol.archived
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
    String? previewAssetId;
    if (previewPng != null) {
      previewAssetId = _assetId('protocol-${protocol.id}-preview.png');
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
      label: protocol.sampleLabel,
      bytes: sampleImage,
      folders: folders,
    );

    for (final entry in {
      'protocol.json':
          const JsonEncoder.withIndent('  ').convert(protocol.toJson()),
      'Протокол.txt': ProtocolBundle.report(protocol),
    }.entries) {
      await storage.upload(CloudAssetUpload(
          id: _assetId('protocol-${protocol.id}-${entry.key}'),
          name: entry.key,
          mimeType:
              entry.key.endsWith('.json') ? 'application/json' : 'text/plain',
          bytes: Uint8List.fromList(utf8.encode(entry.value)),
          folders: folders));
    }
    records.removeWhere(
      (record) =>
          (record['protocol'] as Map?)?['id']?.toString() == protocol.id,
    );
    records.insert(0, {
      'protocol': protocol.toJson(),
      'ownerUserId': ownerUserId,
      'referenceFolderKey': referenceKey,
      'savedAt': DateTime.now().toUtc().toIso8601String(),
      'referenceDigest': referenceDigest ?? previous?['referenceDigest'],
      'sampleDigest': sampleDigest ?? previous?['sampleDigest'],
      'previewAssetId': previewAssetId ?? previous?['previewAssetId'],
      'referenceAssetId': referenceAssetId ?? previous?['referenceAssetId'],
      'sampleAssetId': sampleAssetId ?? previous?['sampleAssetId'],
    });
    await _writeIndex(records);
  }

  Future<void> _writeIndex(List<Map<String, dynamic>> records) async {
    await storage.upload(
      CloudAssetUpload(
        id: _indexAssetId,
        name: 'Trimatrix — индекс протоколов.json',
        mimeType: 'application/json',
        bytes: Uint8List.fromList(utf8.encode(jsonEncode(records))),
      ),
    );
  }

  @override
  Future<List<CloudProtocolRecord>> listAccessibleProtocols({
    int limit = 30,
  }) async {
    final records = await _loadIndex();
    return records.take(limit).map((record) {
      final protocol = CheckProtocol.fromJson(
        Map<String, dynamic>.from(record['protocol'] as Map),
      );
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

  Future<Map<String, dynamic>> _recordFor(CheckProtocol protocol) async {
    if (protocol.ownerUserId != ownerUserId ||
        protocol.organizationId.isNotEmpty) {
      throw StateError('Нет доступа к этой проверке.');
    }
    final records = await _loadIndex();
    final record = records
        .where((r) => (r['protocol'] as Map?)?['id'] == protocol.id)
        .firstOrNull;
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

  @override
  Future<void> setArchived(CheckProtocol protocol, bool archived) {
    final task = _pendingSave.catchError((Object _) {}).then((_) async {
      final record = await _recordFor(protocol);
      final currentDecision = (record['protocol'] as Map)['inspectionDecision'];
      if (archived &&
          currentDecision != 'approved' &&
          currentDecision != 'blocked') {
        throw StateError('Сначала назначьте решение по проверке.');
      }
      final updated = CheckProtocol.fromJson({
        ...Map<String, dynamic>.from(record['protocol'] as Map),
        'archived': archived,
      });
      await _saveProtocol(updated, archivedOverride: archived);
    });
    _pendingSave = task;
    return task;
  }

  @override
  Future<Uint8List> downloadBundle(CheckProtocol protocol) async {
    final record = await _recordFor(protocol);
    final current = CheckProtocol.fromJson(
        Map<String, dynamic>.from(record['protocol'] as Map));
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

  Future<List<Map<String, dynamic>>> _loadIndex() async {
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
