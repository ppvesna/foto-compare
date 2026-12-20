@TestOn('browser')
library;

import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;
import 'package:photo_compare/features/references/references.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'migrates references and saves unchanged large images beyond localStorage quota',
      () async {
    SharedPreferences.setMockInitialValues({
      'reference_profiles_v2': jsonEncode([
        {
          'id': 'old-reference',
          'label': 'Прежний эталон',
          'bytes': base64Encode([1, 2, 3]),
          'layoutProfile': null,
          'createdAt': '2026-01-01T00:00:00Z',
        }
      ]),
      'reference_profiles_active_id_v2': 'old-reference',
      'reference_profiles_job_bindings_v1':
          jsonEncode({'old-job': 'old-reference'}),
    });
    final old = await ReferenceStorage.loadActiveProfile();
    expect(old!.bytes, [1, 2, 3]);
    expect((await ReferenceStorage.loadForJob('old-job'))!.id, 'old-reference');
    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('reference_profiles_v2'), isNull);
    expect(prefs.getString('reference_profiles_active_id_v2'), isNull);
    expect(prefs.getString('reference_profiles_job_bindings_v1'), isNull);

    final large = Uint8List(6 * 1024 * 1024);
    for (var i = 0; i < large.length; i++) {
      large[i] = i % 251;
    }
    final oldPayload = jsonEncode([
      {'bytes': base64Encode(large)}
    ]);
    expect(
        () => web.window.localStorage
            .setItem('reference-quota-control', oldPayload),
        throwsA(predicate(
            (error) => error.toString().toLowerCase().contains('quota'))));
    addTearDown(
        () => web.window.localStorage.removeItem('reference-quota-control'));

    await ReferenceStorage.saveProfile(
        id: 'large-reference', bytes: large, label: 'Большой эталон');
    await ReferenceStorage.bindToJob(
        jobId: 'new-job', referenceId: 'large-reference');
    // Force reads from the browser database rather than the UI notifier.
    ReferenceStorage.profiles.value = const [];
    final restored = await ReferenceStorage.loadForJob('new-job');
    expect(restored!.bytes.length, large.length);
    expect(listEquals(restored.bytes, large), isTrue);
    expect((await ReferenceStorage.loadActiveProfile())!.id, 'large-reference');
    expect((await ReferenceStorage.loadProfiles()), hasLength(2));
    expect(prefs.getString('reference_profiles_v2'), isNull);

    await ReferenceStorage.delete('large-reference');
    expect(await ReferenceStorage.loadForJob('new-job'), isNull);
    expect((await ReferenceStorage.loadActiveProfile())!.id, 'old-reference');
    await ReferenceStorage.clear();
    expect(await ReferenceStorage.loadProfiles(), isEmpty);
    expect(await ReferenceStorage.loadForJob('old-job'), isNull);
  });
}
