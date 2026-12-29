import 'dart:typed_data';

import 'ocr_service.dart' show OcrResult;

bool get isBrowserOcrAvailable => false;

Future<OcrResult> recognizeBrowserText(Uint8List bytes) async =>
    throw UnsupportedError('Browser OCR is not available');
