import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/cloud_storage.dart';
import '../domain/storage_settings.dart';

class SupabaseCloudStorage implements CloudStorage {
  static const defaultBucket = 'trimatrix-assets';

  final SupabaseClient client;
  final String ownerUserId;
  final String bucket;

  bool _disconnected = false;

  SupabaseCloudStorage(
    this.client, {
    required this.ownerUserId,
    this.bucket = defaultBucket,
  });

  @override
  AssetStorageLocation get location => AssetStorageLocation.supabaseStorage;

  String objectPath(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  }) {
    final cleanId = _pathSegment(assetId, 'assetId');
    switch (scope.type) {
      case CloudAssetScopeType.personal:
        return 'users/$ownerUserId/$cleanId';
      case CloudAssetScopeType.organizationJob:
        final organizationId =
            _pathSegment(scope.organizationId, 'organizationId');
        final jobId = _pathSegment(scope.jobId, 'jobId');
        return 'organizations/$organizationId/jobs/$jobId/$cleanId';
      case CloudAssetScopeType.organizationJobReference:
        final organizationId =
            _pathSegment(scope.organizationId, 'organizationId');
        final jobId = _pathSegment(scope.jobId, 'jobId');
        return 'organizations/$organizationId/jobs/$jobId/references/$cleanId';
      case CloudAssetScopeType.organizationJobChat:
        final organizationId =
            _pathSegment(scope.organizationId, 'organizationId');
        final jobId = _pathSegment(scope.jobId, 'jobId');
        return 'organizations/$organizationId/jobs/$jobId/chat/$cleanId';
      case CloudAssetScopeType.organizationJobInternalChat:
        final organizationId =
            _pathSegment(scope.organizationId, 'organizationId');
        final jobId = _pathSegment(scope.jobId, 'jobId');
        return 'organizations/$organizationId/jobs/$jobId/chat-internal/$cleanId';
      case CloudAssetScopeType.organizationChat:
        final organizationId =
            _pathSegment(scope.organizationId, 'organizationId');
        final threadId = _pathSegment(scope.threadId, 'threadId');
        return 'organizations/$organizationId/chats/$threadId/$cleanId';
    }
  }

  @override
  Future<CloudConnection> connection() => _probe();

  @override
  Future<CloudConnection> connect() async {
    _disconnected = false;
    return _probe();
  }

  @override
  Future<void> disconnect() async {
    _disconnected = true;
  }

  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) async {
    if (upload.scope.type != CloudAssetScopeType.personal) {
      throw StateError(
          'Новые файлы организации нельзя загружать в Supabase Storage.');
    }
    _requireCurrentUser();
    final storageKey = objectPath(upload.id, scope: upload.scope);
    await client.storage.from(bucket).uploadBinary(
          storageKey,
          upload.bytes,
          fileOptions: FileOptions(
            contentType: upload.mimeType,
            upsert: true,
            metadata: {
              'asset_name': upload.name,
              if (upload.checksum != null) 'checksum': upload.checksum,
            },
          ),
        );
    return CloudAsset(
      id: upload.id,
      name: upload.name,
      mimeType: upload.mimeType,
      sizeBytes: upload.bytes.length,
      storageKey: storageKey,
      scope: upload.scope,
      checksum: upload.checksum,
    );
  }

  @override
  Future<Uint8List> download(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  }) async {
    _requireCurrentUser();
    return client.storage
        .from(bucket)
        .download(objectPath(assetId, scope: scope));
  }

  @override
  Future<void> delete(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  }) async {
    _requireCurrentUser();
    await client.storage
        .from(bucket)
        .remove([objectPath(assetId, scope: scope)]);
  }

  Future<CloudConnection> _probe() async {
    if (_disconnected) return CloudConnection.disconnected;
    final user = client.auth.currentUser;
    if (user == null || user.id != ownerUserId) {
      return CloudConnection.disconnected;
    }
    try {
      await client.storage.from(bucket).list(path: 'users/$ownerUserId');
      return CloudConnection(
        state: CloudConnectionState.connected,
        accountLabel: user.email ?? ownerUserId,
      );
    } catch (error) {
      return CloudConnection(
        state: CloudConnectionState.error,
        accountLabel: user.email ?? ownerUserId,
        errorMessage: error.toString(),
      );
    }
  }

  void _requireCurrentUser() {
    if (_disconnected ||
        client.auth.currentUser == null ||
        client.auth.currentUser!.id != ownerUserId) {
      throw StateError('Supabase Storage is not connected for this user');
    }
  }

  String _pathSegment(String? value, String name) {
    final clean = value?.trim() ?? '';
    if (clean.isEmpty ||
        clean == '.' ||
        clean == '..' ||
        clean.contains('/') ||
        clean.contains(r'\')) {
      throw ArgumentError.value(value, name, 'Invalid cloud path segment');
    }
    return clean;
  }
}
