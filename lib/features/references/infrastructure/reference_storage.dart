import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'reference_preferences_native.dart'
    if (dart.library.js_interop) 'reference_preferences_web.dart'
    as persistence;

import '../domain/layout_profile.dart';
import '../domain/saved_reference.dart';

/// Each workspace has its own persisted list, active selection and job bindings.
/// Old unscoped records have no reliable owner and remain in their original keys.
class ReferenceStorage {
  ReferenceStorage({required String ownerUserId, String? organizationId})
      : _key =
            'references.scope.v1.${jsonEncode([ownerUserId, organizationId])}';

  final String _key;

  Future<_References> _read() async =>
      _References.decode(await persistence.readReferenceValue(_key));

  Future<void> _update(bool Function(_References) change) =>
      persistence.updateReferenceValue(_key, (raw) {
        final state = _References.decode(raw);
        return change(state) ? state.encode() : null;
      });

  Future<List<SavedReferenceProfile>> loadProfiles() async =>
      (await _read()).items;

  Future<SavedReferenceProfile> saveProfile({
    required Uint8List bytes,
    required String label,
    LayoutProfile? layoutProfile,
    String? id,
  }) async {
    final now = DateTime.now();
    final item = SavedReferenceProfile(
      id: id ?? layoutProfile?.id ?? now.microsecondsSinceEpoch.toString(),
      label: label.trim().isEmpty ? 'Эталон' : label.trim(),
      bytes: bytes,
      layoutProfile: layoutProfile,
      createdAt: now,
    );
    await _update((state) {
      state.items.removeWhere((p) => p.id == item.id);
      state.items.insert(0, item);
      state.activeId = item.id;
      return true;
    });
    return item;
  }

  Future<void> setActive(String id) => _update((state) {
        if (state.activeId == id || state.find(id) == null) return false;
        state.activeId = id;
        return true;
      });

  Future<SavedReferenceProfile?> loadActiveProfile() async {
    final state = await _read();
    return state.find(state.activeId) ?? state.items.firstOrNull;
  }

  Future<SavedReferenceProfile?> loadForJob(String jobId) async {
    final state = await _read();
    return state.find(state.bindings[jobId.trim()]);
  }

  Future<bool> isJobUploadPending(String jobId) async =>
      (await _read()).pendingJobs.contains(jobId.trim());

  Future<void> bindToJob(
          {required String jobId,
          required String referenceId,
          bool? pendingUpload}) =>
      _update((state) {
        if (jobId.trim().isEmpty || referenceId.trim().isEmpty) return false;
        final job = jobId.trim();
        final changed = state.bindings[job] != referenceId.trim();
        state.bindings[job] = referenceId.trim();
        final pendingChanged = pendingUpload == true
            ? state.pendingJobs.add(job)
            : pendingUpload == false
                ? state.pendingJobs.remove(job)
                : false;
        return changed || pendingChanged;
      });

  Future<void> delete(String id) => _update((state) {
        state.remove(id);
        return true;
      });

  Future<void> clear() => persistence.updateReferenceValue(_key, (_) => '{}');

  Future<void> releaseUnboundCopy(SavedReferenceProfile uploaded) =>
      _update((state) {
        final current = state.find(uploaded.id);
        if (current == null ||
            state.bindings.containsValue(uploaded.id) ||
            current.createdAt != uploaded.createdAt ||
            current.label != uploaded.label ||
            !listEquals(current.bytes, uploaded.bytes) ||
            jsonEncode(current.layoutProfile?.toJson()) !=
                jsonEncode(uploaded.layoutProfile?.toJson())) {
          return false;
        }
        state.remove(uploaded.id);
        return true;
      });
}

class _References {
  _References(this.items, this.activeId, this.bindings, this.pendingJobs);

  final List<SavedReferenceProfile> items;
  String? activeId;
  final Map<String, String> bindings;
  final Set<String> pendingJobs;

  factory _References.decode(String? raw) {
    final data = jsonDecode(raw ?? '{}') as Map;
    return _References(
      [
        for (final item in data['items'] as List? ?? [])
          SavedReferenceProfile.fromJson(item)
      ],
      data['activeId'] as String?,
      Map<String, String>.from(data['bindings'] ?? {}),
      Set<String>.from(data['pendingJobs'] as List? ?? []),
    );
  }

  SavedReferenceProfile? find(String? id) =>
      items.where((p) => p.id == id).firstOrNull;

  void remove(String id) {
    items.removeWhere((p) => p.id == id);
    pendingJobs.removeWhere((job) => bindings[job] == id);
    bindings.removeWhere((_, value) => value == id);
    if (activeId == id) activeId = items.firstOrNull?.id;
  }

  String encode() => jsonEncode({
        'items': items.map((item) => item.toJson()).toList(),
        'activeId': activeId,
        'bindings': bindings,
        'pendingJobs': pendingJobs.toList(),
      });
}
