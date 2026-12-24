@TestOn('browser')
library;

import 'dart:convert';
import 'package:photo_compare/features/references/infrastructure/reference_preferences_web.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:web/web.dart' as web;
import 'package:photo_compare/features/references/references.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final store = ReferenceStorage(ownerUserId: 'owner');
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
    expect(await store.loadActiveProfile(), isNull);
    expect(await store.loadForJob('old-job'), isNull);
    final legacy = await readReferenceValue('reference_profiles_v2');
    expect(jsonDecode(legacy!)[0]['bytes'], base64Encode([1, 2, 3]));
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

    await store.saveProfile(
        id: 'large-reference', bytes: large, label: 'Большой эталон');
    await store.bindToJob(jobId: 'new-job', referenceId: 'large-reference');
    final other = ReferenceStorage(ownerUserId: 'other');
    expect(await other.loadProfiles(), isEmpty);
    expect(await other.loadForJob('new-job'), isNull);

    final restored = await store.loadForJob('new-job');
    expect(restored!.bytes.length, large.length);
    expect(listEquals(restored.bytes, large), isTrue);
    expect((await store.loadActiveProfile())!.id, 'large-reference');
    expect((await store.loadProfiles()), hasLength(1));
    expect(prefs.getString('reference_profiles_v2'), isNull);

    final old = await store.saveProfile(
        id: 'replace', bytes: Uint8List.fromList([1]), label: 'old');
    final latest = await store.saveProfile(
        id: 'replace', bytes: Uint8List.fromList([2]), label: 'new');
    await store.releaseUnboundCopy(old);
    expect((await store.loadActiveProfile())?.bytes, [2]);
    await store.releaseUnboundCopy(latest);
    await store.delete('large-reference');
    expect(await store.loadForJob('new-job'), isNull);
    expect(await store.loadActiveProfile(), isNull);
    await store.clear();
    expect(await store.loadProfiles(), isEmpty);
    expect(await store.loadForJob('old-job'), isNull);
  });
}
