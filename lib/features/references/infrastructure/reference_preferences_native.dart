import 'package:shared_preferences/shared_preferences.dart';

Future<String?> readReferenceValue(String key) async =>
    (await SharedPreferences.getInstance()).getString(key);

Future<void>? _writes;

Future<void> updateReferenceValue(
    String key, String? Function(String?) update) {
  Future<void> write() async {
    final prefs = await SharedPreferences.getInstance();
    final next = update(prefs.getString(key));
    if (next != null && !await prefs.setString(key, next)) {
      throw StateError('Не удалось сохранить эталон на устройстве.');
    }
  }

  final previous = _writes;
  final operation = previous == null
      ? write()
      : previous.catchError((Object _) {}).then((_) => write());
  _writes = operation;
  return operation.whenComplete(() {
    if (identical(_writes, operation)) _writes = null;
  });
}
