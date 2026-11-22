import 'package:flutter/material.dart';

/// A selection border in viewport coordinates. Place this beside the viewer,
/// rather than inside its transformed child, to keep a visible one-logical-pixel stroke at every zoom level.
class SelectionOutline extends StatelessWidget {
  final Rect normalized;
  final Size imageSize;
  final TransformationController controller;
  final Color color;
  final double strokeWidth;

  const SelectionOutline({
    super.key,
    required this.normalized,
    required this.imageSize,
    required this.controller,
    this.color = const Color(0xFF128C90),
    this.strokeWidth = 1,
  });

  @override
  Widget build(BuildContext context) => IgnorePointer(
        child: AnimatedBuilder(
          animation: controller,
          builder: (context, _) => CustomPaint(
            painter: _OutlinePainter(normalized, imageSize,
                controller.value.clone(), color, strokeWidth),
          ),
        ),
      );
}

class _OutlinePainter extends CustomPainter {
  final Rect normalized;
  final Size imageSize;
  final Matrix4 transform;
  final Color color;
  final double strokeWidth;

  const _OutlinePainter(this.normalized, this.imageSize, this.transform,
      this.color, this.strokeWidth);

  @override
  void paint(Canvas canvas, Size size) {
    if (imageSize.isEmpty || size.isEmpty || normalized.isEmpty) return;
    final fitted = applyBoxFit(BoxFit.contain, imageSize, size).destination;
    final imageRect = Alignment.center.inscribe(fitted, Offset.zero & size);
    final sceneRect = Rect.fromLTRB(
      imageRect.left + normalized.left * imageRect.width,
      imageRect.top + normalized.top * imageRect.height,
      imageRect.left + normalized.right * imageRect.width,
      imageRect.top + normalized.bottom * imageRect.height,
    );
    final rect = MatrixUtils.transformRect(transform, sceneRect);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(2)),
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = strokeWidth,
    );
  }

  @override
  bool shouldRepaint(covariant _OutlinePainter old) =>
      old.normalized != normalized ||
      old.imageSize != imageSize ||
      old.transform != transform ||
      old.color != color ||
      old.strokeWidth != strokeWidth;
}
