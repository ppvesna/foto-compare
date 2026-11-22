import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../domain/camera_calibration.dart';
import '../../../capabilities/storage/storage.dart';

class CameraCalibrationProfileService {
  const CameraCalibrationProfileService._();

  static const _profilesKey = 'camera.calibration.profiles.v1';
  static const _activeProfileKey = 'camera.calibration.activeProfile';
  static const _cloudFile = 'camera-calibration-profiles-v1.json';
  static int _manifestRead = 0;

  static SupabaseClient? get _accountClient {
    try {
      final client = Supabase.instance.client;
      return client.auth.currentUser == null ? null : client;
    } catch (_) {
      // Local guest mode and isolated unit tests do not initialize Supabase.
      return null;
    }
  }

  static String _cacheKey(String key, SupabaseClient? client) =>
      client == null ? key : '$key.${client.auth.currentUser!.id}';

  static Future<void> _store(
    SharedPreferences prefs,
    List<CameraCalibrationProfile> profiles,
    String? activeId,
  ) async {
    final client = _accountClient;
    final encoded = profiles.map((p) => p.toJson()).toList();
    if (client != null) {
      final cloud = SupabaseCloudStorage(client,
          ownerUserId: client.auth.currentUser!.id);
      // Mutable manifests must not inherit Storage's one-hour asset cache.
      await client.storage
          .from(SupabaseCloudStorage.defaultBucket)
          .uploadBinary(
            cloud.objectPath(_cloudFile),
            Uint8List.fromList(utf8.encode(
                jsonEncode({'profiles': encoded, 'activeId': activeId}))),
            fileOptions: const FileOptions(
                contentType: 'application/json',
                cacheControl: '0',
                upsert: true),
          )
          .timeout(const Duration(seconds: 20));
    }
    await prefs.setString(_cacheKey(_profilesKey, client), jsonEncode(encoded));
    final activeKey = _cacheKey(_activeProfileKey, client);
    if (activeId == null) {
      await prefs.remove(activeKey);
    } else {
      await prefs.setString(activeKey, activeId);
    }
    profilesNotifier.value = List.unmodifiable(profiles);
    activeProfileNotifier.value = _byId(profiles, activeId);
  }

  static final ValueNotifier<List<CameraCalibrationProfile>> profilesNotifier =
      ValueNotifier<List<CameraCalibrationProfile>>(const []);
  static final ValueNotifier<CameraCalibrationProfile?> activeProfileNotifier =
      ValueNotifier<CameraCalibrationProfile?>(null);

  static Future<List<CameraCalibrationProfile>> loadAll(
      {bool requireRemote = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final client = _accountClient;
    var raw = prefs.getString(_cacheKey(_profilesKey, client));
    var activeId = prefs.getString(_cacheKey(_activeProfileKey, client));
    if (client != null) {
      try {
        final cloud = SupabaseCloudStorage(client,
            ownerUserId: client.auth.currentUser!.id);
        final bytes = await client.storage
            .from(SupabaseCloudStorage.defaultBucket)
            .download(
          cloud.objectPath(_cloudFile),
          queryParams: {
            'revision':
                '${DateTime.now().microsecondsSinceEpoch}-${_manifestRead++}'
          },
        ).timeout(const Duration(seconds: 15));
        final data = jsonDecode(utf8.decode(bytes)) as Map;
        raw = jsonEncode(data['profiles'] ?? []);
        activeId = data['activeId'] as String?;
        await prefs.setString(_cacheKey(_profilesKey, client), raw);
        final activeKey = _cacheKey(_activeProfileKey, client);
        if (activeId == null) {
          await prefs.remove(activeKey);
        } else {
          await prefs.setString(activeKey, activeId);
        }
      } on StorageException catch (error) {
        if (error.statusCode == '404' ||
            error.error == 'not_found' ||
            error.message.toLowerCase().contains('object not found')) {
          raw = null;
          activeId = null;
        } else if (requireRemote) {
          rethrow;
        }
      } catch (_) {
        if (requireRemote) rethrow;
        // A previously fetched account cache remains usable offline.
      }
    }
    if (raw == null || raw.isEmpty) {
      profilesNotifier.value = const [];
      activeProfileNotifier.value = null;
      return const [];
    }
    try {
      final profiles = (jsonDecode(raw) as List)
          .map(
            (value) => CameraCalibrationProfile.fromJson(
              Map<String, dynamic>.from(value as Map),
            ),
          )
          .toList(growable: false);
      profilesNotifier.value = profiles;
      activeProfileNotifier.value = _byId(profiles, activeId);
      return profiles;
    } catch (_) {
      if (requireRemote) rethrow;
      profilesNotifier.value = const [];
      activeProfileNotifier.value = null;
      return const [];
    }
  }

  /// Legacy device profiles are only imported by an explicit user action.
  /// They must never be silently assigned to the next account on this browser.
  static Future<List<CameraCalibrationProfile>> deviceProfilesToImport() async {
    if (_accountClient == null) return const [];
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_profilesKey);
    if (raw == null) return const [];
    try {
      final existing = profilesNotifier.value.map((p) => p.id).toSet();
      return (jsonDecode(raw) as List)
          .map((p) => CameraCalibrationProfile.fromJson(
              Map<String, dynamic>.from(p as Map)))
          .where((p) => !existing.contains(p.id))
          .toList();
    } catch (_) {
      return const [];
    }
  }

  static Future<CameraCalibrationProfile?> loadActive() async {
    await loadAll();
    return activeProfileNotifier.value;
  }

  static Future<void> save(
    CameraCalibrationProfile profile, {
    bool makeActive = true,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final current = (await loadAll(requireRemote: true)).toList();
    final index = current.indexWhere((item) => item.id == profile.id);
    if (index < 0) {
      current.add(profile);
    } else {
      current[index] = profile;
    }
    await _store(prefs, current,
        makeActive ? profile.id : activeProfileNotifier.value?.id);
  }

  static Future<void> setActive(String? profileId) async {
    final prefs = await SharedPreferences.getInstance();
    final profiles = await loadAll(requireRemote: true);
    if (profileId != null && _byId(profiles, profileId)?.model == null) {
      throw const CameraCalibrationException(
          'Сначала заполните и сохраните профиль.');
    }
    await _store(
        prefs,
        profiles
            .map((p) => p.id == profileId ? p.copyWith(enabled: true) : p)
            .toList(),
        profileId);
  }

  static Future<void> delete(String profileId) async {
    final prefs = await SharedPreferences.getInstance();
    final current = (await loadAll(requireRemote: true))
        .where((p) => p.id != profileId)
        .toList();
    final activeId = activeProfileNotifier.value?.id;
    await _store(prefs, current, activeId == profileId ? null : activeId);
  }

  static CameraCalibrationProfile? _byId(
    List<CameraCalibrationProfile> profiles,
    String? id,
  ) {
    if (id == null) return null;
    for (final profile in profiles) {
      if (profile.id == id) return profile;
    }
    return null;
  }
}
