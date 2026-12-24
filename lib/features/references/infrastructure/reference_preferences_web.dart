import 'dart:async';
import 'dart:js_interop';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;

// Keep the existing JSON format, but do not put full-resolution images in
// localStorage. IndexedDB commits the profile and active-id changes together.
const _databaseName = 'trimatrix_references_v1';
const _storeName = 'values';
const _migrationKey = 'legacy_preferences_migrated_v1';
const _legacyKeys = [
  'reference_profiles_v2',
  'reference_profiles_active_id_v2',
  'reference_profiles_job_bindings_v1',
];
Future<web.IDBDatabase>? _opening;
Future<void>? _migration;

StateError _storageError(web.DOMException? error) => StateError(error?.name ==
        'QuotaExceededError'
    ? 'Недостаточно места для эталона в хранилище браузера. Освободите место на устройстве и повторите сохранение.'
    : 'Не удалось сохранить эталон в хранилище браузера. Проверьте разрешение на сохранение данных и повторите.');

Future<web.IDBDatabase> _open() => _opening ??= () async {
      final done = Completer<web.IDBDatabase>();
      try {
        final request = web.window.indexedDB.open(_databaseName, 1);
        request.onupgradeneeded = ((web.Event _) {
          final db = request.result as web.IDBDatabase;
          if (!db.objectStoreNames.contains(_storeName)) {
            db.createObjectStore(_storeName);
          }
        }).toJS;
        request.onsuccess = ((web.Event _) {
          final db = request.result as web.IDBDatabase;
          if (done.isCompleted) {
            db.close();
            return;
          }
          db.onversionchange = ((web.Event _) {
            db.close();
            _opening = null;
            _migration = null;
          }).toJS;
          done.complete(db);
        }).toJS;
        request.onerror = ((web.Event _) {
          if (!done.isCompleted) {
            done.completeError(_storageError(request.error));
          }
        }).toJS;
        request.onblocked = ((web.Event _) {
          if (!done.isCompleted) {
            done.completeError(StateError(
                'Закройте старые вкладки Trimatrix и повторите сохранение эталона.'));
          }
        }).toJS;
        return await done.future;
      } catch (_) {
        _opening = null;
        rethrow;
      }
    }();

Future<void> _committed(web.IDBTransaction transaction) {
  final done = Completer<void>();
  transaction.oncomplete = ((web.Event _) {
    if (!done.isCompleted) done.complete();
  }).toJS;
  void failed(web.Event _) {
    if (!done.isCompleted) done.completeError(_storageError(transaction.error));
  }

  transaction.onabort = failed.toJS;
  transaction.onerror = failed.toJS;
  return done.future;
}

Future<void> _migrate() => _migration ??= () async {
      try {
        final db = await _open();
        final prefs = await SharedPreferences.getInstance();
        final legacy = {
          for (final key in _legacyKeys) key: prefs.getString(key)
        };
        final transaction = db.transaction(_storeName.toJS, 'readwrite');
        final committed = _committed(transaction);
        final store = transaction.objectStore(_storeName);
        final marker = store.get(_migrationKey.toJS);
        var imported = false;
        // Check the marker inside the write transaction: two tabs cannot import
        // stale preferences over already migrated references.
        marker.onsuccess = ((web.Event _) {
          if (marker.result != null) return;
          imported = true;
          for (final entry in legacy.entries) {
            if (entry.value != null) {
              store.put(entry.value!.toJS, entry.key.toJS);
            }
          }
          store.put('1'.toJS, _migrationKey.toJS);
        }).toJS;
        await committed;
        if (!imported) return;
        // Delete legacy copies only AFTER the IndexedDB transaction commits.
        // Retain a newer legacy write from an old tab rather than deleting it.
        await prefs.reload();
        for (final entry in legacy.entries) {
          if (entry.value != null &&
              prefs.getString(entry.key) == entry.value) {
            await prefs.remove(entry.key);
          }
        }
      } catch (_) {
        _migration = null;
        rethrow;
      }
    }();

Future<String?> readReferenceValue(String key) async {
  await _migrate();
  final db = await _open();
  final transaction = db.transaction(_storeName.toJS, 'readonly');
  final committed = _committed(transaction);
  final request = transaction.objectStore(_storeName).get(key.toJS);
  String? value;
  request.onsuccess = ((web.Event _) {
    value = (request.result as JSString?)?.toDart;
  }).toJS;
  await committed;
  return value;
}

// A null result keeps the existing value. The comparison and update share
// one transaction, including when another tab has the same workspace open.
Future<void> updateReferenceValue(
    String key, String? Function(String?) update) async {
  await _migrate();
  final db = await _open();
  final transaction = db.transaction(_storeName.toJS, 'readwrite');
  final committed = _committed(transaction);
  final store = transaction.objectStore(_storeName);
  final request = store.get(key.toJS);
  request.onsuccess = ((web.Event _) {
    try {
      final next = update((request.result as JSString?)?.toDart);
      if (next != null) store.put(next.toJS, key.toJS);
    } catch (_) {
      transaction.abort();
    }
  }).toJS;
  await committed;
}
