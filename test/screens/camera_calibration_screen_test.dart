import 'dart:io';
import 'dart:ui' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/capture/capture.dart';
import 'package:photo_compare/screens/camera_calibration_screen.dart';
import 'package:photo_compare/widgets/selection_outline.dart';
import 'package:shared_preferences/shared_preferences.dart';

const screen = MaterialApp(
    home: CameraCalibrationScreen(
  captureSettings: CameraCaptureSettings.defaults,
  cameraName: 'Стационарная установка',
  resolution: '3840 x 2160',
));

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('profiles open before editor and incomplete profile cannot save',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(screen);
    await tester.pumpAndSettle();
    expect(find.text('Профили камер'), findsOneWidget);
    expect(find.text('Загрузить фото'), findsNothing);
    await tester.tap(find.text('Создать профиль'));
    await tester.pumpAndSettle();
    for (final field in ['C', 'M', 'Y', 'K', 'Подложка']) {
      expect(find.widgetWithText(ChoiceChip, field), findsNothing);
    }
    await tester.enterText(find.widgetWithText(TextField, 'Название профиля'),
        'Рабочее место Пети');
    final save = find.byKey(const ValueKey('save-camera-profile'));
    await tester.ensureVisible(save);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(await CameraCalibrationProfileService.loadAll(), isEmpty);
    expect(
        find.descendant(
            of: find.byType(SnackBar),
            matching: find.textContaining('Добавьте замеры')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('invalid photo and picker cancellation leave upload usable',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = await tester.runAsync(
        () => Directory.systemTemp.createTemp('bad-calibration-photo'));
    addTearDown(
        () => tester.runAsync(() => directory!.delete(recursive: true)));
    final file = File('${directory!.path}/invalid.png');
    await tester.runAsync(() => file.writeAsBytes([1, 2, 3]));
    var calls = 0;
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (_) async {
      calls++;
      return calls == 1 ? file.path : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(screen);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Создать профиль'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 2; i++) {
      await tester.runAsync(() async {
        await tester.tap(find.text('Загрузить фото'));
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('calibration-photo-loading')),
          findsNothing);
    }
    expect(calls, 2);
    expect(find.text('Параметры спектрофотометра'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('CMYK densities with paper Lab save and activate a profile',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 1500));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final directory = await tester
        .runAsync(() => Directory.systemTemp.createTemp('calibration-test'));
    addTearDown(
        () => tester.runAsync(() => directory!.delete(recursive: true)));
    final photo = File('${directory!.path}/cmyk.png');
    final image = img.Image(width: 500, height: 100);
    final colors = [
      [30, 200, 200],
      [200, 30, 200],
      [200, 200, 30],
      [30, 30, 30],
      [245, 245, 245]
    ];
    for (var y = 0; y < 100; y++) {
      for (var x = 0; x < 500; x++) {
        final c = colors[x ~/ 100];
        image.setPixelRgb(x, y, c[0], c[1], c[2]);
      }
    }
    await tester.runAsync(() => photo.writeAsBytes(img.encodePng(image)));
    const channel = MethodChannel('plugins.flutter.io/image_picker');
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => photo.path);
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null));
    await tester.pumpWidget(screen);
    await tester.pumpAndSettle();
    Future<void> createProfile(String profileName) async {
      await tester.tap(find.text('Создать профиль'));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.widgetWithText(TextField, 'Название профиля'), profileName);
      expect(find.text('Параметры спектрофотометра'), findsNothing);
      final upload = find.text('Загрузить фото');
      await tester.ensureVisible(upload);
      await tester.runAsync(() async {
        await tester.tap(upload);
        await Future<void>.delayed(const Duration(milliseconds: 100));
      });
      await tester.pumpAndSettle();
      expect(find.text('Параметры спектрофотометра'), findsOneWidget);
      await tester.ensureVisible(find.text('Параметры спектрофотометра'));
      await tester.tap(find.text('Параметры спектрофотометра'));
      await tester.pumpAndSettle();
      final reference = find.widgetWithText(
          DropdownButtonFormField<String>, 'Отсчёт плотности');
      await tester.ensureVisible(reference);
      await tester.tap(reference);
      await tester.pumpAndSettle();
      await tester.tap(find.text('По бумаге').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Параметры спектрофотометра'));
      await tester.tap(find.text('Параметры спектрофотометра'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 5; i++) {
        final field = CameraCalibrationProfile.requiredFields[i];
        if (i > 0) {
          final next = find.byKey(const ValueKey('calibration-next-color'));
          await tester.ensureVisible(next);
          await tester.tap(next);
          await tester.pumpAndSettle();
        }
        final viewport =
            find.byKey(const ValueKey('calibration-target-viewport'));
        await tester.ensureVisible(viewport);
        final photoImage =
            find.byKey(const ValueKey('calibration-preview-image'));
        final size = tester.getSize(photoImage);
        final imagePosition = tester.getTopLeft(viewport);
        await tester.dragFrom(
          tester.getTopLeft(photoImage) +
              Offset(size.width * (i * 100 + 40) / 500, size.height * .4),
          Offset(size.width * 20 / 500, size.height * .2),
          kind: i.isEven ? PointerDeviceKind.mouse : PointerDeviceKind.touch,
        );
        await tester.pumpAndSettle();
        expect(tester.getTopLeft(viewport), imagePosition);
        expect(find.byKey(const ValueKey('calibration-square-overlay')),
            findsOneWidget);
        expect(find.byType(SelectionOutline), findsOneWidget);
        expect(find.byType(InteractiveViewer), findsOneWidget);
        final confirm = find.text('Сохранить область');
        await tester.ensureVisible(confirm);
        await tester.tap(confirm);
        await tester.pumpAndSettle();
        final colorSelect =
            find.byKey(const ValueKey('calibration-reading-color'));
        await tester.tap(colorSelect);
        await tester.pumpAndSettle();
        await tester.tap(find.text(field).last);
        await tester.pumpAndSettle();
        if (i < 4) {
          await tester.enterText(
              find.widgetWithText(TextField, 'Плотность $field'), '1,5');
        } else {
          await tester.enterText(find.widgetWithText(TextField, 'L*'), '96');
          await tester.enterText(find.widgetWithText(TextField, 'a*'), '0');
          await tester.enterText(find.widgetWithText(TextField, 'b*'), '-2');
        }
        expect(find.text('Показания цвета'), findsOneWidget);
        expect(find.byKey(const ValueKey('calibration-paper-reference')),
            findsNothing);
        if (i == 0) {
          await tester.tap(find.text('Рассчитать и сохранить замер'));
          await tester.pump();
          expect(find.text('Отменить расчёт'), findsOneWidget);
          await tester.tap(find.text('Отменить расчёт'));
          await tester.pumpAndSettle();
          expect(find.text('Расчёт отменён. Показания сохранены в форме.'),
              findsOneWidget);
          expect(
              tester
                  .widget<TextField>(
                      find.widgetWithText(TextField, 'Плотность C'))
                  .controller!
                  .text,
              '1,5');
          await tester.runAsync(
              () => Future<void>.delayed(const Duration(milliseconds: 100)));
        }
        expect(find.textContaining('RGB камеры'), findsNothing);
        await tester.runAsync(() async {
          await tester.tap(find.text('Рассчитать и сохранить замер'));
          await Future<void>.delayed(const Duration(milliseconds: 200));
        });
        await tester.pumpAndSettle();
      }
      final save = find.byKey(const ValueKey('save-camera-profile'));
      await tester.ensureVisible(save);
      await tester.tap(save);
      await tester.pumpAndSettle();
    }

    await createProfile('Плотности стенда');
    final profile = await CameraCalibrationProfileService.loadActive();
    expect(profile?.name, 'Плотности стенда');
    expect(profile?.patches, hasLength(5));
    expect(profile?.enabled, isTrue);
    expect(profile?.model?.hasLab, isFalse);
    expect(profile?.patchFor('Подложка')?.labL, 96);
    expect(profile?.spectrophotometer?.densityReference, 'По бумаге');
    expect(
        profile?.model?.densityForRgb(30, 200, 200)?.c, closeTo(1.5, 0.00001));
    expect(profile?.patchFor('C')?.photoName, 'cmyk.png');
    expect(profile?.patchFor('C')?.sampleX, closeTo(50, 2));
    expect(profile?.patchFor('C')?.sampleSize, closeTo(20, 2));
    expect(profile?.patchFor('C')?.sampleLeft, closeTo(40, 2));
    expect(profile?.patchFor('C')?.samplePreviewPng, isNotEmpty);
    expect(find.byType(Slider), findsNothing);
    expect(profile?.spectrophotometer?.illuminant, isEmpty);
    expect(find.text('Текущий профиль'), findsOneWidget);
    await createProfile('Второй стенд');
    final profiles = await CameraCalibrationProfileService.loadAll();
    expect(profiles, hasLength(2));
    expect(profiles.map((p) => p.name).toSet(),
        {'Плотности стенда', 'Второй стенд'});
    expect(profiles.map((p) => p.id).toSet(), hasLength(2));
    await tester.tap(find.text('Создать профиль'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('camera-all-profiles')));
    await tester.pumpAndSettle();
    expect(find.text('Второй стенд'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
