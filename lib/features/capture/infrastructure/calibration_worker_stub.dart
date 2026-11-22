import 'dart:typed_data';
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
}) =>
        throw UnsupportedError('Calibration worker requires a browser');
