import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'calibration_calculation.dart';
import 'calibration_worker_stub.dart'
    if (dart.library.js_interop) 'calibration_worker_web.dart' as worker;

/// Opening a photo only decodes a display preview. Pixel readback and averaging
/// are deferred until the operator submits the instrument readings.
class CalibrationPhoto {
  final ui.Image image;
  final Uint8List _source;
  final int originalWidth;
  final int originalHeight;
  ui.Image? _measurementImage;

  CalibrationPhoto._(
      this.image, this._source, this.originalWidth, this.originalHeight);
  int get width => image.width;
  int get height => image.height;

  static Future<({ui.Image image, int width, int height})> _decode(
      Uint8List bytes, int maxEdge) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.Codec? codec;
    var originalWidth = 0;
    var originalHeight = 0;
    try {
      // ImageDescriptor.width/height are unsupported for encoded images on
      // Flutter Web. This callback obtains dimensions through the supported API.
      // instantiateImageCodecWithSize owns and disposes the input buffer.
      codec = await ui.instantiateImageCodecWithSize(buffer,
          getTargetSize: (width, height) {
        originalWidth = width;
        originalHeight = height;
        final scale = math.min(1.0, maxEdge / math.max(width, height));
        return ui.TargetImageSize(
            width: math.max(1, (width * scale).round()),
            height: math.max(1, (height * scale).round()));
      });
      return (
        image: (await codec.getNextFrame()).image,
        width: originalWidth,
        height: originalHeight
      );
    } finally {
      codec?.dispose();
    }
  }

  static Future<CalibrationPhoto> decode(Uint8List bytes) async {
    final preview = await _decode(bytes, 1600);
    return CalibrationPhoto._(
        preview.image, bytes, preview.width, preview.height);
  }

  Future<({double red, double green, double blue, Uint8List thumbnail})>
      averageSquare(int left, int top, int side,
          {CalibrationCalculation? calculation,
          void Function(String)? onProgress}) async {
    if (left < 0 ||
        top < 0 ||
        side < 1 ||
        left + side > width ||
        top + side > height) {
      throw ArgumentError('Square lies outside the photo');
    }
    calculation?.throwIfCancelled();
    if (kIsWeb) {
      return worker.measureCalibrationArea(
          source: _source,
          left: left / width,
          top: top / height,
          width: side / width,
          height: side / height,
          calculation: calculation,
          onProgress: onProgress);
    }
    onProgress?.call('Открываю фото для замера…');
    _measurementImage ??= (await _decode(_source, 4096)).image;
    calculation?.throwIfCancelled();
    onProgress?.call('Измеряю выбранную область…');
    final source = _measurementImage!;
    final region = ui.Rect.fromLTWH(
        left / width * source.width,
        top / height * source.height,
        side / width * source.width,
        side / height * source.height);
    final sampleWidth = math.max(1, region.width.round());
    final sampleHeight = math.max(1, region.height.round());
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
        source,
        region,
        ui.Rect.fromLTWH(0, 0, sampleWidth.toDouble(), sampleHeight.toDouble()),
        ui.Paint());
    final picture = recorder.endRecording();
    ui.Image? crop;
    ui.Image? thumbnailImage;
    try {
      crop = await picture.toImage(sampleWidth, sampleHeight);
      final data =
          await crop.toByteData(format: ui.ImageByteFormat.rawStraightRgba);
      if (data == null) throw const FormatException('Image pixels unavailable');
      calculation?.throwIfCancelled();
      final rgba =
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      var red = 0.0, green = 0.0, blue = 0.0;
      var count = 0;
      for (var row = 0; row < sampleHeight; row++) {
        if (row % 64 == 0) {
          await Future<void>.delayed(Duration.zero);
          calculation?.throwIfCancelled();
        }
        for (var x = 0; x < sampleWidth; x++) {
          final offset = (row * sampleWidth + x) * 4;
          if (rgba[offset + 3] < 250) continue;
          red += rgba[offset];
          green += rgba[offset + 1];
          blue += rgba[offset + 2];
          count++;
        }
      }
      if (count == 0) throw const FormatException('No opaque pixels');
      calculation?.throwIfCancelled();
      onProgress?.call('Сохраняю фрагмент…');
      final thumbRecorder = ui.PictureRecorder();
      ui.Canvas(thumbRecorder).drawImageRect(
          crop,
          ui.Rect.fromLTWH(
              0, 0, sampleWidth.toDouble(), sampleHeight.toDouble()),
          const ui.Rect.fromLTWH(0, 0, 96, 96),
          ui.Paint());
      final thumbPicture = thumbRecorder.endRecording();
      try {
        thumbnailImage = await thumbPicture.toImage(96, 96);
      } finally {
        thumbPicture.dispose();
      }
      final png =
          await thumbnailImage.toByteData(format: ui.ImageByteFormat.png);
      if (png == null) throw const FormatException('Thumbnail unavailable');
      return (
        red: red / count,
        green: green / count,
        blue: blue / count,
        thumbnail: png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes)
      );
    } finally {
      picture.dispose();
      crop?.dispose();
      thumbnailImage?.dispose();
    }
  }

  void dispose() {
    image.dispose();
    _measurementImage?.dispose();
  }
}
