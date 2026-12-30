import 'dart:ui' show Offset;
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import '../features/protocols/domain/check_protocol.dart';
import 'package:google_mlkit_barcode_scanning/google_mlkit_barcode_scanning.dart';
import 'package:path_provider/path_provider.dart';
import 'barcode_web_stub.dart' if (dart.library.js_interop) 'barcode_web.dart'
    as browser;

class _FormatSpec {
  final double nominalWidthMm;
  final double minPct;
  final double maxPct;
  const _FormatSpec(this.nominalWidthMm, this.minPct, this.maxPct);
}

const _specs = {
  'EAN-13': _FormatSpec(37.29, 80, 200),
  'EAN-8': _FormatSpec(26.73, 80, 200),
  'UPC-A': _FormatSpec(37.29, 80, 200),
  'UPC-E': _FormatSpec(22.11, 80, 200),
  'Code 128': _FormatSpec(30.00, 80, 200),
  'Code 39': _FormatSpec(30.00, 75, 200),
  'Code 93': _FormatSpec(25.00, 75, 200),
  'ITF': _FormatSpec(32.00, 62, 200),
  'Codabar': _FormatSpec(28.00, 80, 200),
  'QR Code': _FormatSpec(10.00, 80, 400),
  'DataMatrix': _FormatSpec(8.00, 80, 400),
  'PDF417': _FormatSpec(28.00, 75, 200),
  'Aztec': _FormatSpec(8.00, 80, 400),
};

const _dpi300px = 11.811;

class BarcodeResult {
  final String value;
  final String displayFormat;
  final int widthPx;
  final int heightPx;
  final List<Offset> corners;
  final double scalePct;
  final double minPct;
  final double maxPct;

  const BarcodeResult({
    required this.value,
    required this.displayFormat,
    required this.widthPx,
    required this.heightPx,
    this.corners = const [],
    required this.scalePct,
    required this.minPct,
    required this.maxPct,
  });

  String get scaleVerdict {
    if (scalePct <= 0) return 'масштаб не определён';
    if (scalePct < minPct) return 'мелкий — трудно сканировать';
    if (scalePct > maxPct) return 'слишком крупный';
    if (scalePct < minPct + 10) return 'на пределе минимума';
    return 'норма';
  }

  int get verdictColor {
    if (scalePct <= 0) return 0xFF808080;
    if (scalePct < minPct) return 0xFFC82020;
    if (scalePct < minPct + 10) return 0xFFC8A020;
    if (scalePct > maxPct) return 0xFFC8A020;
    return 0xFF3A8C2F;
  }
}

class BarcodeService {
  // ML Kit on Android/iOS; local ZXing-WASM reader in browsers.
  static bool get isAvailable => kIsWeb
      ? browser.isBrowserBarcodeAvailable
      : defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS;

  static const notChecked = CheckProtocolStage(
    name: 'Штрихкоды / QR',
    status: 'Не проверено',
    metric: 'нет данных',
    comment: 'Проверка штрихкодов ещё не выполнена.',
  );

  static CheckProtocolStage _stage(
          String status, String metric, String comment) =>
      CheckProtocolStage(
        name: notChecked.name,
        status: status,
        metric: metric,
        comment: comment,
      );

  static Future<CheckProtocolStage> check(
    Uint8List reference,
    Uint8List sample, {
    required bool enabled,
    required bool allowed,
    required bool compareValues,
    void Function(bool isReference, List<BarcodeResult> codes)? onScan,
  }) async {
    if (!enabled) {
      return _stage('Отключено', 'не проверялись',
          'Проверка штрихкодов отключена в настройках.');
    }
    if (!allowed) {
      return _stage(
          'Недоступно', 'не проверялись', 'Этап не входит в текущий план.');
    }
    if (!isAvailable ||
        (kIsWeb && (await browser.browserBarcodeFormats()).isEmpty)) {
      return _stage('Недоступно', 'не проверялись',
          'Распознавание штрихкодов недоступно на этой платформе.');
    }
    try {
      // Scan separately: scanImage uses a timestamp-based temporary filename.
      final refCodes = await scanImage(reference);
      onScan?.call(true, refCodes);
      final sampleCodes = await scanImage(sample);
      onScan?.call(false, sampleCodes);
      return evaluate(refCodes, sampleCodes, compareValues: compareValues);
    } catch (_) {
      return _stage('Не проверено', 'ошибка распознавания',
          'Не удалось выполнить распознавание штрихкодов.');
    }
  }

