import 'dart:js_interop';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:web/web.dart' as web;

/// Local browser PDF viewer, not a color-managed renderer.
class PdfSourceView extends StatefulWidget {
  final Uint8List bytes;
  const PdfSourceView({super.key, required this.bytes});

  @override
  State<PdfSourceView> createState() => _PdfSourceViewState();
}

class _PdfSourceViewState extends State<PdfSourceView> {
  String? _objectUrl;
  String get _url => _objectUrl ??= web.URL.createObjectURL(web.Blob(
        [widget.bytes.toJS].toJS,
        web.BlobPropertyBag(type: 'application/pdf'),
      ));

  @override
  void dispose() {
    final url = _objectUrl;
    if (url != null) web.URL.revokeObjectURL(url);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!web.window.navigator.pdfViewerEnabled) {
      return const Center(
        child: Text('Встроенный PDF-просмотрщик браузера недоступен.',
            textAlign: TextAlign.center),
      );
    }
    return HtmlElementView.fromTagName(
      tagName: 'iframe',
      onElementCreated: (element) {
        final frame = element as web.HTMLIFrameElement;
        frame.title = 'Исходный PDF';
        frame.style.border = '0';
        frame.style.width = '100%';
        frame.style.height = '100%';
        frame.src = _url;
      },
    );
  }
}
