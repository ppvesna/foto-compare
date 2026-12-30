import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../capabilities/storage/storage.dart';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';

class SupabaseProtocolCloudRepository
    implements
        ProtocolCloudRepository,
        OrganizationProtocolLookup,
        OrganizationProtocolUpload,
        OrganizationProtocolReference {
  final SupabaseClient client;
  final CloudStorage storage;
  final String ownerUserId;
  final String? organizationId;

  const SupabaseProtocolCloudRepository(
    this.client, {
    required this.storage,
    required this.ownerUserId,
    this.organizationId,
  });

  @override
  Future<bool> canUploadOrganizationProtocol() async =>
      organizationId != null &&
      (await storage.connection()).state == CloudConnectionState.connected &&
      storage.location == AssetStorageLocation.organizationDrive;

  @override
  Future<void> saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
  }) async {
    if (organizationId != null &&
        (protocol.organizationId != organizationId ||
            !await canUploadOrganizationProtocol())) {
      throw StateError('Сервер организации не подключён.');
    }
    String? previewAssetId;
    String? previewObjectPath;
    final assetScope = _scopeFor(protocol);
    if (previewPng != null) {
      previewAssetId = 'protocol-${protocol.id}-preview.png';
      final asset = await storage.upload(
        CloudAssetUpload(
          id: previewAssetId,
          name: '${protocol.sampleLabel} — карта отличий.png',
          mimeType: 'image/png',
          bytes: previewPng,
          scope: assetScope,
        ),
      );
      previewObjectPath = asset.storageKey;
      previewAssetId = asset.id;
    }

    String? referenceAssetId;
    String? referenceObjectPath;
    if (referenceImage != null) {
      final format = detectImageAssetFormat(referenceImage);
      referenceAssetId =
          'protocol-${protocol.id}-reference.${format.extension}';
      final asset = await storage.upload(
        CloudAssetUpload(
          id: referenceAssetId,
          name: '${protocol.referenceLabel}.${format.extension}',
          mimeType: format.mimeType,
          bytes: referenceImage,
          scope: assetScope,
        ),
      );
      referenceObjectPath = asset.storageKey;
      referenceAssetId = asset.id;
    }

    String? sampleAssetId;
    String? sampleObjectPath;
    if (sampleImage != null) {
      final format = detectImageAssetFormat(sampleImage);
      sampleAssetId = 'protocol-${protocol.id}-sample.${format.extension}';
      final asset = await storage.upload(
        CloudAssetUpload(
          id: sampleAssetId,
          name: '${protocol.sampleLabel}.${format.extension}',
          mimeType: format.mimeType,
          bytes: sampleImage,
          scope: assetScope,
        ),
      );
      sampleObjectPath = asset.storageKey;
      sampleAssetId = asset.id;
    }

    await client.from('cloud_check_protocols').upsert(
      {
        'owner_user_id': ownerUserId,
        'protocol_id': protocol.id,
        'organization_id': organizationId,
        'job_id': protocol.jobId,
        'job_number': protocol.jobNumber,
        'protocol_data': protocol.toJson(),
        'preview_asset_id': previewAssetId,
        'preview_object_path': previewObjectPath,
        'reference_asset_id': referenceAssetId,
        'reference_object_path': referenceObjectPath,
        'sample_asset_id': sampleAssetId,
        'sample_object_path': sampleObjectPath,
        'protocol_created_at': protocol.createdAt.toUtc().toIso8601String(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      },
      onConflict: 'owner_user_id,protocol_id',
    );
  }

  @override
  Future<List<CloudProtocolRecord>> listAccessibleProtocols({
    int limit = 30,
  }) async {
    final rows = await client
        .from('cloud_check_protocols')
        .select(
          'owner_user_id, organization_id, protocol_data, '
          'preview_asset_id, preview_object_path, '
          'reference_asset_id, reference_object_path, '
          'sample_asset_id, sample_object_path',
        )
        .order('protocol_created_at', ascending: false)
        .limit(limit);
    return rows.map((row) {
      final data = Map<String, dynamic>.from(row);
      return CloudProtocolRecord(
        protocol: CheckProtocol.fromJson(
          Map<String, dynamic>.from(data['protocol_data'] as Map),
        ),
        ownerUserId: data['owner_user_id'] as String,
        organizationId: data['organization_id'] as String?,
        previewAssetId: data['preview_asset_id'] as String?,
        previewObjectPath: data['preview_object_path'] as String?,
        referenceAssetId: data['reference_asset_id'] as String?,
        referenceObjectPath: data['reference_object_path'] as String?,
        sampleAssetId: data['sample_asset_id'] as String?,
        sampleObjectPath: data['sample_object_path'] as String?,
      );
    }).toList();
  }

  @override
  Future<Map<(String, String), CheckProtocol>> loadOrganizationProtocols({
    required String organizationId,
    required Set<String> protocolIds,
  }) async {
    if (protocolIds.isEmpty) return const {};
    final rows = await client
        .from('cloud_check_protocols')
        .select('owner_user_id, protocol_id, protocol_data')
        .eq('organization_id', organizationId)
        .inFilter('protocol_id', protocolIds.toList());
    return {
      for (final row in rows)
        (row['owner_user_id'] as String, row['protocol_id'] as String):
            CheckProtocol.fromJson(
          Map<String, dynamic>.from(row['protocol_data'] as Map),
        ),
    };
  }

  @override
  Future<Uint8List?> loadOrganizationReference({
    required String organizationId,
    required String jobId,
    required String ownerUserId,
    required String protocolId,
  }) async {
    final row = await client
        .from('cloud_check_protocols')
        .select('reference_asset_id')
        .eq('organization_id', organizationId)
        .eq('job_id', jobId)
        .eq('owner_user_id', ownerUserId)
        .eq('protocol_id', protocolId)
        .maybeSingle();
    final reference = row?['reference_asset_id'] as String?;
    if (reference == null) return null;
    final scope = CloudAssetScope.organizationJob(
      organizationId: organizationId,
      jobId: jobId,
    );
    return storage.download(reference, scope: scope);
  }

  @override
  Future<Uint8List?> loadPreview(CloudProtocolRecord record) async {
    final assetId = record.previewAssetId;
    if (assetId == null || assetId.isEmpty) return null;
    final personalObject =
        record.previewObjectPath?.startsWith('users/') ?? false;
    final scope = personalObject
        ? const CloudAssetScope.personal()
        : _scopeFor(
            record.protocol,
            targetOrganizationId: record.organizationId,
          );
    if (scope.type == CloudAssetScopeType.personal &&
        record.ownerUserId != ownerUserId) {
      return null;
    }
    return storage.download(assetId, scope: scope);
  }

  CloudAssetScope _scopeFor(
    CheckProtocol protocol, {
    String? targetOrganizationId,
  }) {
    final targetOrganization = targetOrganizationId ?? organizationId;
    if (targetOrganization != null && _uuid.hasMatch(protocol.jobId)) {
      return CloudAssetScope.organizationJob(
        organizationId: targetOrganization,
        jobId: protocol.jobId,
      );
    }
    return const CloudAssetScope.personal();
  }

  static final _uuid = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[1-5][0-9a-fA-F]{3}-'
    r'[89abAB][0-9a-fA-F]{3}-[0-9a-fA-F]{12}$',
  );
}