  static CheckProtocolStage evaluate(
    List<BarcodeResult> reference,
    List<BarcodeResult> sample, {
    required bool compareValues,
  }) {
    final refValues = reference.map((code) => code.value).toSet();
    final sampleValues = sample.map((code) => code.value).toSet();
    final counts = 'эталон ${reference.length}, образец ${sample.length}';
    if (refValues.isEmpty || sampleValues.isEmpty) {
      return _stage('Не распознано', counts,
          'Не удалось распознать коды на одном или обоих изображениях.');
    }
    if (!compareValues) {
      return _stage(
          'Без сверки', counts, 'Коды распознаны, сверка значений отключена.');
    }
    final common = refValues.intersection(sampleValues).length;
    final total = refValues.union(sampleValues).length;
    final match = common == total;
    return _stage(
      match ? 'OK' : 'Внимание',
      '${(common / total * 100).toStringAsFixed(1)}%',
      match ? 'Значения кодов совпадают.' : 'Значения кодов различаются.',
    );
  }

  static String _formatName(Barcode b) {
    // Определяем формат по rawFormat
    switch (b.format) {
      case BarcodeFormat.ean13:
        return 'EAN-13';
      case BarcodeFormat.ean8:
        return 'EAN-8';
      case BarcodeFormat.upca:
        return 'UPC-A';
      case BarcodeFormat.upce:
        return 'UPC-E';
      case BarcodeFormat.code128:
        return 'Code 128';
      case BarcodeFormat.code39:
        return 'Code 39';
      case BarcodeFormat.code93:
        return 'Code 93';
      case BarcodeFormat.itf:
        return 'ITF';
      case BarcodeFormat.codabar:
        return 'Codabar';
      case BarcodeFormat.qrCode:
        return 'QR Code';
      case BarcodeFormat.dataMatrix:
        return 'DataMatrix';
      case BarcodeFormat.pdf417:
        return 'PDF417';
      case BarcodeFormat.aztec:
        return 'Aztec';
      default:
        return b.format.name;
    }
  }

  static Future<List<BarcodeResult>> scanImage(Uint8List bytes) async {
    if (!isAvailable) return [];
    if (kIsWeb) {
      final codes = await browser.scanBrowserBarcodes(bytes);
      return [
        for (final code in codes)
          BarcodeResult(
            value: code.value,
            displayFormat: switch (code.format) {
              'ean_13' => 'EAN-13',
              'ean_8' => 'EAN-8',
              'upc_a' => 'UPC-A',
              'upc_e' => 'UPC-E',
              'code_128' => 'Code 128',
              'code_39' => 'Code 39',
              'code_93' => 'Code 93',
              'qr_code' => 'QR Code',
              'data_matrix' => 'DataMatrix',
              'pdf417' => 'PDF417',
              'itf' => 'ITF',
              'codabar' => 'Codabar',
              'aztec' => 'Aztec',
              _ => code.format,
            },
            widthPx: code.widthPx,
            heightPx: code.heightPx,
            corners: code.corners,
            // Browser pixels are not a calibrated physical measurement.
            scalePct: 0,
            minPct: 0,
            maxPct: 0,
          ),
      ];
    }
    // ML Kit — native scanner, unchanged on Android/iOS.
    File? tmp;
    BarcodeScanner? scanner;
    try {
      final dir = await getTemporaryDirectory();
      tmp = File('${dir.path}/bc_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await tmp.writeAsBytes(bytes);

      scanner = BarcodeScanner(formats: [BarcodeFormat.all]);
      final input = InputImage.fromFile(tmp);
      final barcodes = await scanner.processImage(input);

      if (barcodes.isEmpty) return [];

      return barcodes
          .where((b) => b.rawValue != null && b.rawValue!.isNotEmpty)
          .map((b) {
        final fmt = _formatName(b);
        int w = 0, h = 0;

        final box = b.boundingBox;
        w = box.width.round();
        h = box.height.round();

        final spec = _specs[fmt];
        double scalePct = 0;
        if (spec != null && w > 0) {
          final nominalPx = spec.nominalWidthMm * _dpi300px;
          scalePct = (w / nominalPx) * 100;
        }

        return BarcodeResult(
          value: b.rawValue!,
          displayFormat: fmt,
          widthPx: w,
          heightPx: h,
          corners: [box.topLeft, box.topRight, box.bottomRight, box.bottomLeft],
          scalePct: scalePct.clamp(0, 999),
          minPct: spec?.minPct ?? 80,
          maxPct: spec?.maxPct ?? 200,
        );
      }).toList();
    } catch (_) {
      return [];
    } finally {
      await scanner?.close();
      if (tmp != null) {
        try {
          await tmp.delete();
        } catch (_) {
          // Temporary cleanup must not hide a successful scan result.
        }
      }
    }
  }
}
