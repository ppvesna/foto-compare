import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:photo_compare/services/barcode_web_stub.dart'
    if (dart.library.js_interop) 'package:photo_compare/services/barcode_web.dart'
    as browser;
import 'package:photo_compare/services/barcode_service.dart';
import 'package:photo_compare/screens/compare_screen.dart';
import 'package:photo_compare/widgets/crop_frame_screen.dart';

BarcodeResult code(String value) => BarcodeResult(
      value: value,
      displayFormat: 'QR Code',
      widthPx: 10,
      heightPx: 10,
      scalePct: 0,
      minPct: 80,
      maxPct: 400,
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // Flutter's Chrome runner serves test/, not build/unit_test_assets/.
  // The suite-relative assets/assets/zxing symlink exposes the actual bundled
  // assets to the test HTTP server, without copying or mocking the decoder.
  // Fail with the original phase-specific decoder exception, not just the
  // empty formats list returned by the optional availability probe.
  setUpAll(() async {
    if (!kIsWeb) return;
    await _expectWebScan(_qrImage(_qr123),
        expectedValue: 'TRIMATRIX-123',
        format: 'QR Code',
        step: 'initialization');
  });
  test('barcode: disabled or unavailable scanner is never OK', () async {
    final bytes = Uint8List(0);
    final disabled = await BarcodeService.check(
      bytes,
      bytes,
      enabled: false,
      allowed: true,
      compareValues: true,
    );
    expect(disabled.status, 'Отключено');

    final notAllowed = await BarcodeService.check(
      bytes,
      bytes,
      enabled: true,
      allowed: false,
      compareValues: true,
    );
    expect(notAllowed.status, 'Недоступно');

    if (!kIsWeb) {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      expect(BarcodeService.isAvailable, isFalse);
    }
    final formats = await browser.browserBarcodeFormats();
    final unavailable = await BarcodeService.check(
      bytes,
      bytes,
      enabled: true,
      allowed: true,
      compareValues: true,
    );
    if (formats.isEmpty) {
      expect(unavailable.status, 'Недоступно');
      expect(unavailable.comment, contains('платформе'));
    } else {
      // Invalid image bytes on a supported browser must not become OK.
      expect(unavailable.status, 'Не проверено');
    }
  });

  test('barcode: web reads real QR images and compares decoded values',
      () async {
    final formats = await browser.browserBarcodeFormats();
    expect(formats, contains('qr_code'),
        reason: 'Bundled ZXing-WASM must initialize on Chrome');
    final first = _qrImage(_qr123);
    final second = _qrImage(_qr456);
    final decoded = await BarcodeService.scanImage(first);
    expect(decoded.map((code) => code.value), contains('TRIMATRIX-123'));
    final qr = decoded.firstWhere((code) => code.value == 'TRIMATRIX-123');
    expect(qr.displayFormat, 'QR Code');
    expect(qr.widthPx, greaterThan(0));
    expect(qr.scalePct, 0);

    // Keep every detection in the same browser document, without retries.
    // Alternating payloads also rules out returning a stale previous result.
    for (var i = 0; i < 20; i++) {
      final useFirst = i.isEven;
      await _expectWebScan(
        useFirst ? first : second,
        expectedValue: useFirst ? 'TRIMATRIX-123' : 'TRIMATRIX-456',
        format: 'QR Code',
        step: 'QR ${i + 1}/20',
      );
    }

    Future<String> status(Uint8List sample,
            {bool compareValues = true}) async =>
        (await BarcodeService.check(
          first,
          sample,
          enabled: true,
          allowed: true,
          compareValues: compareValues,
        ))
            .status;
    expect(await status(first), 'OK');
    expect(await status(second), 'Внимание');
    expect(await status(second, compareValues: false), 'Без сверки');
    final blank = img.Image(width: 232, height: 232);
    img.fill(blank, color: img.ColorRgb8(255, 255, 255));
    expect(await status(img.encodePng(blank)), 'Не распознано');
  }, skip: !kIsWeb ? 'Browser-only ZXing-WASM reader.' : false);

  test('barcode: web reads a real EAN-13 and leaves scale unknown', () async {
    final formats = await browser.browserBarcodeFormats();
    expect(formats, containsAll(['qr_code', 'ean_13']));
    final ean = _ean13Image();
    final qr = _qrImage(_qr123);
    for (var i = 0; i < 10; i++) {
      // Exercise format switching in the same document when QR is supported.
      await _expectWebScan(qr,
          expectedValue: 'TRIMATRIX-123',
          format: 'QR Code',
          step: 'mixed ${i + 1}/10 QR');
      await _expectWebScan(ean,
          expectedValue: '5901234123457',
          format: 'EAN-13',
          step: 'mixed ${i + 1}/10 EAN-13');
    }
  }, skip: !kIsWeb ? 'Browser-only ZXing-WASM reader.' : false);

  test('barcode: comparison uses full-resolution print crops for small EAN-13',
      () async {
    // 2 pixels per EAN module on a large photographed sheet: resizing the
    // selected print area to the 1404 px comparison plane loses the bars.
    final sheet = img.Image(width: 3800, height: 2000);
    img.fill(sheet, color: img.ColorRgb8(255, 255, 255));
    final ean = img.decodePng(_ean13Image(scale: 2))!;
    img.compositeImage(sheet, ean, dstX: 2717, dstY: 1420);
    final cropped = await CropFrameScreen.apply(img.encodePng(sheet, level: 1),
        const CropSelection(x: 100, y: 100, width: 3600, height: 1800));
    final printArea = img.decodePng(cropped)!;
    expect((printArea.width, printArea.height), (3600, 1800));
    final aligned = img.encodePng(
        img.copyResize(printArea,
            width: 1404, interpolation: img.Interpolation.linear),
        level: 1);
    final sourceSample = Uint8List.fromList(cropped);
    final alignedSample = Uint8List.fromList(aligned);
    final images = CompareImageInputs(
      sourceReference: cropped,
      sourceSample: sourceSample,
      alignedReference: aligned,
      alignedSample: alignedSample,
    );
    // Both original and comparison inputs coexist; the aligned inputs still
    // drive geometry/color, while barcodes read only the cropped sources.
    expect(images.reference, same(aligned));
    expect(images.sample, same(alignedSample));
    var calls = 0;
    await images.checkBarcodes(
        enabled: true,
        allowed: true,
        compareValues: true,
        check: (reference, sample,
            {required enabled,
            required allowed,
            required compareValues}) async {
          calls++;
          expect(reference, same(cropped));
          expect(sample, same(sourceSample));
          expect(enabled && allowed && compareValues, isTrue);
          return BarcodeService.notChecked;
        });
    expect(calls, 1);
    if (!kIsWeb) return;
    expect(await BarcodeService.scanImage(aligned), isEmpty,
        reason: 'The reduced comparison image must lose the fine barcode');
    final decoded = await BarcodeService.scanImage(cropped);
    expect(decoded.map((code) => code.value), ['5901234123457']);
    expect(decoded.single.displayFormat, 'EAN-13');
    expect(decoded.single.corners, hasLength(4));
    expect(
        decoded.single.corners.every((p) =>
            p.dx >= 0 &&
            p.dy >= 0 &&
            p.dx <= printArea.width &&
            p.dy <= printArea.height),
        isTrue);
    final scans = <bool, List<String>>{};
    final result = await images.checkBarcodes(
        enabled: true,
        allowed: true,
        compareValues: true,
        onScan: (isReference, codes) =>
            scans[isReference] = codes.map((c) => c.value).toList());
    expect(scans, {
      true: ['5901234123457'],
      false: ['5901234123457']
    });
    expect(result.status, 'OK');
  });

  test('barcode: web reads real Code 128 and DataMatrix images', () async {
    expect(await browser.browserBarcodeFormats(),
        containsAll(['code_128', 'data_matrix']));
    final fixtures = [
      (base64Decode(_code128Png), 'TRIMATRIX-128', 'Code 128'),
      (base64Decode(_dataMatrixPng), 'TRIMATRIXDMX', 'DataMatrix'),
    ];
    for (var i = 0; i < 10; i++) {
      for (final (bytes, value, format) in fixtures) {
        await _expectWebScan(bytes,
            expectedValue: value, format: format, step: '$format ${i + 1}/10');
      }
    }
    for (final (bytes, value, format) in fixtures) {
      await _expectWebScan(bytes,
          expectedValue: value, format: format, step: format);
      final result = await BarcodeService.check(bytes, bytes,
          enabled: true, allowed: true, compareValues: true);
      expect(result.status, 'OK', reason: format);
    }
  }, skip: !kIsWeb ? 'Browser-only ZXing-WASM reader.' : false);

  test('barcode: web blank and damaged images never report OK', () async {
    expect(await browser.browserBarcodeFormats(), contains('qr_code'));
    final valid = _qrImage(_qr123);
    final blank = img.Image(width: 232, height: 232);
    img.fill(blank, color: img.ColorRgb8(255, 255, 255));
    final blankBytes = img.encodePng(blank);
    expect(await BarcodeService.scanImage(blankBytes), isEmpty);
    for (final (bytes, expected) in [
      (blankBytes, 'Не распознано'),
      (Uint8List(0), 'Не проверено'),
      (Uint8List.fromList([0x89, 0x50, 0x4e, 0x47, 0, 0, 0]), 'Не проверено'),
    ]) {
      for (final compareValues in [true, false]) {
        final result = await BarcodeService.check(valid, bytes,
            enabled: true, allowed: true, compareValues: compareValues);
        expect(result.status, expected);
      }
    }
    await _expectWebScan(valid,
        expectedValue: 'TRIMATRIX-123',
        format: 'QR Code',
        step: 'after errors');
  }, skip: !kIsWeb ? 'Browser-only ZXing-WASM reader.' : false);

  test(
      'barcode: missing recognition or disabled value matching never reports OK',
      () {
    final codes = [code('123')];
    for (final compareValues in [true, false]) {
      expect(
        BarcodeService.evaluate([], [], compareValues: compareValues).status,
        'Не распознано',
      );
      expect(
        BarcodeService.evaluate(codes, [], compareValues: compareValues).status,
        'Не распознано',
      );
      expect(
        BarcodeService.evaluate([], codes, compareValues: compareValues).status,
        'Не распознано',
      );
    }
    expect(
      BarcodeService.evaluate(codes, codes, compareValues: false).status,
      'Без сверки',
    );
    expect(
      BarcodeService.evaluate(codes, codes, compareValues: true).status,
      'OK',
    );
    expect(
      BarcodeService.evaluate(codes, [code('456')], compareValues: true).status,
      'Внимание',
    );
    expect(
      BarcodeService.evaluate(codes, [...codes, code('456')],
              compareValues: true)
          .status,
      'Внимание',
    );
  });
}

