import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../domain/cloud_storage.dart';
import '../domain/storage_settings.dart';

abstract interface class GoogleDriveAuthorization {
  bool get configured;

  Future<Map<String, String>?> headers({required bool promptIfNecessary});

  Future<void> disconnect();
}

class GoogleSignInDriveAuthorization implements GoogleDriveAuthorization {
  static const driveFileScope = 'https://www.googleapis.com/auth/drive.file';
  static Future<void>? _initialization;

  final String clientId;
  String? _accessToken;

  GoogleSignInDriveAuthorization(this.clientId);

  @override
  bool get configured => clientId.trim().isNotEmpty;

  @override
  Future<Map<String, String>?> headers({
    required bool promptIfNecessary,
  }) async {
    if (!configured) return null;
    _initialization ??= GoogleSignIn.instance.initialize(clientId: clientId);
    await _initialization;
    final result =
        await GoogleSignIn.instance.authorizationClient.authorizationHeaders(
      const [driveFileScope],
      promptIfNecessary: promptIfNecessary,
    );
    _accessToken = result?['Authorization']?.replaceFirst('Bearer ', '');
    return result;
  }

  @override
  Future<void> disconnect() async {
    final token = _accessToken;
    _accessToken = null;
    if (token == null || token.isEmpty) return;
    await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(
      accessToken: token,
    );
  }
}

class GoogleDriveCloudStorage implements DriveArchiveStorage {
  static const _apiHost = 'www.googleapis.com';
  static const _folderMimeType = 'application/vnd.google-apps.folder';
  static const _rootFolderName = 'Trimatrix';

  final GoogleDriveAuthorization authorization;
  final http.Client _http;
  final String? ownerUserId;
  String? _verifiedToken;
  String? _verifiedAccount;
  String? get _bindingKey =>
      ownerUserId == null ? null : 'google_drive.account.$ownerUserId';

  String? _rootFolderId;
  String? _accountLabel;

  GoogleDriveCloudStorage({
    required String clientId,
    GoogleDriveAuthorization? authorization,
    http.Client? httpClient,
    this.ownerUserId,
  })  : authorization =
            authorization ?? GoogleSignInDriveAuthorization(clientId),
        _http = httpClient ?? http.Client() {
    if (ownerUserId == null && authorization == null) {
      throw ArgumentError('Для Google Drive требуется пользователь Trimatrix.');
    }
  }

  bool get configured => authorization.configured;

  @override
  AssetStorageLocation get location => AssetStorageLocation.googleDrive;

  @override
  Future<CloudConnection> connection() => _probe(promptIfNecessary: false);

  @override
  Future<CloudConnection> connect() => _probe(promptIfNecessary: true);

  @override
  Future<void> disconnect() async {
    final key = _bindingKey;
    if (key != null &&
        !await (await SharedPreferences.getInstance()).remove(key)) {
      throw StateError('Не удалось сохранить отключение Google Drive.');
    }
    _rootFolderId = null;
    _accountLabel = null;
    _verifiedToken = null;
    _verifiedAccount = null;
    await authorization.disconnect();
  }

