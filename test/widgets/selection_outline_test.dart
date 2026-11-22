import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/widgets/selection_outline.dart';

void main() {
  testWidgets('loupe border keeps its pixel thickness during zoom and pan',
      (tester) async {
    final controller = TransformationController();
    addTearDown(controller.dispose);
    final boundaryKey = GlobalKey();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: Center(
                child: SizedBox(
      width: 400,
      height: 360,
      child: RepaintBoundary(
          key: boundaryKey,
          child: SelectionOutline(
            normalized: const Rect.fromLTWH(.48, .48, .04, .04),
            imageSize: const Size(100, 100),
            controller: controller,
          )),
    )))));
    await tester.pumpAndSettle();
    Future<int> strokeRows(int column) async {
      final boundary = boundaryKey.currentContext!.findRenderObject()!
          as RenderRepaintBoundary;
      return (await tester.runAsync(() async {
        final image = await boundary.toImage(pixelRatio: 3);
        try {
          final bytes = await image.toByteData();
          var rows = 0;
          for (var y = 0; y < image.height; y++) {
            if (bytes!.getUint8((y * image.width + column * 3) * 4 + 3) > 16) {
              rows++;
            }
          }
          return rows;
        } finally {
          image.dispose();
        }
      }))!;
    }

    expect(await strokeRows(200), inInclusiveRange(6, 8));
    controller.value = Matrix4.identity()
      ..translateByDouble(-1400, -1260, 0, 1)
      ..scaleByDouble(8, 8, 1, 1);
    await tester.pumpAndSettle();
    expect(await strokeRows(200), inInclusiveRange(6, 8));
    controller.value = controller.value.clone()
      ..setTranslationRaw(-1360, -1260, 0);
    await tester.pumpAndSettle();
    expect(await strokeRows(240), inInclusiveRange(6, 8));
    expect(tester.takeException(), isNull);
  });
}
