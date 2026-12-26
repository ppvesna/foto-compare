// The service already serializes writes within the native application.
Future<void> withHistoryLock(Future<void> Function() action) => action();
