import 'dart:convert';
import 'package:http/http.dart' as http;
import '../domain/cloud_file_sharing.dart';
import '../domain/storage_settings.dart';
import 'google_drive_cloud_storage.dart';
import 'storage_settings_service.dart';

typedef DriveFilePicker = Future<String?> Function(String token);
typedef CloudRecipientLoader = Future<List<CloudFileRecipient>> Function(
    String threadId);

class GoogleDriveFileSharing implements CloudFileSharing {
  final GoogleDriveCloudStorage storage;
  final StorageSettingsScope scope;
  final DriveFilePicker picker;
  final CloudRecipientLoader recipients;
  final http.Client transport;
  final bool pickerConfigured;
  GoogleDriveFileSharing(
      {required this.storage,
      required this.scope,
      required this.picker,
      required this.recipients,
      required this.pickerConfigured,
      http.Client? transport})
      : transport = transport ?? http.Client();

  Future<Map<String, String>> _headers() async {
    final settings = await StorageSettingsService.load(scope: scope);
    if (settings.primaryLocation != AssetStorageLocation.googleDrive ||
        !storage.configured) {
      throw StateError('Подключите своё облако в «Настройки → Хранение».');
    }
    final headers =
        await storage.authorization.headers(promptIfNecessary: false);
    if (headers == null) {
      throw StateError(
          'Подключение Google Drive истекло. Откройте «Настройки → Хранение» и подключитесь снова.');
    }
    return headers;
  }

  @override
  Future<CloudFileShare?> pick(String threadId) async {
    final headers = await _headers();
    if (!pickerConfigured) {
      throw StateError(
          'Выбор файлов Google Drive ещё не настроен в этой установке приложения.');
    }
    final token = headers['Authorization'] ?? headers['authorization'];
    if (token == null || !token.startsWith('Bearer ')) {
      throw StateError('Подключите Google Drive заново.');
    }
    final id = await picker(token.substring(7));
    if (id == null) return null;
    if (!RegExp(r'^[A-Za-z0-9_-]+$').hasMatch(id)) {
      throw StateError('Google Drive вернул некорректный файл.');
    }
    final response = await transport
        .get(
            Uri.https('www.googleapis.com', '/drive/v3/files/$id', {
              'fields':
                  'id,name,mimeType,webViewLink,capabilities(canShare),trashed',
              'supportsAllDrives': 'true'
            }),
            headers: headers)
        .timeout(const Duration(seconds: 30));
    _success(response);
    final file = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
    if (file['trashed'] == true ||
        file['mimeType'] == 'application/vnd.google-apps.folder') {
      throw StateError('Выберите файл, который не находится в корзине.');
    }
    if ((file['capabilities'] as Map?)?['canShare'] != true) {
      throw StateError(
          'Этот Google-аккаунт не может предоставлять доступ к файлу. Выберите свой файл или отправьте готовую ссылку.');
    }
    final url = Uri.tryParse(file['webViewLink'] as String? ?? '');
    if (url == null ||
        url.scheme != 'https' ||
        !url.host.endsWith('.google.com') ||
        url.userInfo.isNotEmpty) {
      throw StateError('Google Drive не вернул ссылку на файл.');
    }
    final members = await recipients(threadId);
    if (members.isEmpty) throw StateError('В этом чате нет получателей файла.');
    return CloudFileShare(
        threadId: threadId,
        fileId: id,
        fileName: file['name'] as String? ?? 'Файл',
        url: url,
        recipients: List.unmodifiable(members));
  }

  @override
  Future<Uri> grantReadAccess(CloudFileShare share) async {
    final headers = await _headers();
    final members = await recipients(share.threadId);
    final approved = share.recipients.map((m) => m.email.toLowerCase()).toSet();
    final current = members.map((m) => m.email.toLowerCase()).toSet();
    if (current.length != approved.length || !current.containsAll(approved)) {
      throw StateError(
          'Состав чата изменился. Выберите файл заново и подтвердите получателей.');
    }
    final existing = <String>{};
    String? page;
    do {
      final response = await transport
          .get(
              Uri.https('www.googleapis.com',
                  '/drive/v3/files/${share.fileId}/permissions', {
                'fields':
                    'permissions(type,emailAddress,role,deleted),nextPageToken',
                'pageSize': '100',
                'supportsAllDrives': 'true',
                if (page != null) 'pageToken': page
              }),
              headers: headers)
          .timeout(const Duration(seconds: 30));
      _success(response);
      final body = Map<String, dynamic>.from(jsonDecode(response.body) as Map);
      for (final permission in (body['permissions'] as List? ?? [])) {
        if (permission['type'] == 'user' &&
            permission['deleted'] != true &&
            permission['emailAddress'] is String) {
          existing.add(_email(permission['emailAddress'] as String));
        }
      }
      page = body['nextPageToken'] as String?;
    } while (page != null && page.isNotEmpty);
    // Serial operations: Drive does not support concurrent permission updates.
    for (final member in members) {
      if (existing.contains(_email(member.email))) continue;
      final response = await transport
          .post(
              Uri.https('www.googleapis.com',
                  '/drive/v3/files/${share.fileId}/permissions', {
                'sendNotificationEmail': 'false',
                'supportsAllDrives': 'true',
                'fields': 'id'
              }),
              headers: {...headers, 'Content-Type': 'application/json'},
              body: jsonEncode({
                'type': 'user',
                'role': 'reader',
                'emailAddress': member.email
              }))
          .timeout(const Duration(seconds: 30));
      _success(response);
      existing.add(_email(member.email));
    }
    return share.url;
  }

  String _email(String email) {
    final parts = email.trim().toLowerCase().split('@');
    if (parts.length == 2 &&
        (parts[1] == 'gmail.com' || parts[1] == 'googlemail.com')) {
      return '${parts[0].split('+').first.replaceAll('.', '')}@gmail.com';
    }
    return email.trim().toLowerCase();
  }

  void _success(http.Response response) {
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
          'Google Drive не выполнил действие (${response.statusCode}). Проверьте доступ к файлу и подключение облака.');
    }
  }
}
