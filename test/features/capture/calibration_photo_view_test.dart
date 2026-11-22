import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:photo_compare/features/capture/infrastructure/calibration_photo.dart';
import 'package:photo_compare/features/capture/presentation/widgets/calibration_photo_view.dart';

void main() {
  testWidgets(
      'zoom and move preserve photo coordinates and selection never pans',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final source = img.Image(width: 100, height: 100);
    img.fill(source, color: img.ColorRgb8(200, 30, 200));
    final photo = await tester.runAsync(() =>
        CalibrationPhoto.decode(Uint8List.fromList(img.encodePng(source))));
    addTearDown(photo!.dispose);
    Rect? selected;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
      width: 400,
      child: StatefulBuilder(
          builder: (context, update) => CalibrationPhotoView(
                photo: photo,
                selection: selected,
                onSelectionChanged: (value) => update(() => selected = value),
              )),
    )))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('calibration-zoom-in')));
    await tester.pumpAndSettle();
    expect(find.text('150%'), findsOneWidget);
    final viewer = find.byType(InteractiveViewer);
    final controller =
        tester.widget<InteractiveViewer>(viewer).transformationController!;
    final matrixBefore = controller.value.clone();
    final viewport = find.byKey(const ValueKey('calibration-target-viewport'));
    final origin = tester.getTopLeft(viewport);
    await tester.dragFrom(origin + const Offset(200, 180), const Offset(54, 54),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(selected!.left, closeTo(50, .1));
    expect(selected!.top, closeTo(50, .1));
    expect(selected!.width, closeTo(10, .1));
    expect(controller.value, matrixBefore);
    expect(
        find.ancestor(
            of: find.byKey(const ValueKey('calibration-square-overlay')),
            matching: viewer),
        findsNothing);
    // A release can carry a position newer than the last delivered move event.
    await tester.sendEventToBinding(PointerDownEvent(
        pointer: 99,
        kind: PointerDeviceKind.mouse,
        position: origin + const Offset(200, 180),
        buttons: kPrimaryButton));
    await tester.pump();
    await tester.sendEventToBinding(PointerMoveEvent(
        pointer: 99,
        kind: PointerDeviceKind.mouse,
        position: origin + const Offset(220, 200),
        delta: const Offset(20, 20),
        buttons: kPrimaryButton));
    await tester.pump();
    await tester.sendEventToBinding(PointerUpEvent(
        pointer: 99,
        kind: PointerDeviceKind.mouse,
        position: origin + const Offset(254, 234)));
    await tester.pumpAndSettle();
    expect(selected!.left, closeTo(50, .1));
    expect(selected!.width, closeTo(10, .1));
    await tester.tap(find.text('Перемещение'));
    await tester.pumpAndSettle();
    await tester.drag(viewer, const Offset(40, 0),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(controller.value, isNot(matrixBefore));
    expect(selected!.width, closeTo(10, .1));
    await tester.tap(find.text('Выделение'));
    await tester.pumpAndSettle();
    // Panning moved the same source point 40 screen pixels to the right.
    await tester.dragFrom(origin + const Offset(240, 180), const Offset(54, 54),
        kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(selected!.left, closeTo(50, .1));
    expect(selected!.top, closeTo(50, .1));
    expect(selected!.width, closeTo(10, .1));
    expect(tester.takeException(), isNull);
  });
  testWidgets('selection line stays thin at 100 percent and maximum zoom',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final image = img.Image(width: 600, height: 400);
    final photo = await tester.runAsync(() =>
        CalibrationPhoto.decode(Uint8List.fromList(img.encodePng(image))));
    addTearDown(photo!.dispose);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
      width: 400,
      child: CalibrationPhotoView(
          photo: photo,
          selection: const Rect.fromLTWH(280, 180, 40, 40),
          onSelectionChanged: (_) {}),
    )))));
    await tester.pumpAndSettle();
    Future<int> borderPixelRows() async {
      final boundary = tester.renderObject<RenderRepaintBoundary>(
          find.byKey(const ValueKey('calibration-selection-layer')));
      return (await tester.runAsync(() async {
        final snapshot = await boundary.toImage(pixelRatio: 1);
        try {
          final data = await snapshot.toByteData();
          var rows = 0;
          for (var y = 0; y < snapshot.height; y++) {
            if (data!.getUint8(
                    (y * snapshot.width + snapshot.width ~/ 2) * 4 + 3) >
                16) {
              rows++;
            }
          }
          return rows;
        } finally {
          snapshot.dispose();
        }
      }))!;
    }

    expect(await borderPixelRows(), inInclusiveRange(4, 6));
    for (var i = 0; i < 6; i++) {
      await tester.tap(find.byKey(const ValueKey('calibration-zoom-in')));
      await tester.pumpAndSettle();
    }
    expect(find.text('800%'), findsOneWidget);
    expect(await borderPixelRows(), inInclusiveRange(4, 6));
    expect(tester.takeException(), isNull);
  });
}
