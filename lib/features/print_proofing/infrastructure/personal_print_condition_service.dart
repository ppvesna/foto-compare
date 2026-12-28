import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

import '../../../capabilities/storage/infrastructure/supabase_cloud_storage.dart';
import '../domain/icc_profile_inspector.dart';
import '../domain/print_condition.dart';
import '../domain/print_condition_service.dart';

/// Private account profiles; never stored in an organization's job registry.
/// Each draft is a separate object so creating another draft cannot overwrite it.
class PersonalPrintConditionService implements PrintConditionService {
  final SupabaseClient client;
  final String ownerUserId;

  const PersonalPrintConditionService(this.client, {required this.ownerUserId});

  String get _folder => 'users/$ownerUserId/print-profiles-v1';
  StorageFileApi get _storage =>
      client.storage.from(SupabaseCloudStorage.defaultBucket);

  bool _isOwner(String workspaceId) =>
      workspaceId == ownerUserId && client.auth.currentUser?.id == ownerUserId;

  void _requireOwner([String? workspaceId]) {
    if (!_isOwner(workspaceId ?? ownerUserId)) {
      throw StateError('Personal print profiles require the owning account');
    }
  }

  String _path(String id) {
    if (!RegExp(r'^[a-f0-9-]{36}$').hasMatch(id)) {
      throw ArgumentError.value(id, 'id', 'Invalid personal print profile ID');
    }
    return '$_folder/$id.json';
  }

  @override
  Future<bool> canManageConditions(String workspaceId) async =>
      _isOwner(workspaceId);

  @override
  Future<bool> canAdministerConditions(String workspaceId) async =>
      _isOwner(workspaceId);

  @override
  Future<List<PrintCondition>> listConditions(String workspaceId,
      {bool includeArchived = false}) async {
    _requireOwner(workspaceId);
    final profiles = <PrintCondition>[];
    const pageSize = 100;
    for (var offset = 0;; offset += pageSize) {
      _requireOwner();
      final files = await _storage.list(
        path: _folder,
        searchOptions: SearchOptions(
          limit: pageSize,
          offset: offset,
          sortBy: const SortBy(column: 'name', order: 'asc'),
        ),
      );
      for (final file in files) {
        if (!RegExp(r'^[a-f0-9-]{36}\.json$').hasMatch(file.name)) continue;
        final id = file.name.substring(0, file.name.length - 5);
        final profile = _decode(id, await _read(id));
        if (includeArchived ||
            profile.status != PrintConditionStatus.archived) {
          profiles.add(profile);
        }
      }
      if (files.length < pageSize) break;
    }
    _requireOwner();
    profiles.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return profiles;
  }

  @override
  Future<PrintCondition> createQuickDraft({
    required String workspaceId,
    required PrintConditionDraft draft,
  }) =>
      _create(workspaceId, draft, PrintConditionSource.quickCamera);

  @override
  Future<PrintCondition> createIccDraft({
    required String workspaceId,
    required PrintConditionDraft draft,
    required String fileName,
    required Uint8List bytes,
    required IccProfileInspection inspection,
  }) async {
    _requireOwner(workspaceId);
    final checked = IccProfileInspector.inspect(bytes, fileName: fileName);
    if (!inspection.accepted || !checked.accepted) {
      throw const FormatException('unsupported_print_icc');
    }
    return _create(workspaceId, draft, PrintConditionSource.iccImport,
        fileName: fileName, bytes: bytes);
  }

  Future<PrintCondition> _create(String workspaceId, PrintConditionDraft draft,
      PrintConditionSource source,
      {String? fileName, Uint8List? bytes}) async {
    _requireOwner(workspaceId);
    if (!draft.isValid) {
      throw const FormatException('Incomplete print condition');
    }
    final id = const Uuid().v4();
    final now = DateTime.now().toUtc().toIso8601String();
    final record = <String, dynamic>{
      'id': id,
      'ownerUserId': ownerUserId,
      ...draft.toJson(),
      'source': source.name,
      'status': PrintConditionStatus.draft.name,
      'createdAt': now,
      'updatedAt': now,
      // A single private record retains the ICC bytes with the metadata.
      if (bytes != null) 'iccBytes': base64Encode(bytes),
      if (fileName != null) 'iccFileName': fileName,
    };
    final profile = _decode(id, record);
    await _write(id, record, upsert: false);
    return profile;
  }

