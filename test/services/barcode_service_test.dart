import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/services/barcode_service.dart';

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

    // Chrome uses its real web platform; on VM exercise unsupported desktop.
    if (!kIsWeb) {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
    }
    expect(BarcodeService.isAvailable, isFalse);
    final unavailable = await BarcodeService.check(
      bytes,
      bytes,
      enabled: true,
      allowed: true,
      compareValues: true,
    );
    expect(unavailable.status, 'Недоступно');
    expect(unavailable.comment, contains('платформе'));
  });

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
