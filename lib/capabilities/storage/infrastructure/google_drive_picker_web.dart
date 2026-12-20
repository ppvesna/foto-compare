import 'dart:js_interop';

@JS('trimatrixPickDriveFile')
external JSPromise<JSString?> _pick(
    JSString token, JSString apiKey, JSString appId);

bool get supportsGoogleDrivePicker => true;
Future<String?> pickGoogleDriveFile(
        {required String token,
        required String apiKey,
        required String appId}) async =>
    (await _pick(token.toJS, apiKey.toJS, appId.toJS).toDart)?.toDart;
