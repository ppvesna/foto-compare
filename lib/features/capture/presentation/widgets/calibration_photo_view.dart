import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart' show kPrimaryButton;

import '../../infrastructure/calibration_photo.dart';
import '../../../../widgets/selection_outline.dart';

/// Selection is a separate overlay above the zoomable canvas. The image only
/// receives drag gestures in Move mode, so selection can never pan the image.
class CalibrationPhotoView extends StatefulWidget {
  final CalibrationPhoto photo;
  final Rect? selection;
  final ValueChanged<Rect?> onSelectionChanged;

  const CalibrationPhotoView(
      {super.key,
      required this.photo,
      required this.selection,
      required this.onSelectionChanged});

  @override
  State<CalibrationPhotoView> createState() => _CalibrationPhotoViewState();
}

class _CalibrationPhotoViewState extends State<CalibrationPhotoView> {
  final _transform = TransformationController();
  bool _moving = false;
  Offset? _start;
  int? _selectionPointer;
  Size _viewport = Size.zero;

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant CalibrationPhotoView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.photo != widget.photo) {
      _transform.value = Matrix4.identity();
      _moving = false;
      _start = null;
    }
  }

  void _zoom(double factor) {
    final scale =
        (_transform.value.getMaxScaleOnAxis() * factor).clamp(1.0, 8.0);
    if (scale <= 1) {
      _transform.value = Matrix4.identity();
    } else {
      final center = _viewport.center(Offset.zero);
      final scene = _transform.toScene(center);
      _transform.value = Matrix4.identity()
        ..translateByDouble(
            center.dx - scene.dx * scale, center.dy - scene.dy * scale, 0, 1)
        ..scaleByDouble(scale, scale, 1, 1);
    }
    setState(() {});
  }

  Offset _imagePoint(Offset local, Rect imageRect) {
    final scene = _transform.toScene(local);
    return Offset(
        ((scene.dx - imageRect.left) / imageRect.width * widget.photo.width)
            .clamp(0, widget.photo.width - 1)
            .toDouble(),
        ((scene.dy - imageRect.top) / imageRect.height * widget.photo.height)
            .clamp(0, widget.photo.height - 1)
            .toDouble());
  }

  void _down(Offset local, Rect imageRect) {
    if (!imageRect.contains(_transform.toScene(local))) {
      _start = null;
      return;
    }
    _start = _imagePoint(local, imageRect);
    widget.onSelectionChanged(null);
  }

  void _update(Offset local, Rect imageRect) {
    final start = _start;
    if (start == null) return;
    final end = _imagePoint(local, imageRect);
    final dx = end.dx - start.dx, dy = end.dy - start.dy;
    final availableX = dx < 0 ? start.dx : widget.photo.width - start.dx;
    final availableY = dy < 0 ? start.dy : widget.photo.height - start.dy;
    final side = math.max(
        1.0,
        math.min(
            math.max(dx.abs(), dy.abs()), math.min(availableX, availableY)));
    widget.onSelectionChanged(Rect.fromLTWH(dx < 0 ? start.dx - side : start.dx,
        dy < 0 ? start.dy - side : start.dy, side, side));
  }

  @override
  Widget build(BuildContext context) =>
      Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SegmentedButton<bool>(
                segments: const [
                  ButtonSegment(
                      value: false,
                      icon: Icon(Icons.crop),
                      label: Text('Выделение')),
                  ButtonSegment(
                      value: true,
                      icon: Icon(Icons.pan_tool_outlined),
                      label: Text('Перемещение'))
                ],
                selected: {_moving},
                onSelectionChanged: (values) => setState(() {
                  _moving = values.single;
                  _start = null;
                }),
              ),
              IconButton(
                  key: const ValueKey('calibration-zoom-out'),
                  tooltip: 'Уменьшить фото',
                  onPressed: () => _zoom(1 / 1.5),
                  icon: const Icon(Icons.zoom_out)),
              Text('${(_transform.value.getMaxScaleOnAxis() * 100).round()}%',
                  key: const ValueKey('calibration-zoom-label')),
              IconButton(
                  key: const ValueKey('calibration-zoom-in'),
                  tooltip: 'Увеличить фото',
                  onPressed: () => _zoom(1.5),
                  icon: const Icon(Icons.zoom_in)),
              IconButton(
                  tooltip: 'Показать фото целиком',
                  onPressed: () {
                    _transform.value = Matrix4.identity();
                    setState(() {});
                  },
                  icon: const Icon(Icons.fit_screen)),
            ]),
        const SizedBox(height: 8),
        SizedBox(
            height: 360,
            child: LayoutBuilder(builder: (context, constraints) {
              _viewport = constraints.biggest;
              final fitted = applyBoxFit(
                      BoxFit.contain,
                      Size(widget.photo.width.toDouble(),
                          widget.photo.height.toDouble()),
                      _viewport)
                  .destination;
              final imageRect =
                  Alignment.center.inscribe(fitted, Offset.zero & _viewport);
              return ClipRect(
                  child: Stack(fit: StackFit.expand, children: [
                InteractiveViewer(
                  transformationController: _transform,
                  minScale: 1,
                  maxScale: 8,
                  boundaryMargin: const EdgeInsets.all(500),
                  onInteractionUpdate: (_) => setState(() {}),
                  child: SizedBox(
                      width: _viewport.width,
                      height: _viewport.height,
                      child: Stack(children: [
                        Positioned.fromRect(
                            rect: imageRect,
                            child: Stack(fit: StackFit.expand, children: [
                              RawImage(
                                  key: const ValueKey(
                                      'calibration-preview-image'),
                                  image: widget.photo.image,
                                  fit: BoxFit.fill),
                            ])),
                      ])),
                ),
                if (widget.selection != null)
                  Positioned.fill(
                      key: const ValueKey('calibration-outline-position'),
                      child: IgnorePointer(
                          child: RepaintBoundary(
                        key: const ValueKey('calibration-selection-layer'),
                        child: SelectionOutline(
                          key: const ValueKey('calibration-square-overlay'),
                          normalized: Rect.fromLTRB(
                            widget.selection!.left / widget.photo.width,
                            widget.selection!.top / widget.photo.height,
                            widget.selection!.right / widget.photo.width,
                            widget.selection!.bottom / widget.photo.height,
                          ),
                          imageSize: Size(widget.photo.width.toDouble(),
                              widget.photo.height.toDouble()),
                          controller: _transform,
                          color: Colors.white,
                          strokeWidth: 2,
                        ),
                      ))),
                if (!_moving)
                  Positioned.fill(
                      key: const ValueKey('calibration-input-position'),
                      child: MouseRegion(
                          cursor: SystemMouseCursors.precise,
                          child: Listener(
                            key: const ValueKey('calibration-target-viewport'),
                            behavior: HitTestBehavior.opaque,
                            onPointerDown: (event) {
                              if (_selectionPointer != null ||
                                  (event.buttons & kPrimaryButton) == 0) {
                                return;
                              }
                              _selectionPointer = event.pointer;
                              _down(event.localPosition, imageRect);
                            },
                            onPointerMove: (event) {
                              if (event.pointer == _selectionPointer) {
                                _update(event.localPosition, imageRect);
                              }
                            },
                            onPointerUp: (event) {
                              if (event.pointer != _selectionPointer) return;
                              // Mouse/trackpad motion may be coalesced before release.
                              // Always include the final pointer position in the area.
                              _update(event.localPosition, imageRect);
                              _selectionPointer = null;
                              _start = null;
                            },
                            onPointerCancel: (event) {
                              if (event.pointer == _selectionPointer) {
                                _selectionPointer = null;
                                _start = null;
                              }
                            },
                            child: GestureDetector(
                              behavior: HitTestBehavior.opaque,
                              // Claim drags so the surrounding settings list stays put.
                              // Geometry is driven only by raw pointer positions above.
                              onHorizontalDragUpdate: (_) {},
                              onVerticalDragUpdate: (_) {},
                            ),
                          ))),
              ]));
            })),
        const SizedBox(height: 8),
        Text(_moving
            ? 'Переместите увеличенное фото, затем включите «Выделение».'
            : 'Протяните квадрат по фото. Увеличение доступно кнопками − и +.'),
      ]);
}
