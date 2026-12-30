import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_pending_native.dart'
    if (dart.library.js_interop) 'package:photo_compare/features/protocols/infrastructure/protocol_pending_web.dart'
    as pending;

class _LocalPath extends PathProviderPlatform {
  final String path;
  _LocalPath(this.path);
  @override
  Future<String?> getApplicationSupportPath() async => path;
}

class _OrganizationServer
    implements ProtocolCloudRepository, OrganizationProtocolUpload {
  bool connected = false;
  bool fails = false;
  int uploads = 0;
  CheckProtocol? receivedProtocol;
  Uint8List? reference, sample, preview;
  @override
  Future<bool> canUploadOrganizationProtocol() async => connected;
  @override
  Future<void> saveProtocol(
    CheckProtocol protocol, {
    Uint8List? previewPng,
    Uint8List? referenceImage,
    Uint8List? sampleImage,
  }) async {
    uploads++;
    if (fails) throw StateError('Server offline');
    receivedProtocol = protocol;
    reference = referenceImage;
    sample = sampleImage;
    preview = previewPng;
  }

  @override
  Future<List<CloudProtocolRecord>> listAccessibleProtocols(
          {int limit = 30}) async =>
      [];
  @override
  Future<Uint8List?> loadPreview(CloudProtocolRecord record) async => null;
}

// Restore the persisted index without relying on either in-memory cache.
Future<void> _reloadHistory() async {
  CheckHistoryService.checks.value = [];
  CheckHistoryService.lastCheck.value = null;
  SharedPreferences.resetStatic();
  await CheckHistoryService.load();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
      'organization originals and pending status survive reload and server failure',
      () async {
    if (!kIsWeb) {
      final dir = await Directory.systemTemp.createTemp('org-check-cache-test');
      final old = PathProviderPlatform.instance;
      PathProviderPlatform.instance = _LocalPath(dir.path);
      addTearDown(() async {
        PathProviderPlatform.instance = old;
        await dir.delete(recursive: true);
      });
    }
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    final check = CheckProtocol(
        id: CheckProtocol.newId(),
        ownerUserId: 'owner',
        organizationId: 'organization',
        jobId: 'job',
        createdAt: DateTime.utc(2026, 12, 30),
        score: 85,
        verdict: 'Внимание',
        refSize: '3000x3000',
        cmpSize: '3000x3000',
        labId: '',
        labMatch: null,
        stages: const []);
    // A confirmed organization check deliberately retains its originals.
    // Clean up this unique fixture only, including IndexedDB on Chrome.
    addTearDown(() async {
      await pending.write(
          'organization/${check.organizationId}/${check.ownerUserId}/${check.id}',
          null);
    });
    final ref = Uint8List.fromList([1, 2, 3]);
    final sample = Uint8List.fromList([4, 5, 6]);
    final preview = Uint8List.fromList([7, 8]);
    final queued = await PersonalProtocolCache.retainOrganization(check,
        reference: ref, sample: sample, preview: preview);
    final server = _OrganizationServer();
    expect(queued.organizationUploadPending, isTrue);
    expect(
        await PersonalProtocolCache.syncOrganization(queued, server), isFalse);
    expect(server.uploads, 0);
    await _reloadHistory();
    final restored = CheckHistoryService.forScope(
            ownerUserId: 'owner', organizationId: 'organization')
        .single;
    expect(restored.organizationUploadPending, isTrue);
    expect(restored.score, 85);
    expect(await PersonalProtocolCache.reference(restored), ref);
    expect(CheckHistoryService.forScope(ownerUserId: 'owner'), isEmpty);
    await expectLater(
        CheckHistoryService.deleteProtocol(
            protocolId: restored.id,
            ownerUserId: 'owner',
            organizationId: 'organization'),
        throwsStateError);
    server.connected = true;
    server.fails = true;
    await expectLater(PersonalProtocolCache.syncOrganization(restored, server),
        throwsStateError);
    await _reloadHistory();
    expect(CheckHistoryService.checks.value.single.organizationUploadPending,
        isTrue);
    server.fails = false;
    expect(
        await PersonalProtocolCache.syncOrganization(restored, server), isTrue);
    expect(server.receivedProtocol, isNotNull);
    expect(server.receivedProtocol!.organizationUploadPending, isFalse);
    expect(server.receivedProtocol!.organizationId, 'organization');
    expect(server.reference, ref);
    expect(server.sample, sample);
    expect(server.preview, preview);
    await _reloadHistory();
    expect(CheckHistoryService.checks.value.single.organizationUploadPending,
        isFalse);
    expect(CheckHistoryService.checks.value.single.cloudLocation,
        'Сервер организации');
    expect(await PersonalProtocolCache.reference(restored), ref);
    expect(await PersonalProtocolCache.syncOrganization(restored, server),
        isFalse);
    expect(server.uploads, 2);
  });
}
