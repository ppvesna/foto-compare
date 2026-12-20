import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/capabilities/storage/domain/cloud_file_sharing.dart';
import 'package:photo_compare/capabilities/storage/infrastructure/google_drive_file_sharing.dart';

class _Authorization implements GoogleDriveAuthorization {
  @override
  bool get configured => true;
  @override
  Future<Map<String, String>?> headers(
          {required bool promptIfNecessary}) async =>
      {'Authorization': 'Bearer synthetic-token'};
  @override
  Future<void> disconnect() async {}
}

void main() {
  final scope = StorageSettingsScope.personal('author');
  const recipient =
      CloudFileRecipient(email: 'peer@example.com', label: 'Коллега');
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await StorageSettingsService.save(
        const StorageSettings(
            primaryLocation: AssetStorageLocation.googleDrive,
            syncProtocolMetadata: true,
            syncPreviews: true,
            syncOriginals: true),
        scope: scope);
  });
  GoogleDriveFileSharing service(
          {required MockClient client,
          DriveFilePicker? picker,
          CloudRecipientLoader? recipients,
          bool configured = true,
          StorageSettingsScope? selectedScope}) =>
      GoogleDriveFileSharing(
          storage: GoogleDriveCloudStorage(
              clientId: 'test', authorization: _Authorization()),
          scope: selectedScope ?? scope,
          picker: picker ??
              ((token) async {
                expect(token, 'synthetic-token');
                return 'selected-file';
              }),
          recipients: recipients ?? ((id) async => [recipient]),
          pickerConfigured: configured,
          transport: client);
  Map<String, dynamic> metadata() => {
        'id': 'selected-file',
        'name': 'Оттиск.pdf',
        'mimeType': 'application/pdf',
        'webViewLink': 'https://drive.google.com/file/d/selected-file/view',
        'capabilities': {'canShare': true}
      };
  test('picker and metadata form a link without upload or permission changes',
      () async {
    final calls = <String>[];
    final port = service(client: MockClient((request) async {
      calls.add(request.method);
      expect(request.url.path, '/drive/v3/files/selected-file');
      return http.Response(jsonEncode(metadata()), 200,
          headers: {'content-type': 'application/json; charset=utf-8'});
    }));
    final share = await port.pick('group');
    expect(share!.fileName, 'Оттиск.pdf');
    expect(share.url.toString(),
        'https://drive.google.com/file/d/selected-file/view');
    expect(share.recipients.single.email, recipient.email);
    expect(calls, ['GET']);
  });
  test('another account storage is not silently selected', () async {
    final port = service(
        selectedScope: StorageSettingsScope.personal('other-user'),
        picker: (_) async => throw StateError('Picker must not open'),
        client: MockClient(
            (_) async => throw StateError('No network before connection')));
    await expectLater(port.pick('group'), throwsStateError);
  });
  test('cancellation and missing Picker configuration do not modify files',
      () async {
    final client =
        MockClient((_) async => throw StateError('No Drive changes'));
    expect(
        await service(client: client, picker: (_) async => null).pick('group'),
        isNull);
    await expectLater(service(client: client, configured: false).pick('group'),
        throwsStateError);
  });
  test(
      'read permissions are serial, private, do not notify and preserve existing writer',
      () async {
    var inFlight = 0;
    final granted = <String>[];
    final port = service(
        recipients: (_) async => [
              recipient,
              const CloudFileRecipient(
                  email: 'second@example.com', label: 'Второй'),
              const CloudFileRecipient(
                  email: 'existing@example.com', label: 'Уже имеет доступ')
            ],
        client: MockClient((request) async {
          if (request.method == 'GET') {
            return http.Response(
                jsonEncode({
                  'permissions': [
                    {
                      'type': 'user',
                      'emailAddress': 'existing@example.com',
                      'role': 'writer'
                    }
                  ]
                }),
                200);
          }
          expect(++inFlight, 1);
          expect(request.url.queryParameters['sendNotificationEmail'], 'false');
          final body = jsonDecode(request.body) as Map;
          expect(body['type'], 'user');
          expect(body['role'], 'reader');
          granted.add(body['emailAddress'] as String);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          inFlight--;
          return http.Response('{"id":"permission"}', 200);
        }));
    final share = CloudFileShare(
        threadId: 'group',
        fileId: 'selected-file',
        fileName: 'Test',
        url: Uri.parse('https://drive.google.com/file/d/selected-file/view'),
        recipients: await port.recipients('group'));
    expect(await port.grantReadAccess(share), share.url);
    expect(granted, ['peer@example.com', 'second@example.com']);
  });
  test(
      'changed group membership requires a new confirmation before permissions',
      () async {
    final port = service(
        recipients: (_) async => [
              const CloudFileRecipient(email: 'new@example.com', label: 'Новый')
            ],
        client: MockClient(
            (_) async => throw StateError('No permission changes allowed')));
    await expectLater(
        port.grantReadAccess(CloudFileShare(
            threadId: 'group',
            fileId: 'id',
            fileName: 'Test',
            url: Uri.parse('https://drive.google.com/file/d/id/view'),
            recipients: const [recipient])),
        throwsStateError);
  });
  test(
      'Gmail plus aliases of an existing owner do not downgrade owner permissions',
      () async {
    const alias =
        CloudFileRecipient(email: 'owner.name+test@gmail.com', label: 'Тест');
    final port = service(
        recipients: (_) async => [alias],
        client: MockClient((request) async {
          expect(request.method, 'GET');
          return http.Response(
              jsonEncode({
                'permissions': [
                  {
                    'type': 'user',
                    'role': 'owner',
                    'emailAddress': 'ownername@gmail.com'
                  }
                ]
              }),
              200);
        }));
    await port.grantReadAccess(CloudFileShare(
        threadId: 'group',
        fileId: 'file',
        fileName: 'Test',
        url: Uri.parse('https://drive.google.com/file/d/file/view'),
        recipients: const [alias]));
  });
  test('permission errors do not yield a successful link', () async {
    final port = service(
        client: MockClient((request) async => request.method == 'GET'
            ? http.Response('{"permissions":[]}', 200)
            : http.Response('{}', 403)));
    await expectLater(
        port.grantReadAccess(CloudFileShare(
            threadId: 'group',
            fileId: 'file',
            fileName: 'Test',
            url: Uri.parse('https://drive.google.com/file/d/file/view'),
            recipients: const [recipient])),
        throwsStateError);
  });
}
