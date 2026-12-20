import 'package:shared_preferences/shared_preferences.dart';

Future<String?> readReferenceValue(String key) async =>
    (await SharedPreferences.getInstance()).getString(key);

Future<void> writeReferenceValues(Map<String, String?> values) async {
  final prefs = await SharedPreferences.getInstance();
  for (final entry in values.entries) {
    final saved = entry.value == null
        ? await prefs.remove(entry.key)
        : await prefs.setString(entry.key, entry.value!);
    if (!saved) throw StateError('Не удалось сохранить эталон на устройстве.');
  }
}
