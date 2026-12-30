import 'dart:ui' show Offset;
import 'dart:typed_data';

typedef BrowserBarcode = ({
  String value,
  String format,
  int widthPx,
  int heightPx,
  List<Offset> corners,
});

bool get isBrowserBarcodeAvailable => false;

Future<List<String>> browserBarcodeFormats() async => const [];

Future<List<BrowserBarcode>> scanBrowserBarcodes(Uint8List bytes) async =>
    const [];