Future<void> _expectWebScan(
  Uint8List bytes, {
  required String expectedValue,
  required String format,
  required String step,
}) async {
  final stopwatch = Stopwatch()..start();
  try {
    final codes = await BarcodeService.scanImage(bytes);
    expect(codes.map((code) => code.value), [expectedValue], reason: step);
    expect(codes.single.displayFormat, format, reason: step);
    expect(codes.single.widthPx, greaterThan(0), reason: step);
    expect(codes.single.scalePct, 0, reason: step);
  } catch (error) {
    // Preserve the original exception and stack; do not retry or hide timeouts.
    // ignore: avoid_print
    print(
        'Barcode scan $step failed after ${stopwatch.elapsedMilliseconds} ms: '
        '$error');
    rethrow;
  }
}

// QR version 1-L, byte mode, mask 0, with four-module quiet zone.
Uint8List _qrImage(List<String> rows) {
  const scale = 8;
  const quiet = 4;
  final image = img.Image(
      width: (rows.length + 2 * quiet) * scale,
      height: (rows.length + 2 * quiet) * scale);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  for (var y = 0; y < rows.length; y++) {
    for (var x = 0; x < rows[y].length; x++) {
      if (rows[y][x] != '1') continue;
      final left = (x + quiet) * scale;
      final top = (y + quiet) * scale;
      img.fillRect(image,
          x1: left,
          y1: top,
          x2: left + scale - 1,
          y2: top + scale - 1,
          color: img.ColorRgb8(0, 0, 0));
    }
  }
  return img.encodePng(image);
}