  @override
  Future<PrintCondition> updateDraft(
      {required String workspaceId,
      required String conditionId,
      required PrintConditionDraft draft}) async {
    _requireOwner(workspaceId);
    if (!draft.isValid) throw const FormatException('Invalid print condition');
    final record = await _read(conditionId);
    if (record['status'] != PrintConditionStatus.draft.name) {
      throw StateError('Only drafts can be edited');
    }
    record.addAll(draft.toJson());
    record['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    final condition = _decode(conditionId, record);
    await _write(conditionId, record, upsert: true);
    return condition;
  }

  Future<Map<String, dynamic>> _read(String id) async {
    _requireOwner();
    final bytes = await _storage.download(_path(id), queryParams: {
      'revision': const Uuid().v4(),
    });
    _requireOwner();
    final record = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    if (record['id'] != id || record['ownerUserId'] != ownerUserId) {
      throw const FormatException('Invalid personal print profile owner');
    }
    return record;
  }

  Future<void> _write(String id, Map<String, dynamic> record,
      {required bool upsert}) async {
    _requireOwner();
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(record)));
    const options =
        FileOptions(contentType: 'application/json', cacheControl: '0');
    if (upsert) {
      await _storage.updateBinary(_path(id), bytes, fileOptions: options);
    } else {
      await _storage.uploadBinary(_path(id), bytes, fileOptions: options);
    }
    _requireOwner();
  }

  PrintCondition _decode(String id, Map<String, dynamic> record) {
    final source =
        PrintConditionSource.values.byName(record['source'] as String);
    final inspection = source == PrintConditionSource.iccImport
        ? IccProfileInspector.inspect(
            base64Decode(record['iccBytes'] as String),
            fileName: record['iccFileName'] as String)
        : null;
    if (inspection != null && !inspection.accepted) {
      throw const FormatException('Invalid saved ICC profile');
    }
    return PrintCondition(
      id: id,
      organizationId: null,
      ownerUserId: ownerUserId,
      displayName: record['displayName'] as String,
      machineName: record['machineName'] as String,
      materialName: record['materialName'] as String,
      inkSet: record['inkSet'] as String,
      source: source,
      status: PrintConditionStatus.values.byName(record['status'] as String),
      measurementCondition: record['measurementCondition'] as String,
      parameters: PrintConditionParameters.fromJson(
          Map<String, dynamic>.from(record['parameters'] as Map? ?? {})),
      iccEvidence: inspection?.evidence,
      mediaWhitePoint: inspection?.mediaWhitePoint,
      customerVisible: false,
      createdAt: DateTime.parse(record['createdAt'] as String),
      updatedAt: DateTime.parse(record['updatedAt'] as String),
    );
  }

  Future<void> _setArchived(String id, bool archived) async {
    final record = await _read(id);
    final status =
        PrintConditionStatus.values.byName(record['status'] as String);
    if ((status == PrintConditionStatus.archived) == archived) return;
    // Personal profiles are drafts only until actual verification is implemented.
    record['status'] =
        (archived ? PrintConditionStatus.archived : PrintConditionStatus.draft)
            .name;
    record['updatedAt'] = DateTime.now().toUtc().toIso8601String();
    await _write(id, record, upsert: true);
  }

  @override
  Future<void> archiveCondition(String conditionId) =>
      _setArchived(conditionId, true);

  @override
  Future<void> restoreCondition(String conditionId) =>
      _setArchived(conditionId, false);

  @override
  Future<void> deleteConditionPermanently(String conditionId,
      {String? workspaceId}) async {
    _requireOwner(workspaceId);
    final record = await _read(conditionId);
    if (record['status'] != PrintConditionStatus.archived.name) {
      throw StateError('Only archived personal profiles can be deleted');
    }
    _requireOwner();
    await _storage.remove([_path(conditionId)]);
  }
}
