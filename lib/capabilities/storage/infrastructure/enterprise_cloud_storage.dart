import 'dart:convert';
import 'dart:typed_data';
import '../../../features/organization/domain/enterprise_connection.dart';
import '../domain/cloud_storage.dart';
import '../domain/storage_settings.dart';

/// The asset ID records its provider, so existing archives remain readable.
/// A failed enterprise request never falls back to platform storage.
class EnterpriseCloudStorage implements CloudStorage {
  static const prefix = 'enterprise-v1-';
  final CloudStorage legacy;
  final EnterpriseConnectionService service;
  final String organizationId;
  bool ownStorageEnabled;
  EnterpriseCloudStorage(
      {required this.legacy,
      required this.service,
      required this.organizationId,
      required this.ownStorageEnabled});
  @override
  AssetStorageLocation get location => ownStorageEnabled
      ? AssetStorageLocation.organizationDrive
      : AssetStorageLocation.device;
  @override
  Future<CloudConnection> connection() async {
    try {
      final connections = await service.load(organizationId);
      ownStorageEnabled = connections
          .any((c) => c.kind == 'storage' && c.enabled && c.verified);
      if (!ownStorageEnabled) {
        return CloudConnection.disconnected;
      }
      return const CloudConnection(
          state: CloudConnectionState.connected,
          accountLabel: 'Сервер предприятия');
    } catch (error) {
      ownStorageEnabled = false;
      return CloudConnection(
          state: CloudConnectionState.error, errorMessage: error.toString());
    }
  }

  @override
  Future<CloudConnection> connect() => connection();
  @override
  Future<void> disconnect() async {} // Managed centrally by the organization.
  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) async {
    if (upload.scope.organizationId != organizationId) {
      throw StateError('Неверная организация файла');
    }
    final connections = await service.load(organizationId);
    ownStorageEnabled =
        connections.any((c) => c.kind == 'storage' && c.enabled && c.verified);
    if (!ownStorageEnabled) {
      throw StateError(
          'Сервер организации не подключён. Файлы остаются на устройстве.');
    }
    final id = upload.id.startsWith(prefix) ? upload.id : '$prefix${upload.id}';
    final isArchive = id.toLowerCase().endsWith('.zip');
    final Map<String, dynamic> result;
    if (isArchive) {
      final transfer = service;
      if (transfer is! EnterpriseArchiveTransfer) {
        throw StateError('Коннектор не поддерживает бинарные архивы.');
      }
      result = await (transfer as EnterpriseArchiveTransfer)
          .uploadArchive(organizationId, id, upload.scope, upload.bytes);
    } else {
      result = await service.request(organizationId, 'storage', 'upload',
          assetId: id,
          scope: upload.scope,
          body: {
            'bytes': base64Encode(upload.bytes),
            'name': upload.name,
            'mimeType': upload.mimeType
          });
    }
    return CloudAsset(
        id: id,
        name: upload.name,
        mimeType: upload.mimeType,
        sizeBytes: upload.bytes.length,
        storageKey: result['key'] as String,
        scope: upload.scope,
        checksum: isArchive ? result['sha256'] as String : upload.checksum);
  }

  @override
  Future<Uint8List> download(String assetId,
          {CloudAssetScope scope = const CloudAssetScope.personal()}) =>
      assetId.startsWith(prefix)
          ? service.download(organizationId, assetId, scope)
          : legacy.download(assetId, scope: scope);
  @override
  Future<void> delete(String assetId,
      {CloudAssetScope scope = const CloudAssetScope.personal()}) async {
    if (!assetId.startsWith(prefix)) {
      await legacy.delete(assetId, scope: scope);
      return;
    }
    await service.request(organizationId, 'storage', 'delete',
        assetId: assetId, scope: scope);
  }
}