  @override
  Future<CloudAsset> upload(CloudAssetUpload upload) async {
    _requirePersonalScope(upload.scope);
    final headers = await _requireHeaders();
    var folderId = await _ensureRootFolder(headers);
    for (final folder in upload.folders) {
      folderId = await _ensureFolder(folder, folderId, headers);
    }
    final existingId = await _findAssetId(upload.id, headers, folderId);
    final boundary = 'trimatrix-${DateTime.now().microsecondsSinceEpoch}';
    final metadata = <String, Object>{
      'name': upload.name,
      'mimeType': upload.mimeType,
      if (existingId == null) 'parents': [folderId],
      'appProperties': {
        'trimatrixAssetId': upload.id,
        if (upload.archiveRecordId != null)
          'trimatrixRecord': upload.archiveRecordId!,
        if (upload.archiveCollection != null)
          'trimatrixArchive': upload.archiveCollection!,
        if (upload.checksum != null) 'checksum': upload.checksum!,
      },
    };
    final body = BytesBuilder(copy: false)
      ..add(utf8.encode('--$boundary\r\n'))
      ..add(
          utf8.encode('Content-Type: application/json; charset=UTF-8\r\n\r\n'))
      ..add(utf8.encode(jsonEncode(metadata)))
      ..add(utf8.encode('\r\n--$boundary\r\n'))
      ..add(utf8.encode('Content-Type: ${upload.mimeType}\r\n\r\n'))
      ..add(upload.bytes)
      ..add(utf8.encode('\r\n--$boundary--'));
    final uri = Uri.https(
      _apiHost,
      existingId == null
          ? '/upload/drive/v3/files'
          : '/upload/drive/v3/files/$existingId',
      const {'uploadType': 'multipart', 'fields': 'id,name,size'},
    );
    final request = http.Request(existingId == null ? 'POST' : 'PATCH', uri)
      ..headers.addAll(headers)
      ..headers['Content-Type'] = 'multipart/related; boundary=$boundary'
      ..bodyBytes = body.takeBytes();
    final response = await http.Response.fromStream(await _http.send(request));
    _requireSuccess(response, operation: 'загрузка файла');
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final fileId = data['id'] as String;
    return CloudAsset(
      id: upload.id,
      name: upload.name,
      mimeType: upload.mimeType,
      sizeBytes: upload.bytes.length,
      storageKey: fileId,
      scope: upload.scope,
      checksum: upload.checksum,
    );
  }

