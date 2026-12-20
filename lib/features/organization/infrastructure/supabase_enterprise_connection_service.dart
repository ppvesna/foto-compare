import 'dart:convert';
import 'dart:typed_data';
import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../capabilities/storage/domain/cloud_storage.dart';
import '../domain/enterprise_connection.dart';

class SupabaseEnterpriseConnectionService
    implements EnterpriseConnectionService {
  final SupabaseClient client;
  final http.Client transport;
  SupabaseEnterpriseConnectionService(this.client, {http.Client? transport})
      : transport = transport ?? http.Client();
  @override
  Future<List<EnterpriseConnection>> load(String organizationId) async {
    final rows = await client.rpc('enterprise_connections_v1',
        params: {'target_organization': organizationId});
    return (rows as List)
        .map((row) => EnterpriseConnection.fromJson(
            Map<String, dynamic>.from(row as Map)))
        .toList();
  }

  @override
  Future<void> save(String organizationId,
      {required String kind,
      required String endpoint,
      String secret = '',
      bool enabled = false}) async {
    final uri = Uri.tryParse(endpoint.trim());
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment) {
      throw ArgumentError('Укажите HTTPS-адрес коннектора');
    }
    await client.rpc('save_enterprise_connection_v1', params: {
      'target_organization': organizationId,
      'connection_kind': kind,
      'connection_endpoint': endpoint.trim(),
      'connection_secret': secret,
      'connection_enabled': enabled
    });
  }

  Future<Map<String, dynamic>> _ticket(
      String organizationId, String kind, String operation,
      {String? assetId, CloudAssetScope? scope, String? jobId}) async {
    final value = await client.rpc('enterprise_connection_ticket_v1', params: {
      'target_organization': organizationId,
      'connection_kind': kind,
      'operation': operation,
      'asset_id': assetId,
      'scope_type': scope?.type.name,
      'target_job': jobId ?? scope?.jobId,
      'target_thread': scope?.threadId
    });
    return Map<String, dynamic>.from(value as Map);
  }

  Future<Map<String, dynamic>> _send(Map<String, dynamic> ticket, String kind,
      String operation, Map<String, dynamic> body) async {
    final endpoint = Uri.parse(ticket['endpoint'] as String);
    if (endpoint.scheme != 'https' || endpoint.userInfo.isNotEmpty) {
      throw StateError('Некорректный адрес коннектора');
    }
    final response = await transport
        .post(Uri.parse('${ticket['endpoint']}/v1/$kind/$operation'),
            headers: {
              'Content-Type': 'application/json',
              'Authorization': 'Bearer ${ticket['ticket']}'
            },
            body: jsonEncode(
                {...body, if (ticket['key'] != null) 'key': ticket['key']}))
        .timeout(Duration(seconds: operation == 'compare' ? 120 : 30));
    if (response.statusCode != 200) {
      throw StateError('Сервер предприятия: ${response.statusCode}');
    }
    return Map<String, dynamic>.from(jsonDecode(response.body) as Map);
  }

  @override
  Future<void> verify(String organizationId, String kind) async {
    final ticket = await _ticket(organizationId, kind, 'health');
    final result = await _send(ticket, kind, 'health', {});
    if (result['protocol'] != 'trimatrix-connector-v1') {
      throw StateError('Несовместимый коннектор');
    }
    await client.rpc('verify_enterprise_connection_v1', params: {
      'target_organization': organizationId,
      'connection_kind': kind,
      'health_ticket': ticket['ticket'],
      'proof': result['proof']
    });
  }

  @override
  Future<Map<String, dynamic>> request(
      String organizationId, String kind, String operation,
      {String? assetId,
      CloudAssetScope? scope,
      String? jobId,
      Map<String, dynamic> body = const {}}) async {
    final ticket = await _ticket(organizationId, kind, operation,
        assetId: assetId, scope: scope, jobId: jobId);
    return _send(ticket, kind, operation, body);
  }

  @override
  Future<Uint8List> download(
      String organizationId, String assetId, CloudAssetScope scope) async {
    final result = await request(organizationId, 'storage', 'download',
        assetId: assetId, scope: scope);
    return base64Decode(result['bytes'] as String);
  }
}
