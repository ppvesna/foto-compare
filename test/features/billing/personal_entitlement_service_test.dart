import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:photo_compare/features/billing/billing.dart';

void main() {
  Future<SupabaseClient> signedIn(MockClient transport,
      {Map<String, dynamic> metadata = const {},
      Map<String, dynamic> userMetadata = const {}}) async {
    final client = SupabaseClient('https://platform.invalid', 'public-anon',
        httpClient: transport);
    addTearDown(client.dispose);
    final expiry =
        DateTime.now().add(const Duration(hours: 1)).millisecondsSinceEpoch ~/
            1000;
    String encode(Map<String, dynamic> value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final token = '${encode({'alg': 'HS256'})}.${encode({
          'sub': 'personal-user',
          'exp': expiry,
          'role': 'authenticated'
        })}.test';
    await client.auth.recoverSession(jsonEncode({
      'access_token': token,
      'refresh_token': 'test-refresh',
      'token_type': 'bearer',
      'expires_in': 3600,
      'user': {
        'id': 'personal-user',
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
        'app_metadata': metadata,
        'user_metadata': userMetadata
      }
    }));
    return client;
  }

  http.Response response(http.Request request, dynamic body,
          [int status = 200]) =>
      http.Response(jsonEncode(body), status,
          request: request, headers: {'content-type': 'application/json'});

  test(
      'personal plan comes from authenticated personal RPC, without table visibility',
      () async {
    final client = await signedIn(MockClient((request) async {
      expect(request.url.path, '/rest/v1/rpc/current_personal_entitlement_v1');
      return response(request, {
        'plan': 'pro',
        'personal_plan': 'pro',
        'entitlement_scope': 'personal',
        'organization_id': null,
        'subscription_status': 'active'
      });
    }));
    final snapshot = await SupabaseEntitlementService(client).loadPersonal();
    expect(snapshot.plan, PlanTier.pro);
    expect(snapshot.scope, EntitlementScope.personal);
    expect(snapshot.organizationId, isNull);
  });
  test(
      'RLS-empty assignments on older server do not erase protected personal Pro',
      () async {
    final client = await signedIn(MockClient((request) async {
      if (request.url.path.contains('/rpc/'))
        return response(
            request, {'code': 'PGRST202', 'message': 'Function missing'}, 404);
      expect(request.url.path, '/rest/v1/access_assignments');
      return response(request, []);
    }), metadata: {'plan': 'pro', 'subscription_status': 'active'});
    expect((await SupabaseEntitlementService(client).loadPersonal()).plan,
        PlanTier.pro);
  });
  test('expired protected personal Pro still falls back to Start', () async {
    final client = await signedIn(
        MockClient((request) async => response(
            request, [], request.url.path.contains('/rpc/') ? 404 : 200)),
        metadata: {
          'plan': 'pro',
          'subscription_status': 'active',
          'access_valid_until': '2020-01-01T00:00:00Z'
        });
    final snapshot = await SupabaseEntitlementService(client).loadPersonal();
    expect(snapshot.plan, PlanTier.free);
    expect(snapshot.configuredPlan, PlanTier.pro);
  });
  test('user-editable metadata cannot grant personal Pro', () async {
    final client = await signedIn(
        MockClient((request) async => response(
            request, [], request.url.path.contains('/rpc/') ? 404 : 200)),
        userMetadata: {'plan': 'pro', 'subscription_status': 'active'});
    expect((await SupabaseEntitlementService(client).loadPersonal()).plan,
        PlanTier.free);
  });
}
