import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:web/web.dart' as web;
import 'calibration_calculation.dart';

Future<({double red, double green, double blue, Uint8List thumbnail})>
    measureCalibrationArea({
  required Uint8List source,
  required double left,
  required double top,
  required double width,
  required double height,
  CalibrationCalculation? calculation,
  void Function(String)? onProgress,
}) async {
  calculation?.throwIfCancelled();
  final worker = web.Worker('calibration_worker.js?v=1'.toJS);
  final result = Completer<
      ({double red, double green, double blue, Uint8List thumbnail})>();
  void fail(Object error) {
    if (!result.isCompleted) result.completeError(error);
    worker.terminate();
  }

  final timer = Timer(const Duration(seconds: 30),
      () => fail(TimeoutException('Расчёт области превысил 30 секунд.')));
  calculation
      ?.setCancelHandler(() => fail(const CalibrationCalculationCancelled()));
  worker.onmessage = ((JSObject raw) {
    if (result.isCompleted) return;
    final data = (raw as web.MessageEvent).data as JSObject;
    final type = (data['type'] as JSString).toDart;
    if (type == 'progress') {
      onProgress?.call((data['message'] as JSString).toDart);
    } else if (type == 'error') {
      fail(StateError((data['message'] as JSString).toDart));
    } else if (type == 'result') {
      result.complete((
        red: (data['red'] as JSNumber).toDartDouble,
        green: (data['green'] as JSNumber).toDartDouble,
        blue: (data['blue'] as JSNumber).toDartDouble,
        thumbnail: (data['thumbnail'] as JSArrayBuffer).toDart.asUint8List()
      ));
    }
  }).toJS;
  worker.onerror = ((JSObject raw) =>
      fail(StateError('Не удалось запустить обработку области.'))).toJS;
  try {
    if (!result.isCompleted) {
      final task = JSObject();
      task['source'] = source.toJS;
      task['left'] = left.toJS;
      task['top'] = top.toJS;
      task['width'] = width.toJS;
      task['height'] = height.toJS;
      worker.postMessage(task);
    }
    return await result.future;
  } finally {
    timer.cancel();
    worker.terminate();
    calculation?.setCancelHandler(null);
  }
}
