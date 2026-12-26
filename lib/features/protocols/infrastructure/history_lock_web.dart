import 'dart:async';
import 'dart:js_interop';

import 'package:web/web.dart' as web;

// One lock for the whole index, including all users and workspaces on this origin.
Future<void> withHistoryLock(Future<void> Function() action) async {
  final locks = web.window.navigator.locks;
  if ((locks as JSAny?).isUndefinedOrNull) {
    throw StateError(
        'Для сохранения истории откройте приложение по HTTPS или на localhost в браузере с поддержкой Web Locks.');
  }
  // Keep the Dart exception and stack on this side of the JS promise boundary.
  AsyncError? failure;
  Future<void> runAction() async {
    try {
      await action();
    } catch (error, stack) {
      failure = AsyncError(error, stack);
    }
  }

  await locks.request('trimatrix.check_protocols_v2',
      ((web.Lock _) => runAction().toJS).toJS).toDart;
  final caught = failure;
  if (caught != null) {
    Error.throwWithStackTrace(caught.error, caught.stackTrace);
  }
}
