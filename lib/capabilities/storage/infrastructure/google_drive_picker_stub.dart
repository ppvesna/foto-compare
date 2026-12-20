bool get supportsGoogleDrivePicker => false;
Future<String?> pickGoogleDriveFile(
        {required String token,
        required String apiKey,
        required String appId}) async =>
    throw UnsupportedError(
        'Выбор Google Drive доступен в браузерной версии приложения.');
