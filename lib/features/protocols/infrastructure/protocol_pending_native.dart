import 'dart:io';
import 'package:path_provider/path_provider.dart';

Future<File> _file(String key) async {
  final root = await getApplicationSupportDirectory();
  final directory = Directory('${root.path}/pending-checks');
  await directory.create(recursive: true);
  return File('${directory.path}/${Uri.encodeComponent(key)}.json');
}

Future<String?> read(String key) async {
  final file = await _file(key);
  return await file.exists() ? file.readAsString() : null;
}

Future<void> write(String key, String? value) async {
  final file = await _file(key);
  if (value == null) {
    if (await file.exists()) await file.delete();
    return;
  }
  final temporary = File('${file.path}.tmp');
  await temporary.writeAsString(value, flush: true);
  await temporary.rename(file.path);
}
