import 'dart:typed_data';

import '../../../capabilities/storage/domain/cloud_storage.dart';

class EnterpriseConnection {
  final String kind;
  final String endpoint;
  final bool enabled;
  final bool verified;
  const EnterpriseConnection(
      {required this.kind,
      required this.endpoint,
      required this.enabled,
      required this.verified});
  factory EnterpriseConnection.fromJson(Map<String, dynamic> json) =>
      EnterpriseConnection(
          kind: json['kind'] as String,
          endpoint: json['endpoint'] as String,
          enabled: json['enabled'] == true,
          verified: json['verified_at'] != null);
}

abstract interface class EnterpriseConnectionService {
  Future<List<EnterpriseConnection>> load(String organizationId);
  Future<void> save(String organizationId,
      {required String kind,
      required String endpoint,
      String secret = '',
      bool enabled = false});
  Future<void> verify(String organizationId, String kind);
  Future<Map<String, dynamic>> request(
      String organizationId, String kind, String operation,
      {String? assetId,
      CloudAssetScope? scope,
      String? jobId,
      Map<String, dynamic> body = const {}});
  Future<Uint8List> download(
      String organizationId, String assetId, CloudAssetScope scope);
}

/// Optional binary transport for archives. Uses the same scoped upload ticket
/// as the legacy JSON operation; no credentials or paths originate in the UI.
abstract interface class EnterpriseArchiveTransfer {
  Future<Map<String, dynamic>> uploadArchive(String organizationId,
      String assetId, CloudAssetScope scope, Uint8List bytes);
}
