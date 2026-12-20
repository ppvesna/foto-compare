import 'package:flutter/foundation.dart';

bool get isWebCompareWorkerSupported => false;

Future<Map<String, dynamic>> runWebCompareWorker({
  required Uint8List reference,
  required Uint8List sample,
  required int pixelStep,
  required int edgeTolerance,
  required String deltaEFormula,
  required bool includeGeometry,
  required bool includeCanonical,
  bool trimatrixEnabled = false,
  ValueChanged<String>? onProgress,
}) {
  throw UnsupportedError('Web Worker is available only in a browser');
}

Future<Map<String, dynamic>> runWebAlignmentWorker({
  required Uint8List reference,
  required Uint8List sample,
  required Float64List referencePoints,
  required Float64List samplePoints,
  required int canonicalLongPx,
  required int maxSourceDim,
  ValueChanged<String>? onProgress,
}) {
  throw UnsupportedError('Web Worker is available only in a browser');
}

Future<Map<String, dynamic>> runWebPointWorker({
  required Uint8List reference,
  required Uint8List sample,
  required double normalizedX,
  required double normalizedY,
  required double diameterMm,
  required double pixelsPerMm,
}) {
  throw UnsupportedError('Web Worker is available only in a browser');
}

Future<({Uint8List bytes, int width, int height})> runWebCropWorker({
  required Uint8List image,
  required int x,
  required int y,
  required int width,
  required int height,
  ValueChanged<String>? onProgress,
}) {
  throw UnsupportedError('Web Worker is available only in a browser');
}
