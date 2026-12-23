import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'package:web/web.dart' as web;

Future<web.IDBDatabase> _open() async {
  final done = Completer<web.IDBDatabase>();
  final request = web.window.indexedDB.open('trimatrix_pending_checks_v1', 1);
  request.onupgradeneeded = ((web.Event _) {
    final db = request.result as web.IDBDatabase;
    if (!db.objectStoreNames.contains('checks')) db.createObjectStore('checks');
  }).toJS;
  request.onsuccess = ((web.Event _) {
    final db = request.result as web.IDBDatabase;
    if (done.isCompleted) {
      db.close();
    } else {
      done.complete(db);
    }
  }).toJS;
  request.onerror = ((web.Event _) {
    if (!done.isCompleted) {
      done.completeError(
          StateError('Не удалось открыть локальную очередь проверок.'));
    }
  }).toJS;
  request.onblocked = ((web.Event _) {
    if (!done.isCompleted) {
      done.completeError(StateError('Хранилище занято другой вкладкой.'));
    }
  }).toJS;
  return done.future;
}

Future<String?> read(String key) async {
  final db = await _open();
  try {
    final done = Completer<String?>();
    final request =
        db.transaction('checks'.toJS).objectStore('checks').get(key.toJS);
    request.onsuccess = ((web.Event _) =>
        done.complete((request.result as JSString?)?.toDart)).toJS;
    request.onerror = ((web.Event _) => done.completeError(
        StateError('Не удалось прочитать локальную проверку.'))).toJS;
    return await done.future;
  } finally {
    db.close();
  }
}

Future<void> write(String key, String? value) async {
  final db = await _open();
  try {
    final done = Completer<void>();
    final transaction = db.transaction('checks'.toJS, 'readwrite');
    transaction.oncomplete = ((web.Event _) {
      if (!done.isCompleted) done.complete();
    }).toJS;
    void failed(web.Event _) {
      if (!done.isCompleted) {
        done.completeError(
            StateError('Не удалось сохранить локальную копию проверки.'));
      }
    }

    transaction.onabort = failed.toJS;
    transaction.onerror = failed.toJS;
    final store = transaction.objectStore('checks');
    if (value == null) {
      store.delete(key.toJS);
    } else {
      store.put(value.toJS, key.toJS);
    }
    await done.future;
  } finally {
    db.close();
  }
}

/// Compare and delete within one readwrite transaction. Another tab's write
/// cannot be committed between the comparison and the delete request.
Future<bool> deleteIfProtocolMatches(
    String key, String expectedProtocol) async {
  final expected = jsonDecode(expectedProtocol) as Map;
  final db = await _open();
  try {
    final done = Completer<bool>();
    final transaction = db.transaction('checks'.toJS, 'readwrite');
    var matched = false;
    Object? failure;
    transaction.oncomplete = ((web.Event _) {
      if (!done.isCompleted) done.complete(matched);
    }).toJS;
    void failed(web.Event _) {
      if (!done.isCompleted) {
        done.completeError(failure ??
            StateError('Не удалось подтвердить локальную проверку.'));
      }
    }

    transaction.onabort = failed.toJS;
    transaction.onerror = failed.toJS;
    final store = transaction.objectStore('checks');
    final request = store.get(key.toJS);
    request.onsuccess = ((web.Event _) {
      try {
        final raw = (request.result as JSString?)?.toDart;
        if (raw == null) return;
        final protocol = (jsonDecode(raw) as Map)['protocol'] as Map;
        if ((protocol['revision'] ?? 1) == (expected['revision'] ?? 1) &&
            jsonEncode(protocol) == expectedProtocol) {
          // No await here: get + version check + delete share this transaction.
          store.delete(key.toJS);
          matched = true;
        }
      } catch (e) {
        failure = e;
        transaction.abort();
      }
    }).toJS;
    return await done.future;
  } finally {
    db.close();
  }
}
