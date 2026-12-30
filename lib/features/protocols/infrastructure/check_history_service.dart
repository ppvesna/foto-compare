import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/check_protocol.dart';
import 'history_lock_native.dart'
    if (dart.library.js_interop) 'history_lock_web.dart';
import 'protocol_pending_native.dart'
    if (dart.library.js_interop) 'protocol_pending_web.dart' as pending;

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

  static Future<List<CheckProtocol>> _readStored(
      {bool recoverLegacy = false}) async {
    final prefs = await SharedPreferences.getInstance();
    if (kIsWeb) await prefs.reload();
    final listRaw = prefs.getString(_checksKey);
    if (listRaw != null && listRaw.isNotEmpty) {
      try {
        return (jsonDecode(listRaw) as List)
            .map((item) =>
                CheckProtocol.fromJson(Map<String, dynamic>.from(item as Map)))
            .toList();
      } catch (_) {
        // Loading can recover the legacy last record. A mutation must never
        // replace an unreadable full index with just that compatibility copy.
        if (!recoverLegacy) rethrow;
      }
    }
    final raw = prefs.getString(_lastCheckKey);
    if (raw == null || raw.isEmpty) return [];
    try {
      return [
        CheckProtocol.fromJson(
            Map<String, dynamic>.from(jsonDecode(raw) as Map))
      ];
    } catch (_) {
      if (!recoverLegacy) rethrow;
      return [];
    }
  }

  static void _publish(List<CheckProtocol> next) {
    checks.value = next;
    lastCheck.value = next.firstOrNull;
  }

  static Future<void> load() => _serial(() async {
        final rows = await _readStored(recoverLegacy: true);
        rows.sort((a, b) => b.createdAt.compareTo(a.createdAt));
        _publish(rows);
      });

  static Future<void> _mutate(
          FutureOr<List<CheckProtocol>> Function(List<CheckProtocol>) change,
          {String? pendingKey}) =>
      _serial(() => withHistoryLock(() async {
            Future<void> apply() async {
              // Another tab can have committed since this tab last loaded.
              final current = kIsWeb ? await _readStored() : checks.value;
              final next = await change(current);
              await _persist(next);
              _publish(next);
            }

            if (pendingKey == null) {
              await apply();
            } else {
              // Keep a concurrent browser retain from writing the payload
              // between the pending check and the index deletion.
              await pending.withRetainLock(pendingKey, apply);
            }
          }));

  static List<CheckProtocol> _withLast(
      List<CheckProtocol> rows, CheckProtocol protocol,
      {required bool retainAll}) {
    bool sameScope(CheckProtocol candidate) =>
        candidate.ownerUserId == protocol.ownerUserId &&
        candidate.organizationId == protocol.organizationId;
    final candidates = rows.where(
      (candidate) => sameScope(candidate) && candidate.id != protocol.id,
    );
    return [
      protocol,
      ...(retainAll ? candidates : candidates.take(29)),
      ...rows.where((candidate) => !sameScope(candidate)),
    ];
  }

  static Future<void> saveLast(CheckProtocol protocol,
          {bool retainAll = false}) =>
      _mutate((rows) => _withLast(rows, protocol, retainAll: retainAll));

  /// Allocate and insert a personal retry in one history transaction. The
  /// optional preparation saves the numbered full payload before indexing it.
  static Future<CheckProtocol> saveRetry(CheckProtocol draft,
      {required CheckProtocol source,
      Iterable<CheckProtocol> knownHistory = const [],
      bool retainAll = false,
      Future<CheckProtocol> Function(CheckProtocol)? prepareIndex}) async {
    late CheckProtocol allocated;
    await _mutate((rows) async {
      if (rows.any((p) =>
          p.ownerUserId == draft.ownerUserId &&
          p.organizationId == draft.organizationId &&
          p.id == draft.id)) {
        throw StateError('ID повторной проверки уже существует.');
      }
      allocated = CheckProtocol.fromJson({
        ...draft.toJson(),
        'attemptNumber':
            CheckProtocol.nextAttemptNumber(source, [...knownHistory, ...rows]),
      });
      final index =
          prepareIndex == null ? allocated : await prepareIndex(allocated);
      return _withLast(rows, index, retainAll: retainAll);
    });
    return allocated;
  }

  static Future<void> clearLast() => _serial(() => withHistoryLock(() async {
        await _persist(const []);
        _publish(const []);
      }));

  static Future<void> updateProtocol(CheckProtocol protocol) => _mutate((rows) {
        final index = rows.indexWhere((candidate) =>
            candidate.id == protocol.id &&
            candidate.ownerUserId == protocol.ownerUserId &&
            candidate.organizationId == protocol.organizationId);
        if (index < 0) throw StateError('Проверка не найдена в истории.');
        return List<CheckProtocol>.of(rows)..[index] = protocol;
      });

  /// Remove only the explicitly selected record in the current scope.
  static Future<void> deleteProtocol({
    required String protocolId,
    required String ownerUserId,
    String? organizationId,
  }) {
    final scope = organizationId?.trim() ?? '';
    final pendingKey = scope.isEmpty ? '$ownerUserId/$protocolId' : null;
    return _mutate((rows) async {
      final index = rows.indexWhere((p) =>
          p.id == protocolId &&
          p.ownerUserId == ownerUserId &&
          p.organizationId == scope);
      if (index < 0) return rows;
      final selected = rows[index];
      // A newer upload can be pending even before the index is updated.
      if (selected.organizationUploadPending ||
          (selected.localSummary && selected.cloudLocation.isEmpty) ||
          (pendingKey != null && await pending.read(pendingKey) != null)) {
        throw StateError(
            'Проверка ожидает отправки. Сначала завершите отправку.');
      }
      return List<CheckProtocol>.of(rows)..removeAt(index);
    }, pendingKey: pendingKey);
  }

  static Future<void> clearScope({
    required String ownerUserId,
    String? organizationId,
  }) =>
      _mutate((rows) {
        final normalizedOrganizationId = organizationId?.trim() ?? '';
        return rows
            .where((protocol) =>
                protocol.ownerUserId != ownerUserId ||
                protocol.organizationId != normalizedOrganizationId)
            .toList(growable: false);
      });
}
