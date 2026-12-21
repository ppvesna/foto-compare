import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/check_protocol.dart';

class CheckHistoryService {
  static const _lastCheckKey = 'last_check_protocol_v1';
  static const _checksKey = 'check_protocols_v2';
  static final ValueNotifier<CheckProtocol?> lastCheck =
      ValueNotifier<CheckProtocol?>(null);
  static final ValueNotifier<List<CheckProtocol>> checks =
      ValueNotifier<List<CheckProtocol>>(const []);
  static Future<void>? _writes;
  static Future<void> _serial(Future<void> Function() action) {
    final previous = _writes;
    final task = previous == null
        ? Future<void>.sync(action)
        : previous.catchError((Object _) {}).then((_) => action());
    _writes = task;
    void release() {
      if (identical(_writes, task)) _writes = null;
    }

    task.then<void>((_) => release(),
        onError: (Object _, StackTrace __) => release());
    return task;
  }

  static Future<void> _persist(List<CheckProtocol> next) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setString(
        _checksKey, jsonEncode(next.map((p) => p.toJson()).toList()));
    if (!saved) {
      await prefs.reload();
      throw StateError('Не удалось сохранить историю на устройстве.');
    }
    // The full index is authoritative. The old last-record key is only a
    // compatibility cache; its failure must not invalidate an already committed index.
    try {
      if (next.isEmpty) {
        await prefs.remove(_lastCheckKey);
      } else {
        await prefs.setString(_lastCheckKey, jsonEncode(next.first.toJson()));
      }
    } catch (e) {
      debugPrint('Legacy history cache update failed: $e');
    }
  }

  static List<CheckProtocol> forScope({
    required String ownerUserId,
    String? organizationId,
  }) {
    final normalizedOrganizationId = organizationId?.trim() ?? '';
    return checks.value
        .where(
          (protocol) =>
              protocol.ownerUserId == ownerUserId &&
              protocol.organizationId == normalizedOrganizationId,
        )
        .toList(growable: false);
  }

  static Future<void> load() => _serial(() async {
        final prefs = await SharedPreferences.getInstance();
        final raw = prefs.getString(_lastCheckKey);
        final listRaw = prefs.getString(_checksKey);
        if (listRaw != null && listRaw.isNotEmpty) {
          try {
            final list = (jsonDecode(listRaw) as List)
                .map((e) => CheckProtocol.fromJson(
                      Map<String, dynamic>.from(e as Map),
                    ))
                .toList()
              ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
            checks.value = list;
            lastCheck.value = list.firstOrNull;
            return;
          } catch (_) {
            checks.value = const [];
          }
        }
        if (raw == null || raw.isEmpty || lastCheck.value != null) return;
        try {
          lastCheck.value = CheckProtocol.fromJson(
            Map<String, dynamic>.from(jsonDecode(raw) as Map),
          );
          checks.value = [lastCheck.value!];
        } catch (_) {
          lastCheck.value = null;
        }
      });

  static Future<void> saveLast(CheckProtocol protocol,
          {bool retainAll = false}) =>
      _serial(() async {
        bool sameScope(CheckProtocol candidate) =>
            candidate.ownerUserId == protocol.ownerUserId &&
            candidate.organizationId == protocol.organizationId;
        final candidates = checks.value.where(
          (candidate) => sameScope(candidate) && candidate.id != protocol.id,
        );
        final currentScope = retainAll ? candidates : candidates.take(29);
        final otherScopes =
            checks.value.where((candidate) => !sameScope(candidate));
        final next = [protocol, ...currentScope, ...otherScopes];
        await _persist(next);
        checks.value = next;
        lastCheck.value = protocol;
      });

  static Future<void> clearLast() => _serial(() async {
        await _persist(const []);
        lastCheck.value = null;
        checks.value = const [];
      });

  static Future<void> updateProtocol(CheckProtocol protocol) =>
      _serial(() async {
        final index = checks.value.indexWhere((candidate) =>
            candidate.id == protocol.id &&
            candidate.ownerUserId == protocol.ownerUserId &&
            candidate.organizationId == protocol.organizationId);
        if (index < 0) throw StateError('Проверка не найдена в истории.');
        final next = List<CheckProtocol>.of(checks.value)..[index] = protocol;
        final last = lastCheck.value;
        final replaceLast = last?.id == protocol.id &&
            last?.ownerUserId == protocol.ownerUserId &&
            last?.organizationId == protocol.organizationId;
        await _persist(next);
        if (replaceLast) {
          lastCheck.value = protocol;
        }
        checks.value = next;
      });

  static Future<void> clearScope({
    required String ownerUserId,
    String? organizationId,
  }) =>
      _serial(() async {
        final normalizedOrganizationId = organizationId?.trim() ?? '';
        final next = checks.value
            .where(
              (protocol) =>
                  protocol.ownerUserId != ownerUserId ||
                  protocol.organizationId != normalizedOrganizationId,
            )
            .toList(growable: false);
        await _persist(next);
        checks.value = next;
        lastCheck.value = next.isEmpty ? null : next.first;
      });
}