  @override
  Future<Uint8List> download(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  }) async {
    _requirePersonalScope(scope);
    final headers = await _requireHeaders();
    final folderId = await _ensureRootFolder(headers);
    final fileId = await _findAssetId(assetId, headers, folderId);
    if (fileId == null) throw StateError('Google Drive file not found');
    final response = await _http.get(
      Uri.https(_apiHost, '/drive/v3/files/$fileId', const {'alt': 'media'}),
      headers: headers,
    );
    _requireSuccess(response, operation: 'загрузка файла из Google Drive');
    return response.bodyBytes;
  }

  @override
  Future<void> delete(
    String assetId, {
    CloudAssetScope scope = const CloudAssetScope.personal(),
  }) async {
    _requirePersonalScope(scope);
    final headers = await _requireHeaders();
    final folderId = await _ensureRootFolder(headers);
    final fileId = await _findAssetId(assetId, headers, folderId);
    if (fileId == null) return;
    final response = await _http.delete(
      Uri.https(_apiHost, '/drive/v3/files/$fileId'),
      headers: headers,
    );
    _requireSuccess(response, operation: 'удаление файла');
  }

  Future<CloudConnection> _probe({required bool promptIfNecessary}) async {
    if (promptIfNecessary) _rootFolderId = null;
    if (!configured) {
      return const CloudConnection(
        state: CloudConnectionState.error,
        errorMessage: 'Google OAuth Client ID не задан.',
      );
    }
    try {
      final headers = await authorization.headers(
        promptIfNecessary: promptIfNecessary,
      );
      if (headers == null) return CloudConnection.disconnected;
      final response = await _http.get(
        Uri.https(
          _apiHost,
          '/drive/v3/about',
          const {'fields': 'user(displayName,emailAddress)'},
        ),
        headers: headers,
      );
      _requireSuccess(response, operation: 'проверка Google Drive');
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      final user = Map<String, dynamic>.from(data['user'] as Map? ?? const {});
      final email = (user['emailAddress'] as String?)?.trim().toLowerCase();
      final key = _bindingKey;
      if (key != null) {
        if (email == null || email.isEmpty) {
          throw StateError('Google Drive не вернул аккаунт диска.');
        }
        final prefs = await SharedPreferences.getInstance();
        await prefs.reload();
        if (promptIfNecessary) {
          if (!await prefs.setString(key, email)) {
            throw StateError('Не удалось сохранить подключение Google Drive.');
          }
        } else {
          final expected = prefs.getString(key);
          if (expected == null) return CloudConnection.disconnected;
          if (expected != email) {
            throw StateError(
                'Google-аккаунт изменился. Подключите выбранный диск заново.');
          }
        }
        if (_verifiedAccount != email) _rootFolderId = null;
        _verifiedAccount = email;
        _verifiedToken = headers['Authorization'] ?? headers['authorization'];
      }
      if (_accountLabel?.toLowerCase() != email) _rootFolderId = null;
      _accountLabel = email;
      if (_accountLabel?.isEmpty ?? true) {
        _accountLabel = (user['displayName'] as String?)?.trim();
      }
      return CloudConnection(
        state: CloudConnectionState.connected,
        accountLabel: _accountLabel ?? 'Google Drive',
      );
    } catch (error) {
      return CloudConnection(
        state: CloudConnectionState.error,
        accountLabel: _accountLabel,
        errorMessage: error.toString(),
      );
    }
  }

  Future<Map<String, String>> _requireHeaders() async {
    final headers = await authorization.headers(promptIfNecessary: false);
    if (headers == null) {
      throw StateError(
          'Подключение Google Drive истекло. Откройте настройки хранения и подключите диск заново.');
    }
    final key = _bindingKey;
    if (key != null) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      final expected = prefs.getString(key);
      final pinnedAccount = Zone.current[this];
      if (pinnedAccount != null && expected != pinnedAccount) {
        throw StateError(
            'Google-аккаунт изменился во время отправки проверки.');
      }
      if (expected == null) {
        throw StateError(
            'Подключите Google Drive для этого пользователя Trimatrix в настройках хранения.');
      }
      final token = headers['Authorization'] ?? headers['authorization'];
      if (token != _verifiedToken || expected != _verifiedAccount) {
        final response = await _http.get(
            Uri.https(
                _apiHost, '/drive/v3/about', {'fields': 'user(emailAddress)'}),
            headers: headers);
        _requireSuccess(response, operation: 'проверка аккаунта диска');
        final email = ((jsonDecode(response.body)['user']
                as Map?)?['emailAddress'] as String?)
            ?.trim()
            .toLowerCase();
        if (email != expected) {
          _rootFolderId = null;
          _verifiedToken = null;
          throw StateError(
              'Google-аккаунт изменился. Подключите выбранный диск заново.');
        }
        if (_verifiedAccount != email) _rootFolderId = null;
        _verifiedAccount = email;
        _verifiedToken = token;
      }
    }
    return headers;
  }

  @override
  Future<T> withCurrentAccount<T>(Future<T> Function() operation) async {
    await _requireHeaders();
    return runZoned(operation, zoneValues: {this: _verifiedAccount});
  }

  @override
  Stream<Uint8List> archiveRows(String collection, {String? recordId}) async* {
    final headers = await _requireHeaders();
    final escaped = collection.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    var query =
        "trashed = false and appProperties has { key='trimatrixArchive' and value='$escaped' }";
    if (recordId != null) {
      final id = recordId.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
      // Older rows only have the logical ID. New variants share a record tag.
      query +=
          " and (appProperties has { key='trimatrixAssetId' and value='$id' } or appProperties has { key='trimatrixRecord' and value='$id' })";
    }
    String? token;
    do {
      final response = await _http.get(
          Uri.https(_apiHost, '/drive/v3/files', {
            'q': query,
            'spaces': 'drive',
            'orderBy': 'modifiedTime desc',
            'fields': 'nextPageToken,incompleteSearch,files(id)',
            'pageSize': '100',
            if (token != null) 'pageToken': token,
          }),
          headers: headers);
      _requireSuccess(response, operation: 'чтение списка проверок');
      final page = jsonDecode(response.body) as Map;
      if (page['incompleteSearch'] == true) {
        throw StateError('Google Drive вернул неполный список проверок.');
      }
      for (final file in page['files'] as List) {
        final row = await _http.get(
            Uri.https(
                _apiHost, '/drive/v3/files/${file['id']}', {'alt': 'media'}),
            headers: headers);
        _requireSuccess(row, operation: 'чтение записи проверки');
        yield row.bodyBytes;
      }
      token = page['nextPageToken'] as String?;
    } while (token != null);
  }

  Future<Map<String, String>> authorizedHeaders() => _requireHeaders();

  Future<String> _ensureRootFolder(Map<String, String> headers) async {
    final cached = _rootFolderId;
    if (cached != null) return cached;
    const query = "name = '$_rootFolderName' and "
        "mimeType = '$_folderMimeType' and trashed = false";
    final response = await _http.get(
      Uri.https(_apiHost, '/drive/v3/files', {
        'q': query,
        'spaces': 'drive',
        'fields': 'files(id,name)',
        'pageSize': '1',
      }),
      headers: headers,
    );
    _requireSuccess(response, operation: 'поиск папки Trimatrix');
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final files =
        (data['files'] as List? ?? const []).cast<Map<String, dynamic>>();
    if (files.isNotEmpty) {
      return _rootFolderId = files.first['id'] as String;
    }
    final createResponse = await _http.post(
      Uri.https(_apiHost, '/drive/v3/files', const {'fields': 'id'}),
      headers: {...headers, 'Content-Type': 'application/json'},
      body: jsonEncode({
        'name': _rootFolderName,
        'mimeType': _folderMimeType,
      }),
    );
    _requireSuccess(createResponse, operation: 'создание папки Trimatrix');
    final created = jsonDecode(createResponse.body) as Map<String, dynamic>;
    return _rootFolderId = created['id'] as String;
  }

  Future<String?> _findAssetId(
    String assetId,
    Map<String, String> headers,
    String folderId,
  ) async {
    final escaped = assetId.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    // Asset IDs already contain the owner. Search also finds legacy root files.
    final query = "trashed = false and "
        "appProperties has { key='trimatrixAssetId' and value='$escaped' }";
    final response = await _http.get(
      Uri.https(_apiHost, '/drive/v3/files', {
        'q': query,
        'spaces': 'drive',
        'fields': 'files(id)',
        'pageSize': '1',
      }),
      headers: headers,
    );
    _requireSuccess(response, operation: 'поиск файла');
    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final files =
        (data['files'] as List? ?? const []).cast<Map<String, dynamic>>();
    return files.isEmpty ? null : files.first['id'] as String;
  }

  Future<String> _ensureFolder(CloudAssetFolder folder, String parent,
      Map<String, String> headers) async {
    final id = folder.id.replaceAll(r'\', r'\\').replaceAll("'", r"\'");
    final response = await _http.get(
        Uri.https(_apiHost, '/drive/v3/files', {
          'q':
              "'$parent' in parents and trashed = false and mimeType = '$_folderMimeType' and appProperties has { key='trimatrixFolderId' and value='$id' }",
          'fields': 'files(id)',
          'pageSize': '1',
        }),
        headers: headers);
    _requireSuccess(response, operation: 'поиск папки');
    final files = (jsonDecode(response.body)['files'] as List? ?? const []);
    if (files.isNotEmpty) return files.first['id'] as String;
    final created = await _http.post(
        Uri.https(_apiHost, '/drive/v3/files', {'fields': 'id'}),
        headers: {...headers, 'Content-Type': 'application/json'},
        body: jsonEncode({
          'name': folder.name,
          'mimeType': _folderMimeType,
          'parents': [parent],
          'appProperties': {'trimatrixFolderId': folder.id}
        }));
    _requireSuccess(created, operation: 'создание папки');
    return jsonDecode(created.body)['id'] as String;
  }

  void _requireSuccess(http.Response response, {required String operation}) {
    if (response.statusCode >= 200 && response.statusCode < 300) return;
    throw StateError(
      'Google Drive: $operation не выполнена '
      '(${response.statusCode}).',
    );
  }

  void _requirePersonalScope(CloudAssetScope scope) {
    if (scope.type != CloudAssetScopeType.personal) {
      throw ArgumentError('Google Drive supports personal assets only');
    }
  }
}
