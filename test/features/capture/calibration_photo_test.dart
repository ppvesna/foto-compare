import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:photo_compare/features/capture/infrastructure/calibration_photo.dart';
import 'package:photo_compare/features/capture/infrastructure/calibration_calculation.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native decoder preserves RGB of an opaque photo region', () async {
    final source = img.Image(width: 100, height: 60);
    img.fill(source, color: img.ColorRgb8(35, 145, 210));
    final photo = await CalibrationPhoto.decode(
        Uint8List.fromList(img.encodePng(source)));
    addTearDown(photo.dispose);
    expect(photo.width, 100);
    expect(photo.height, 60);
    final rgb = await photo.averageSquare(0, 0, 10);
    expect([rgb.red, rgb.green, rgb.blue], [35, 145, 210]);
    expect(img.decodePng(rgb.thumbnail)?.width, 96);
  });

  test('large camera photo has a bounded decoded size', () async {
    final source = img.Image(width: 8192, height: 16);
    img.fill(source, color: img.ColorRgb8(120, 60, 200));
    final photo = await CalibrationPhoto.decode(
        Uint8List.fromList(img.encodePng(source)));
    addTearDown(photo.dispose);
    expect(photo.originalWidth, 8192);
    expect(photo.originalHeight, 16);
    expect(photo.width, 1600);
    expect(photo.height, 3);
    final rgb = await photo.averageSquare(0, 0, 2);
    expect([rgb.red, rgb.green, rgb.blue], [120, 60, 200]);
  });

  test('square averages all its pixels and excludes pixels outside it',
      () async {
    final source = img.Image(width: 12, height: 12);
    img.fill(source, color: img.ColorRgb8(255, 255, 255));
    for (var y = 2; y < 10; y++) {
      for (var x = 2; x < 10; x++) {
        source.setPixelRgb(x, y, x < 6 ? 20 : 100, 60, 140);
      }
    }
    final photo = await CalibrationPhoto.decode(
        Uint8List.fromList(img.encodePng(source)));
    addTearDown(photo.dispose);
    final rgb = await photo.averageSquare(2, 2, 8);
    expect(rgb.red, 60);
    expect(rgb.green, 60);
    expect(rgb.blue, 140);
  });

  test('cancelled measurement releases control without reading pixels',
      () async {
    final image = img.Image(width: 20, height: 20);
    final photo =
        await CalibrationPhoto.decode(Uint8List.fromList(img.encodePng(image)));
    addTearDown(photo.dispose);
    final calculation = CalibrationCalculation()..cancel();
    await expectLater(photo.averageSquare(0, 0, 10, calculation: calculation),
        throwsA(isA<CalibrationCalculationCancelled>()));
  });

  test('invalid file fails instead of producing a calibration image', () async {
    await expectLater(CalibrationPhoto.decode(Uint8List.fromList([1, 2, 3])),
        throwsA(anything));
  });
}
