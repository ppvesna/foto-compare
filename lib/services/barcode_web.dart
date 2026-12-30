import 'dart:ui' show Offset;
import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

typedef BrowserBarcode = ({
  String value,
  String format,
  int widthPx,
  int heightPx,
  List<Offset> corners,
});

const _assetDirectory = 'assets/zxing/';

// Keep the existing BarcodeService format names. ZXing reports variant
// formats (e.g. MicroQRCode) as well as their base symbology.
const _formatNames = {
  'EAN13': 'ean_13',
  'EAN8': 'ean_8',
  'UPCA': 'upc_a',
  'UPCE': 'upc_e',
  'Code128': 'code_128',
  'Code39': 'code_39',
  'Code93': 'code_93',
  'ITF': 'itf',
  'Codabar': 'codabar',
  'QRCode': 'qr_code',
  'DataMatrix': 'data_matrix',
  'PDF417': 'pdf417',
  'Aztec': 'aztec',
};

String _string(JSObject object, String property) =>
    object.getProperty<JSString>(property.toJS).toDart;

bool get isBrowserBarcodeAvailable =>
    globalContext.has('WebAssembly') &&
    globalContext.has('createImageBitmap') &&
    web.document.head != null;

// One initialized reader per document, shared by every scan. No native
// BarcodeDetector, CDN, or remote decoding fallback.
Future<JSObject>? _reader;
Future<JSObject> _getReader() => _reader ??= _initializeReader().catchError(
      (Object error, StackTrace stack) {
        // A failed initialization must not poison all subsequent scans.
        _reader = null;
        Error.throwWithStackTrace(error, stack);
      },
    );

// Keep the existing 15-second deadline. Label the actual failing operation
// rather than reporting an undifferentiated decoder timeout.
Future<T> _phase<T>(String name, Future<T> Function() action) async {
  final watch = Stopwatch()..start();
  if (kDebugMode) debugPrintSynchronously('ZXing [$name] start');
  try {
    final result = await action().timeout(const Duration(seconds: 15));
    if (kDebugMode) {
      debugPrintSynchronously(
          'ZXing [$name] done (${watch.elapsedMilliseconds} ms)');
    }
    return result;
  } catch (error, stack) {
    final failure = StateError('ZXing [$name] failed after '
        '${watch.elapsedMilliseconds} ms: $error');
    if (kDebugMode) debugPrintSynchronously(failure.toString());
    Error.throwWithStackTrace(failure, stack);
  }
}

// The web engine already knows the configured asset base (including deployments
// under a subpath). Fetch from that URL directly: the test platform's
// flutter/assets message channel may never answer rootBundle.load().
Future<Uint8List> _loadAsset(String name) async {
  final url = Uri.parse(web.document.baseURI)
      .resolve(ui_web.assetManager.getAssetUrl('$_assetDirectory$name'));
  if (kDebugMode) debugPrintSynchronously('ZXing GET $url');
  final response = await web.window
      .fetch(url.toString().toJS, web.RequestInit(mode: 'same-origin'))
      .toDart;
  if (!response.ok) {
    throw StateError('HTTP ${response.status} loading $url');
  }
  final bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
  if (bytes.isEmpty) throw StateError('Empty asset: $url');
  if (kDebugMode) {
    debugPrintSynchronously(
        'ZXing HTTP ${response.status}: ${bytes.length} bytes');
  }
  return bytes;
}

