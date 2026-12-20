import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'reference_preferences_native.dart'
    if (dart.library.js_interop) 'reference_preferences_web.dart'
    as persistence;

import '../domain/layout_profile.dart';
import '../domain/saved_reference.dart';

class ReferenceStorage {
  static const _profilesKey = 'reference_profiles_v2';
  static const _activeIdKey = 'reference_profiles_active_id_v2';
  static const _jobBindingsKey = 'reference_profiles_job_bindings_v1';

  static final ValueNotifier<List<SavedReferenceProfile>> profiles =
      ValueNotifier<List<SavedReferenceProfile>>(const []);

  static Future<List<SavedReferenceProfile>> loadProfiles() async {
    final raw = await persistence.readReferenceValue(_profilesKey);
    if (raw == null || raw.isEmpty) {
      profiles.value = const [];
      return const [];
    }
    try {
      final list = (jsonDecode(raw) as List)
          .map((e) => SavedReferenceProfile.fromJson(
                Map<String, dynamic>.from(e as Map),
              ))
          .toList()
        ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
      profiles.value = list;
      return list;
    } catch (_) {
      profiles.value = const [];
      return const [];
    }
  }

  static Future<void> save(
    Uint8List bytes, {
    String? label,
    LayoutProfile? layoutProfile,
  }) async {
    await saveProfile(
      bytes: bytes,
      label: label ?? layoutProfile?.name ?? 'Эталон',
      layoutProfile: layoutProfile,
    );
  }

  static Future<SavedReferenceProfile> saveProfile({
    required Uint8List bytes,
    required String label,
    LayoutProfile? layoutProfile,
    String? id,
  }) async {
    final all = await loadProfiles();
    final resolvedId = id ??
        layoutProfile?.id ??
        DateTime.now().millisecondsSinceEpoch.toString();
    final item = SavedReferenceProfile(
      id: resolvedId,
      label: label.trim().isEmpty ? 'Эталон' : label.trim(),
      bytes: bytes,
      layoutProfile: layoutProfile,
      createdAt: DateTime.now(),
    );
    final next = [item, ...all.where((p) => p.id != resolvedId)];
    await persistence.writeReferenceValues({
      _profilesKey: jsonEncode(next.map((p) => p.toJson()).toList()),
      _activeIdKey: item.id,
    });
    profiles.value = next;
    return item;
  }

  static Future<void> setActive(String id) async {
    await persistence.writeReferenceValues({_activeIdKey: id});
  }

  static Future<SavedReferenceProfile?> loadActiveProfile() async {
    final all = await loadProfiles();
    if (all.isEmpty) return null;
    final id = await persistence.readReferenceValue(_activeIdKey);
    return all.firstWhere(
      (p) => p.id == id,
      orElse: () => all.first,
    );
  }

  static Future<SavedReferenceProfile?> loadForJob(String jobId) async {
    final cleanJobId = jobId.trim();
    if (cleanJobId.isEmpty) return null;
    final bindings = _decodeJobBindings(
        await persistence.readReferenceValue(_jobBindingsKey));
    final referenceId = bindings[cleanJobId];
    if (referenceId == null || referenceId.isEmpty) return null;
    final all = await loadProfiles();
    for (final item in all) {
      if (item.id == referenceId) return item;
    }
    return null;
  }

  static Future<void> bindToJob({
    required String jobId,
    required String referenceId,
  }) async {
    final cleanJobId = jobId.trim();
    final cleanReferenceId = referenceId.trim();
    if (cleanJobId.isEmpty || cleanReferenceId.isEmpty) return;
    final bindings = _decodeJobBindings(
        await persistence.readReferenceValue(_jobBindingsKey));
    bindings[cleanJobId] = cleanReferenceId;
    await persistence
        .writeReferenceValues({_jobBindingsKey: jsonEncode(bindings)});
  }

  static Future<Uint8List?> load() async => (await loadActiveProfile())?.bytes;

  static Future<String?> loadLabel() async =>
      (await loadActiveProfile())?.label;

  static Future<LayoutProfile?> loadLayoutProfile() async =>
      (await loadActiveProfile())?.layoutProfile;

  static Future<void> delete(String id) async {
    final next = (await loadProfiles()).where((p) => p.id != id).toList();
    final activeId = await persistence.readReferenceValue(_activeIdKey);
    final bindings = _decodeJobBindings(
        await persistence.readReferenceValue(_jobBindingsKey));
    bindings.removeWhere((_, referenceId) => referenceId == id);
    await persistence.writeReferenceValues({
      _profilesKey: jsonEncode(next.map((p) => p.toJson()).toList()),
      if (activeId == id) _activeIdKey: next.isEmpty ? null : next.first.id,
      _jobBindingsKey: jsonEncode(bindings),
    });
    profiles.value = next;
  }

  static Future<void> clear() async {
    await persistence.writeReferenceValues(
        {_profilesKey: null, _activeIdKey: null, _jobBindingsKey: null});
    profiles.value = const [];
  }

  static Future<void> releaseUnboundCopy(String id) async {
    final bindings = _decodeJobBindings(
        await persistence.readReferenceValue(_jobBindingsKey));
    if (bindings.containsValue(id)) return;
    await delete(id);
  }

  static Future<bool> exists() async => (await loadProfiles()).isNotEmpty;

  static Map<String, String> _decodeJobBindings(String? raw) {
    if (raw == null || raw.isEmpty) return <String, String>{};
    try {
      final decoded = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      return decoded.map(
        (jobId, referenceId) => MapEntry(jobId, referenceId.toString()),
      );
    } catch (_) {
      return <String, String>{};
    }
  }
}
