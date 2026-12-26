import 'dart:typed_data';

import 'storage_settings.dart';

enum CloudConnectionState { disconnected, connected, error }

enum CloudAssetScopeType {
  personal,
  organizationJob,
  organizationJobReference,
  organizationJobChat,
  organizationJobInternalChat,
  organizationChat,
}

class CloudAssetScope {
  final CloudAssetScopeType type;
  final String? organizationId;
  final String? jobId;
  final String? threadId;

  const CloudAssetScope.personal()
      : type = CloudAssetScopeType.personal,
        organizationId = null,
        jobId = null,
        threadId = null;

  const CloudAssetScope.organizationJob({
    required this.organizationId,
    required this.jobId,
  })  : type = CloudAssetScopeType.organizationJob,
        threadId = null;

  const CloudAssetScope.organizationJobReference({
    required this.organizationId,
    required this.jobId,
  })  : type = CloudAssetScopeType.organizationJobReference,
        threadId = null;

  const CloudAssetScope.organizationJobChat({
    required this.organizationId,
    required this.jobId,
  })  : type = CloudAssetScopeType.organizationJobChat,
        threadId = null;

  const CloudAssetScope.organizationJobInternalChat({
    required this.organizationId,
    required this.jobId,
  })  : type = CloudAssetScopeType.organizationJobInternalChat,
        threadId = null;

  const CloudAssetScope.organizationChat({
    required this.organizationId,
    required this.threadId,
  })  : type = CloudAssetScopeType.organizationChat,
        jobId = null;
}

class CloudConnection {
  final CloudConnectionState state;
  final String? accountLabel;
  final String? errorMessage;

  const CloudConnection({
    required this.state,
    this.accountLabel,
    this.errorMessage,
  });

  static const disconnected = CloudConnection(
    state: CloudConnectionState.disconnected,
  );
}

class CloudAsset {
  final String id;
  final String name;
  final String mimeType;
  final int sizeBytes;
  final String? checksum;
  final String storageKey;
  final CloudAssetScope scope;

  const CloudAsset({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.sizeBytes,
    required this.storageKey,
    this.scope = const CloudAssetScope.personal(),
    this.checksum,
  });
}

class CloudAssetUpload {
  final String id;
  final String name;
  final String mimeType;
  final Uint8List bytes;
  final String? checksum;
  final CloudAssetScope scope;
  final List<CloudAssetFolder> folders;
  final String? archiveCollection;
  final String? archiveRecordId;

  const CloudAssetUpload({
    required this.id,
    required this.name,
    required this.mimeType,
    required this.bytes,
    this.scope = const CloudAssetScope.personal(),
    this.folders = const [],
    this.archiveCollection,
    this.archiveRecordId,
    this.checksum,
  });
}

class CloudAssetFolder {
  final String id;
  final String name;
  const CloudAssetFolder(this.id, this.name);
}

abstract interface class CloudStorage {
  AssetStorageLocation get location;

  Future<CloudConnection> connection();

  Future<CloudConnection> connect();

  Future<void> disconnect();

  Future<CloudAsset> upload(CloudAssetUpload upload);

  Future<Uint8List> download(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  });

  Future<void> delete(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  });
}

abstract interface class DriveArchiveStorage implements CloudStorage {
  /// Published archive rows, most recently modified first.
  Stream<Uint8List> archiveRows(String collection, {String? recordId});
  Future<T> withCurrentAccount<T>(Future<T> Function() operation);
}