Future<JSObject> _initializeReader() async {
  final js = await _phase('assets/JS', () => _loadAsset('zxing_reader.js'));
  final wasm =
      await _phase('assets/WASM', () => _loadAsset('zxing_reader.wasm'));
  final url = web.URL.createObjectURL(web.Blob(
    [js.toJS].toJS,
    web.BlobPropertyBag(type: 'text/javascript'),
  ));
  final script = web.HTMLScriptElement()..src = url;
  final loaded = Completer<void>();
  final onLoad = script.onLoad.listen((_) {
    if (!loaded.isCompleted) loaded.complete();
  });
  final onError = script.onError.listen((_) {
    if (!loaded.isCompleted) {
      loaded.completeError(StateError('Local ZXing reader script failed'));
    }
  });
  try {
    await _phase('JS script', () async {
      web.document.head!.appendChild(script);
      await loaded.future;
      if (!globalContext.has('ZXingWASM')) {
        throw StateError('Script did not export ZXingWASM');
      }
    });
  } finally {
    await onLoad.cancel();
    await onError.cancel();
    script.remove();
    web.URL.revokeObjectURL(url);
  }

  final reader = globalContext.getProperty<JSObject>('ZXingWASM'.toJS);
  final overrides = JSObject()
    ..setProperty(
      'wasmBinary'.toJS,
      wasm.toJS,
    )
    // Emscripten resolves the name even when wasmBinary is supplied.
    // A fallback, if ever attempted, must never use the default CDN.
    ..setProperty(
        'locateFile'.toJS, ((JSString name, JSString prefix) => name).toJS);
  final options = JSObject()
    ..setProperty('overrides'.toJS, overrides)
    ..setProperty('fireImmediately'.toJS, true.toJS);
  await _phase(
      'WASM initialization',
      () => reader
          .callMethod<JSPromise<JSObject>>('prepareZXingModule'.toJS, options)
          .toDart);
  return reader;
}

Future<List<String>> browserBarcodeFormats() async {
  if (!isBrowserBarcodeAvailable) return const [];
  try {
    await _getReader();
    return _formatNames.values.toList(growable: false);
  } catch (_) {
    return const [];
  }
}

/// Reads encoded photos entirely in the browser. The browser only decodes
/// pixels; ZXing-WASM is the sole barcode decoder. No physical scale inferred.
Future<List<BrowserBarcode>> scanBrowserBarcodes(Uint8List bytes) async {
  if (bytes.isEmpty) throw const FormatException('Empty image');
  final reader = await _getReader();
  final blob = web.Blob([bytes.toJS].toJS);
  final bitmap = await _phase(
      'image decode', () => web.window.createImageBitmap(blob).toDart);
  final canvas = web.HTMLCanvasElement()
    ..width = bitmap.width
    ..height = bitmap.height;
  try {
    final context = canvas.getContext('2d') as web.CanvasRenderingContext2D;
    context.drawImage(bitmap, 0, 0);
    final image = context.getImageData(0, 0, bitmap.width, bitmap.height);
    final options = JSObject()
      ..setProperty(
          'formats'.toJS, _formatNames.keys.map((s) => s.toJS).toList().toJS)
      ..setProperty('returnErrors'.toJS, false.toJS)
      ..setProperty('textMode'.toJS, 'Plain'.toJS);
    final detected = await _phase(
        'barcode decode',
        () => reader
            .callMethod<JSPromise<JSArray<JSObject>>>(
                'readBarcodes'.toJS, image, options)
            .toDart);
    final results = <BrowserBarcode>[];
    for (final code in detected.toDart) {
      if (!code.getProperty<JSBoolean>('isValid'.toJS).toDart) continue;
      final value = _string(code, 'text');
      if (value.isEmpty) continue;
      final format = _formatNames[_string(code, 'format')] ??
          _formatNames[_string(code, 'symbology')];
      if (format == null) continue;
      final position = code.getProperty<JSObject>('position'.toJS);
      final xs = <double>[], ys = <double>[];
      final corners = <Offset>[];
      for (final corner in [
        'topLeft',
        'topRight',
        'bottomRight',
        'bottomLeft'
      ]) {
        final point = position.getProperty<JSObject>(corner.toJS);
        xs.add(point.getProperty<JSNumber>('x'.toJS).toDartDouble);
        ys.add(point.getProperty<JSNumber>('y'.toJS).toDartDouble);
        corners.add(Offset(xs.last, ys.last));
      }
      xs.sort();
      ys.sort();
      results.add((
        value: value,
        format: format,
        widthPx: (xs.last - xs.first).round(),
        heightPx: (ys.last - ys.first).round(),
        corners: corners,
      ));
    }
    return results;
  } finally {
    bitmap.close();
    canvas.width = 0;
    canvas.height = 0;
  }
}
