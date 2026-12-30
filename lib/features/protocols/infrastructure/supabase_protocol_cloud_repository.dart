import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../capabilities/storage/storage.dart';
import '../domain/check_protocol.dart';
import '../domain/protocol_cloud_repository.dart';
import 'protocol_bundle.dart';

class SupabaseProtocolCloudRepository
    implements
        ProtocolCloudRepository,
        OrganizationProtocolLookup,
        OrganizationProtocolArchive,
        OrganizationProtocolCard,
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
    if (organizationId != null && protocol.isExplicitlySaved) {
      if (previewPng == null || referenceImage == null || sampleImage == null) {
        throw StateError('Для архива нужны оригиналы и карта отличий.');
      }
      final bytes = ProtocolBundle.full(protocol,
          reference: referenceImage, sample: sampleImage, preview: previewPng);
      final archive = await storage.upload(CloudAssetUpload(
          id: 'protocol-${protocol.id}-r${protocol.revision}.zip',
          name: 'Trimatrix-${protocol.id}.zip',
          mimeType: 'application/zip',
          bytes: bytes,
          scope: _scopeFor(protocol)));
      await _writeCard(protocol, {
        ..._compactCard(protocol),
        'archiveAssetId': archive.id,
        'archiveObjectPath': archive.storageKey,
      });
      return;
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
  Future<void> recordOrganizationCard(CheckProtocol protocol) async {
    if (organizationId == null ||
        protocol.organizationId != organizationId ||
        protocol.ownerUserId != ownerUserId) {
      throw StateError('Неверная область проверки.');
    }
    // Insert only. An earlier confirmed archive link must never be replaced
    // by a draft from another tab or an interrupted retry.
    await _writeCard(protocol, _compactCard(protocol), insertOnly: true);
  }

  Map<String, dynamic> _compactCard(CheckProtocol protocol) {
    final data = protocol.toJson();
    final card = <String, dynamic>{
      for (final key in [
        'id',
        'revision',
        'createdAt',
        'ownerUserId',
        'organizationId',
        'jobId',
        'jobNumber',
        'customerId',
        'customerName',
        'customerConfirmed',
        'score',
        'verdict',
        'refSize',
        'cmpSize',
        'labId',
        'labMatch',
        'referenceId',
        'referenceLabel',
        'sampleLabel',
        'sampleImageId',
        'sampleNo',
        'sampleKey',
        'attemptNumber',
        'executorName',
        'inspectionDecision',
        'inspectionDecisionNote',
        'inspectionDecisionAt',
        'archiveState',
        'archiveDestination',
        'cloudLocation',
        'aiAnalysisPerformed',
        'aiVerdict'
      ])
        if (data.containsKey(key)) key: data[key],
      'stages': [],
    };
    return card;
  }

  Future<void> _writeCard(CheckProtocol protocol, Map<String, dynamic> card,
      {bool insertOnly = false}) async {
    await client.from('cloud_check_protocols').upsert({
      'owner_user_id': ownerUserId,
      'protocol_id': protocol.id,
      'organization_id': organizationId,
      'job_id': protocol.jobId,
      'job_number': protocol.jobNumber,
      'protocol_data': card,
      'protocol_created_at': protocol.createdAt.toUtc().toIso8601String(),
      'updated_at': DateTime.now().toUtc().toIso8601String(),
    }, onConflict: 'owner_user_id,protocol_id', ignoreDuplicates: insertOnly);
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
        .select('owner_user_id, protocol_id, job_id, protocol_data')
        .eq('organization_id', organizationId)
        .inFilter('protocol_id', protocolIds.toList());
    return {
      for (final row in rows)
        (row['owner_user_id'] as String, row['protocol_id'] as String):
            CheckProtocol.fromJson(
          {
            ...Map<String, dynamic>.from(row['protocol_data'] as Map),
            'id': row['protocol_id'],
            'ownerUserId': row['owner_user_id'],
            'organizationId': organizationId,
            if (row['job_id'] != null) 'jobId': row['job_id'],
          },
        ),
    };
  }

  @override
  Future<({CheckProtocol protocol, Uint8List? zip})> openOrganizationProtocol(
      CheckProtocol card) async {
    if (organizationId == null || card.organizationId != organizationId) {
      throw StateError('Неверная область протокола.');
    }
    if (card.archiveAssetId.isEmpty) return (protocol: card, zip: null);
    if (!_uuid.hasMatch(card.jobId) || card.ownerUserId.isEmpty) {
      throw StateError('Неверная область архива.');
    }
    final zip = await storage.download(card.archiveAssetId,
        scope: CloudAssetScope.organizationJob(
            organizationId: organizationId, jobId: card.jobId));
    final protocol = ProtocolBundle.readProtocol(zip);
    if (protocol.id != card.id ||
        protocol.ownerUserId != card.ownerUserId ||
        protocol.organizationId != card.organizationId ||
        protocol.jobId != card.jobId ||
        protocol.revision != card.revision) {
      throw StateError('Архив не соответствует карточке проверки.');
    }
    return (protocol: protocol, zip: zip);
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
        .select('reference_asset_id, protocol_data')
        .eq('organization_id', organizationId)
        .eq('job_id', jobId)
        .eq('owner_user_id', ownerUserId)
        .eq('protocol_id', protocolId)
        .maybeSingle();
    final reference = row?['reference_asset_id'] as String?;
    final archive =
        (row?['protocol_data'] as Map?)?['archiveAssetId'] as String?;
    final scope = CloudAssetScope.organizationJob(
      organizationId: organizationId,
      jobId: jobId,
    );
    if (archive != null && archive.isNotEmpty) {
      return ProtocolBundle.extract(
          await storage.download(archive, scope: scope), 'Эталон.');
    }
    if (reference == null) return null;
    return storage.download(reference, scope: scope);
  }

  @override
  Future<Uint8List?> loadPreview(CloudProtocolRecord record) async {
    final archive = record.protocol.archiveAssetId;
    if (archive.isNotEmpty) {
      return ProtocolBundle.extract(
          await storage.download(archive,
              scope: _scopeFor(record.protocol,
                  targetOrganizationId: record.organizationId)),
          'Карта отличий.');
    }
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
