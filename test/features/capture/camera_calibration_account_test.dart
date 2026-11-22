import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photo_compare/features/capture/capture.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
      'account storage isolates profiles and a failed upload preserves the cache',
      () async {
    SharedPreferences.setMockInitialValues({});
    final objects = <String, String>{};
    final browserCache = <String, String>{};
    var failUpload = false;
    final client = MockClient((request) async {
      http.Response json(Object value, int status) =>
          http.Response(jsonEncode(value), status,
              headers: {'content-type': 'application/json'});
      if (request.url.path == '/auth/v1/token') {
        final account =
            (jsonDecode(request.body) as Map)['email'] == 'a@example.com'
                ? 'account-a'
                : 'account-b';
        final token =
            '${base64Url.encode(utf8.encode('{}'))}.${base64Url.encode(utf8.encode(jsonEncode({
              'sub': account,
              'exp': DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600
            })))}.test';
        return json({
          'access_token': token,
          'refresh_token': 'test-refresh',
          'token_type': 'bearer',
          'expires_in': 3600,
          'user': {
            'id': account,
            'aud': 'authenticated',
            'role': 'authenticated',
            'email': '$account@example.com',
            'created_at': '2026-11-21T00:00:00Z'
          }
        }, 200);
      }
      final path = request.url.path;
      if (path.startsWith('/storage/v1/object/')) {
        final key = path.replaceFirst('/authenticated/', '/');
        if (request.method == 'GET') {
          return objects.containsKey(key)
              ? http.Response.bytes(
                  utf8.encode(browserCache.putIfAbsent(
                      request.url.toString(), () => objects[key]!)),
                  200)
              : json({
                  'statusCode': '404',
                  'error': 'not_found',
                  'message': 'Object not found'
                }, 404);
        }
        if (request.method == 'POST') {
          if (failUpload) {
            return json({
              'statusCode': '403',
              'error': 'Unauthorized',
              'message': 'Upload denied'
            }, 403);
          }
          final body = request.body;
          final match = RegExp(r'(\{"profiles":.*\})\r\n--', dotAll: true)
              .firstMatch(body);
          objects[key] = match?.group(1) ?? body;
          return json({'Key': path}, 200);
        }
      }
      throw StateError('Unexpected request: ${request.method} $path');
    });
    await Supabase.initialize(
      url: 'https://example.supabase.co',
      anonKey: 'test-key',
      httpClient: client,
      authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          detectSessionInUri: false,
          localStorage: EmptyLocalStorage()),
    );
    addTearDown(() => Supabase.instance.dispose());
    final auth = Supabase.instance.client.auth;
    await auth.signInWithPassword(
        email: 'a@example.com', password: 'test-only');
    final now = DateTime.now();
    final profile = CameraCalibrationProfile(
      id: 'profile-a',
      name: 'Стенд А',
      camera: '',
      lens: '',
      lighting: '',
      opticalFilter: '',
      measurementCondition: CalibrationMeasurementCondition.m1,
      patches: const [],
      model: null,
      enabled: false,
      createdAt: now,
      updatedAt: now,
    );
    await CameraCalibrationProfileService.save(profile);
    expect(
        (await CameraCalibrationProfileService.loadAll(requireRemote: true))
            .single
            .name,
        'Стенд А');
    expect(objects.keys.single, contains('/users/account-a/'));
    await auth.signInWithPassword(
        email: 'b@example.com', password: 'test-only');
    expect(await CameraCalibrationProfileService.loadAll(requireRemote: true),
        isEmpty);
    await auth.signInWithPassword(
        email: 'a@example.com', password: 'test-only');
    expect(
        (await CameraCalibrationProfileService.loadAll(requireRemote: true))
            .single
            .name,
        'Стенд А');
    // Cache successful GETs by URL, as a browser can do for Storage objects.
    for (var number = 2; number <= 3; number++) {
      final additional = CameraCalibrationProfile.fromJson({
        ...profile.toJson(),
        'id': 'profile-$number',
        'name': 'Стенд $number',
      });
      await CameraCalibrationProfileService.save(additional);
    }
    final all =
        await CameraCalibrationProfileService.loadAll(requireRemote: true);
    expect(all, hasLength(3));
    expect(
        all.map((p) => p.id).toSet(), {'profile-a', 'profile-2', 'profile-3'});
    expect(
        browserCache.keys.every((url) =>
            Uri.parse(url).queryParameters['revision']?.isNotEmpty == true),
        isTrue);
    failUpload = true;
    await expectLater(
        CameraCalibrationProfileService.save(
            profile.copyWith(name: 'Не сохранено')),
        throwsA(isA<StorageException>()));
    final afterFailure = await CameraCalibrationProfileService.loadAll();
    expect(afterFailure, hasLength(3));
    expect(afterFailure.first.name, 'Стенд А');
  });
}
