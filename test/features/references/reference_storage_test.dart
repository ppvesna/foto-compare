import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/references/references.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    ReferenceStorage.profiles.value = const [];
  });

  test('loads an active reference and legacy layout profile JSON', () async {
    SharedPreferences.setMockInitialValues({
      'reference_profiles_v2': jsonEncode([_legacyReferenceJson()]),
      'reference_profiles_active_id_v2': 'reference-1',
    });

    final reference = await ReferenceStorage.loadActiveProfile();

    expect(reference, isNotNull);
    expect(reference!.id, 'reference-1');
    expect(reference.label, 'Эталон 1');
    expect(reference.bytes, [1, 2, 3, 4]);
    expect(reference.layoutProfile?.refAnchors.first.id, 'pt_0');
    expect(reference.layoutProfile?.cropRegion?.x, 0.1);
    expect(reference.layoutProfile?.cropRegion?.w, closeTo(0.8, 0.0001));
    expect(reference.layoutProfile?.reprojError, 1.25);
    expect(reference.layoutProfile?.widthMm, 120.0);
    expect(reference.layoutProfile?.heightMm, 80.0);
  });

  test('saving the same reference id updates instead of duplicating it',
      () async {
    await ReferenceStorage.saveProfile(
      id: 'reference-1',
      bytes: Uint8List.fromList([1, 2, 3]),
      label: 'Первый',
    );
    await ReferenceStorage.saveProfile(
      id: 'reference-1',
      bytes: Uint8List.fromList([4, 5, 6]),
      label: 'Обновлённый',
    );

    final references = await ReferenceStorage.loadProfiles();

    expect(references, hasLength(1));
    expect(references.single.label, 'Обновлённый');
    expect(references.single.bytes, [4, 5, 6]);
  });

  test('cloud cleanup keeps references assigned to organization jobs',
      () async {
    await ReferenceStorage.saveProfile(
        id: 'bound', bytes: Uint8List.fromList([1]), label: 'Assigned');
    await ReferenceStorage.saveProfile(
        id: 'personal', bytes: Uint8List.fromList([2]), label: 'Personal');
    await ReferenceStorage.bindToJob(
        jobId: 'organization-job', referenceId: 'bound');
    await ReferenceStorage.releaseUnboundCopy('bound');
    await ReferenceStorage.releaseUnboundCopy('personal');
    expect((await ReferenceStorage.loadProfiles()).single.id, 'bound');
    expect(
        (await ReferenceStorage.loadForJob('organization-job'))?.id, 'bound');
  });

  test('keeps a separate saved reference binding for each job', () async {
    await ReferenceStorage.saveProfile(
      id: 'reference-1',
      bytes: Uint8List.fromList([1]),
      label: 'Эталон 1',
    );
    await ReferenceStorage.saveProfile(
      id: 'reference-2',
      bytes: Uint8List.fromList([2]),
      label: 'Эталон 2',
    );

    await ReferenceStorage.bindToJob(
      jobId: 'job-1',
      referenceId: 'reference-1',
    );
    await ReferenceStorage.bindToJob(
      jobId: 'job-2',
      referenceId: 'reference-2',
    );

    expect((await ReferenceStorage.loadForJob('job-1'))?.id, 'reference-1');
    expect((await ReferenceStorage.loadForJob('job-2'))?.id, 'reference-2');
    expect(await ReferenceStorage.loadForJob('job-3'), isNull);
  });

  test('deleting a reference removes its job binding', () async {
    await ReferenceStorage.saveProfile(
      id: 'reference-1',
      bytes: Uint8List.fromList([1]),
      label: 'Эталон 1',
    );
    await ReferenceStorage.bindToJob(
      jobId: 'job-1',
      referenceId: 'reference-1',
    );

    await ReferenceStorage.delete('reference-1');

    expect(await ReferenceStorage.loadForJob('job-1'), isNull);
  });
}

Map<String, dynamic> _legacyReferenceJson() => {
      'id': 'reference-1',
      'label': 'Эталон 1',
      'bytes': base64Encode([1, 2, 3, 4]),
      'layoutProfile': {
        'id': 'profile-1',
        'name': 'Профиль 1',
        'refAnchors': [
          {'x': 0.1, 'y': 0.1},
          {'x': 0.9, 'y': 0.1},
          {'x': 0.9, 'y': 0.9},
          {'x': 0.1, 'y': 0.9},
        ],
        'homography': [1, 0, 0, 0, 1, 0, 0, 0, 1],
        'cropRegion': {
          'left': 0.1,
          'top': 0.2,
          'right': 0.9,
          'bottom': 0.8,
        },
        'widthMm': 120,
        'heightMm': 80,
        'reprojError': 1.25,
        'createdAt': '2026-07-01T10:00:00.000Z',
      },
      'createdAt': '2026-07-01T10:00:00.000Z',
    };