// EAN-13 5901234123457 (valid check digit 7), with quiet zones.
Uint8List _ean13Image({int scale = 4}) {
  const left = [
    '0001101',
    '0011001',
    '0010011',
    '0111101',
    '0100011',
    '0110001',
    '0101111',
    '0111011',
    '0110111',
    '0001011',
  ];
  String complement(String bits) =>
      bits.split('').map((bit) => bit == '0' ? '1' : '0').join();
  String g(int digit) => complement(left[digit]).split('').reversed.join();
  final bits = '101'
      '${left[9]}${g(0)}${g(1)}${left[2]}${left[3]}${g(4)}'
      '01010'
      '${complement(left[1])}${complement(left[2])}${complement(left[3])}'
      '${complement(left[4])}${complement(left[5])}${complement(left[7])}'
      '101';
  const quiet = 12;
  final image =
      img.Image(width: (bits.length + 2 * quiet) * scale, height: 220);
  img.fill(image, color: img.ColorRgb8(255, 255, 255));
  for (var x = 0; x < bits.length; x++) {
    if (bits[x] == '1') {
      final left = (x + quiet) * scale;
      img.fillRect(image,
          x1: left,
          y1: 20,
          x2: left + scale - 1,
          y2: 199,
          color: img.ColorRgb8(0, 0, 0));
    }
  }
  return img.encodePng(image);
}

