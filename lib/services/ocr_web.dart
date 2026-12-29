import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:ui_web' as ui_web;

import 'package:flutter/foundation.dart';
import 'package:web/web.dart' as web;

import 'ocr_service.dart' show OcrBlock, OcrResult;

const _directory = 'assets/tesseract/';
const _deadline = Duration(seconds: 15);

bool get isBrowserOcrAvailable =>
    globalContext.has('WebAssembly') &&
    globalContext.has('Worker') &&
    globalContext.has('createImageBitmap') &&
    web.document.head != null;

String _assetUrl(String name) {
  final uri = Uri.parse(web.document.baseURI)
      .resolve(ui_web.assetManager.getAssetUrl('$_directory$name'));
  if (uri.origin != Uri.parse(web.window.location.href).origin) {
    throw StateError('OCR assets must be served from the same origin');
  }
  return uri.toString();
}

Future<JSObject> _loadApi() async {
  if (!globalContext.has('Tesseract')) {
    final script = web.HTMLScriptElement()..src = _assetUrl('tesseract.min.js');
    final ready = Completer<void>();
    final load = script.onLoad.listen((_) {
      if (!ready.isCompleted) ready.complete();
    });
    final error = script.onError.listen((_) {
      if (!ready.isCompleted) {
        ready.completeError(StateError('Cannot load local Tesseract JS'));
      }
    });
    try {
      web.document.head!.appendChild(script);
      await ready.future.timeout(_deadline);
    } finally {
      await load.cancel();
      await error.cancel();
      script.remove();
    }
  }
  if (!globalContext.has('Tesseract')) {
    throw StateError('Local Tesseract API not found');
  }
  return globalContext.getProperty<JSObject>('Tesseract'.toJS);
}

// Only the active job listens for worker failures. A long-lived worker must
// not accumulate listeners for all completed recognition jobs.
class _WorkerSignals {
  String? _error;
  Completer<String>? _active;

  void fail(String error) {
    _error = error;
    final active = _active;
    if (active != null && !active.isCompleted) active.complete(error);
  }

  Future<T> run<T>(Future<T> Function() operation) async {
    if (_error case final error?) throw StateError(error);
    final pending = Completer<String>();
    _active = pending;
    try {
      return await Future.any<T>([
        operation(),
        pending.future.then<T>((reason) => throw StateError(reason)),
      ]).timeout(_deadline);
    } finally {
      _active = null;
    }
  }
}

class _WorkerSession {
  final JSObject worker;
  final _WorkerSignals signals;
  _WorkerSession(this.worker, this.signals);

  Future<void> terminate() async {
    // Terminate is synchronous at the browser Worker level, even though
    // Tesseract exposes a promise. Do not retain a failed worker.
    try {
      await worker.callMethod<JSPromise<JSAny?>>('terminate'.toJS).toDart;
    } catch (_) {
      // The worker may already have terminated.
    }
  }

  Future<JSObject> recognize(Uint8List bytes) async {
    final output = JSObject()..setProperty('blocks'.toJS, true.toJS);
    return signals.run(() => worker
        .callMethod<JSPromise<JSObject>>(
            'recognize'.toJS, bytes.toJS, JSObject(), output)
        .toDart);
  }
}

Future<_WorkerSession> _createSession() async {
  final api = await _loadApi();
  final signals = _WorkerSignals();
  final options = JSObject()
    ..setProperty('workerPath'.toJS, _assetUrl('worker.min.js').toJS)
    ..setProperty('corePath'.toJS, _assetUrl('').toJS)
    ..setProperty('langPath'.toJS, _assetUrl('').toJS)
    ..setProperty('workerBlobURL'.toJS, false.toJS)
    ..setProperty('cacheMethod'.toJS, 'none'.toJS)
    ..setProperty(
        'errorHandler'.toJS,
        ((JSAny? error) {
          signals.fail('Tesseract worker error: $error');
        }).toJS);
  // OEM 1 uses the two vendored LSTM cores (SIMD / plain WASM).
  // German first preserves umlauts on mixed German/English print labels.
  final starting = api
      .callMethod<JSPromise<JSObject>>(
          'createWorker'.toJS,
          ['deu', 'eng', 'rus'].map((s) => s.toJS).toList().toJS,
          1.toJS,
          options)
      .toDart;
  try {
    final worker = await signals.run(() => starting);
    return _WorkerSession(worker, signals);
  } catch (_) {
    // If initialization completes late, clean up the abandoned worker.
    unawaited(starting.then<void>((worker) async {
      await _WorkerSession(worker, signals).terminate();
    }, onError: (Object _, StackTrace __) {}));
    rethrow;
  }
}

_WorkerSession? _session;
Future<void> _queue = Future.value();

// One local worker per document; calls cannot overlap. A failed operation
// discards the worker so the next independent scan can start cleanly.
Future<OcrResult> recognizeBrowserText(Uint8List bytes) {
  final result = _queue.then((_) => _recognize(bytes));
  _queue = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
  return result;
}

Future<OcrResult> _recognize(Uint8List bytes) async {
  if (bytes.isEmpty) throw const FormatException('Empty OCR image');
  // Validate encoded bytes before involving the worker. Invalid input must
  // not crash a healthy worker or be mistaken for an empty valid image.
  final bitmap = await web.window
      .createImageBitmap(web.Blob([bytes.toJS].toJS))
      .toDart
      .timeout(_deadline);
  bitmap.close();
  try {
    final session = _session ??= await _createSession();
    final response = await session.recognize(bytes);
    final data = response.getProperty<JSObject>('data'.toJS);
    final text = data.getProperty<JSString>('text'.toJS).toDart;
    final blocks = <OcrBlock>[];
    final raw = data.getProperty<JSArray<JSObject>?>('blocks'.toJS);
    if (raw != null) {
      for (final block in raw.toDart) {
        final bbox = block.getProperty<JSObject>('bbox'.toJS);
        double coordinate(String key) =>
            bbox.getProperty<JSNumber>(key.toJS).toDartDouble;
        blocks.add(OcrBlock(
            block.getProperty<JSString>('text'.toJS).toDart,
            coordinate('x0'),
            coordinate('y0'),
            coordinate('x1'),
            coordinate('y1')));
      }
    }
    return OcrResult(text, blocks);
  } catch (error) {
    final failed = _session;
    _session = null;
    if (failed != null) await failed.terminate();
    if (kDebugMode) debugPrintSynchronously('Local OCR failed: $error');
    rethrow;
  }
}
