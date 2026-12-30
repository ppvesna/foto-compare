import 'dart:typed_data';

import 'check_protocol.dart';

class CloudProtocolRecord {
  final CheckProtocol protocol;
  final String ownerUserId;
  final String? organizationId;
  final int? conflictRevision;
  final String? previewAssetId;
  final String? previewObjectPath;
  final String? referenceAssetId;
  final String? referenceObjectPath;
  final String? sampleAssetId;
  final String? sampleObjectPath;

  const CloudProtocolRecord({
    required this.protocol,
    required this.ownerUserId,
    this.organizationId,
    this.conflictRevision,
    this.previewAssetId,
    this.previewObjectPath,
    this.referenceAssetId,
    this.referenceObjectPath,
    this.sampleAssetId,
    this.sampleObjectPath,
  });
}

abstract interface class ProtocolCloudRepository {
  Future<void> saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
  });

  Future<List<CloudProtocolRecord>> listAccessibleProtocols({int limit = 30});

  Future<Uint8List?> loadPreview(CloudProtocolRecord record);
}

abstract interface class OrganizationProtocolCard {
  Future<void> recordOrganizationCard(CheckProtocol protocol);
}

abstract interface class OrganizationProtocolUpload {
  Future<bool> canUploadOrganizationProtocol();
}

abstract interface class OrganizationProtocolLookup {
  Future<Map<(String, String), CheckProtocol>> loadOrganizationProtocols({
    required String organizationId,
    required Set<String> protocolIds,
  });
}

/// A confirmed archive is read on demand; legacy rows already contain their
/// protocol data and have no ZIP identifier.
abstract interface class OrganizationProtocolArchive {
  Future<({CheckProtocol protocol, Uint8List? zip})> openOrganizationProtocol(
      CheckProtocol card);
}

abstract interface class PersonalProtocolArchive {
  Future<Uint8List?> loadReference(CheckProtocol protocol);
  Future<void> setArchived(CheckProtocol protocol, bool archived);
  Future<Uint8List> downloadBundle(CheckProtocol protocol);
}

abstract interface class OrganizationProtocolReference {
  Future<Uint8List?> loadOrganizationReference({
    required String organizationId,
    required String jobId,
    required String ownerUserId,
    required String protocolId,
  });
}