const _qr123 = [
  '111111100101101111111',
  '100000100111001000001',
  '101110101101101011101',
  '101110100101001011101',
  '101110100010101011101',
  '100000100000101000001',
  '111111101010101111111',
  '000000001101100000000',
  '111011111111011000100',
  '011010011111011101000',
  '101111100000111110011',
  '101110000100100110010',
  '001000100010111010111',
  '000000001100111001100',
  '111111101000101111111',
  '100000101101110100000',
  '101110101010100110110',
  '101110100010101000110',
  '101110101000111111101',
  '100000101000010000010',
  '111111101110110010111',
];

const _qr456 = [
  '111111100101101111111',
  '100000100111001000001',
  '101110101101101011101',
  '101110100101001011101',
  '101110100010101011101',
  '100000100000101000001',
  '111111101010101111111',
  '000000001101100000000',
  '111011111111011000100',
  '101100000011011101000',
  '010011100000111110011',
  '001011001101100110010',
  '010010111011111010111',
  '000000001100111001100',
  '111111101000101111111',
  '100000101100010100000',
  '101110101111100110110',
  '101110100010101000110',
  '101110101000111111101',
  '100000101001010000010',
  '111111101001110010111',
];

// Independent PNG fixtures generated with ReportLab 4.4.4 (Code128 and
// ECC200DataMatrix), black modules and white quiet zones.
const _code128Png =
    'iVBORw0KGgoAAAANSUhEUgAAAygAAADcCAIAAAAUfRI0AAADt0lEQVR42u3ZQQrDIBBAUSf0/leebrNQ'
    'iIxSSd9bhpCOIuGTRmY2AAD2u2wBAIDwAgAQXgAACC8AAOEFACC8AAAQXgAAwgsAAOEFACC8AACEFwAA'
    'wgsAQHgBACC8AACEFwCA8AIAQHgBAAgvAACEFwDAmT6nDRQR3euZ2b3nfn30nNE9q2YYefK7ozmfzLDq'
    'mbNrrMxQmfm0tVTWWJnBmTznTP5qn2ffgTvOTGWG2eevOg871ls5w5W1r7q/8k7b/X6b3cPKDM0XLwCA'
    '5q9GAACEFwCA8AIAQHgBAAgvAADhBQCA8AIAEF4AAAgvAADhBQAgvAAAEF4AAMILAADhBQAgvAAAhBcA'
    'AMILAEB4AQAIL1sAACC8AACEFwAAwgsAQHgBAAgvAACEFwCA8AIAQHgBAAgvAADhBQCA8AIAEF4AAAgv'
    'AADhBQAgvAAAEF4AAMILAADhBQAgvAAAhBcAAMILAEB4AQAgvAAAhBcAgPACAEB4AQAILwAAhBcAgPAC'
    'ABBeAAAILwAA4QUAgPACABBeAADCCwAA4QUAILwAABBeAADCCwBAeAEAILwAAIQXAADCCwBAeAEACC8A'
    'AIQXAIDwAgBAeAEACC8AAOEFAIDwAgAQXgAACC8AAOEFACC8AAAQXgAAwgsAAOEFACC8AACEFwAAwgsA'
    'QHgBACC8AACEFwCA8AIAQHgBAAgvAACEFwCA8AIAEF4AAAgvAADhBQCA8AIAEF4AAMILAADhBQAgvAAA'
    'EF4AAMILAEB4AQAgvAAAhBcAAMILAEB4AQAILwAAhBcAgPACAEB4AQAILwAA4QUAgPACABBeAAAILwAA'
    '4QUAILwAABBeAADCCwAA4QUAILwAAIQXAADCCwBAeAEAILwAAIQXAIDwAgBAeAEACC8AAIQXAIDwAgAQ'
    'XgAACC8AAOEFAIDwAgAQXgAAwgsAAOEFACC8AAAQXgAAwgsAQHgBACC8AACEFwAAwgsAQHgBAAgvAACE'
    'FwCA8AIAQHgBAAgvAADhBQCA8AIAEF4AAAgvAADhBQAgvAAAEF4AAMILAADhBQAgvAAAhBcAAMILAEB4'
    'AQAgvAAAhBcAgPACAEB4AQAILwAAhBcAgPACABBeAAAILwAA4QUAgPACABBeAADCCwAA4QUAILwAABBe'
    'AADCCwDg9SIz7QIAQPPFCwBAeAEAILwAAIQXAIDwAgBAeAEACC8AAIQXAIDwAgAQXgAACC8AAOEFAIDw'
    'AgAQXgAAwgsAAOEFACC8AAAQXgAAwgsA4G99AeNEmrPeQQhcAAAAAElFTkSuQmCC';

const _dataMatrixPng =
    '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';
