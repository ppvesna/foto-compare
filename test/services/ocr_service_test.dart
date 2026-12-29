import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:photo_compare/features/billing/domain/entitlement.dart';
import 'package:photo_compare/services/ocr_service.dart';

void main() {
  final reference = Uint8List.fromList([1]);
  final sample = Uint8List.fromList([2]);
  final pro = EntitlementSnapshot.forPlan(PlanTier.pro);

  test('OCR does not call recognizer in Free or when disabled', () async {
    var calls = 0;
    Future<OcrResult> recognize(Uint8List bytes) async {
      calls++;
      return const OcrResult('1', []);
    }

    for (final entitlements in [
      EntitlementSnapshot.forPlan(PlanTier.free),
      EntitlementSnapshot.legacyCompatible(),
      const EntitlementSnapshot(
        plan: PlanTier.pro,
        capabilities: {},
        limits: {},
      ),
    ]) {
      final result = await OcrService.check(reference, sample,
          entitlements: entitlements, enabled: true, recognizeImage: recognize);
      expect(result.status, 'Недоступно');
    }
    for (final plan in [PlanTier.pro, PlanTier.enterprise]) {
      final result = await OcrService.check(reference, sample,
          entitlements: EntitlementSnapshot.forPlan(plan),
          enabled: false,
          recognizeImage: recognize);
      expect(result.status, 'Отключено');
    }
    expect(calls, 0);
  });

  test('OCR is unavailable without a supported platform engine', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final result = await OcrService.check(reference, sample,
        entitlements: pro, enabled: true);
    expect(result.status, 'Недоступно');
  }, skip: kIsWeb);

  test('OCR errors, empty and punctuation-only results are never OK', () async {
    final scenarios = [
      (
        const OcrResult('1', [], error: 'failure'),
        const OcrResult('1', []),
        'Не проверено'
      ),
      (
        const OcrResult('1', []),
        const OcrResult('1', [], error: 'failure'),
        'Не проверено'
      ),
      (const OcrResult('', []), const OcrResult('', []), 'Не распознано'),
      (const OcrResult('1', []), const OcrResult('   ', []), 'Не распознано'),
      (const OcrResult(' ', []), const OcrResult('1', []), 'Не распознано'),
      (const OcrResult('!?', []), const OcrResult('!?', []), 'Не распознано'),
    ];
    for (final (ref, cmp, expected) in scenarios) {
      final result = await OcrService.check(reference, sample,
          entitlements: pro,
          enabled: true,
          recognizeImage: (bytes) async => bytes == reference ? ref : cmp);
      expect(result.status, expected);
    }
    final thrown = await OcrService.check(reference, sample,
        entitlements: pro,
        enabled: true,
        recognizeImage: (_) async => throw StateError('OCR failed'));
    expect(thrown.status, 'Не проверено');
    expect(OcrService.compareTexts('', '').allOk, isFalse);
    expect(OcrService.compareTexts('!?', '!?').similarity, 0);
  });

  test('OCR preserves single digits, letters, Unicode and repeated tokens', () {
    final same = OcrService.compareTexts('Доза 1 É ٣ 包装 1', 'доза 1 é ٣ 包装 1');
    expect(same.allOk, isTrue);
    final different =
        OcrService.compareTexts('Доза 1 É ٣ 包装 1', 'Доза 2 E ٤ 包裝 1');
    expect(different.allOk, isFalse);
    expect(different.missing, containsAll(['1', 'é', '٣', '包装']));
    expect(different.extra, containsAll(['2', 'e', '٤', '包裝']));
    expect(OcrService.compareTexts('1', '2').similarity, 0);
    expect(OcrService.compareTexts('A', 'B').allOk, isFalse);
    expect(OcrService.compareTexts('e\u0301', 'e').allOk, isFalse);
  });

  test('OCR compareTexts preserves order and significant separators', () async {
    final differences = [
      ('12.01', '01.12'),
      ('1.2', '2.1'),
      ('A 1 B 2', 'A 2 B 1'),
      ('first second', 'second first'),
      ('12.01.2026', '12/01/2026'),
      ('1.2', '1,2'),
      ('-1', '+1'),
      ('.5', '5'),
      ('-.5', '.5'),
      ('LOT-A/001', 'LOT-A-001'),
      ('LOT-A/001', 'LOT A 001'),
      ('AB_12', 'AB-12'),
      ('LOT#001', 'LOT 001'),
      ('LOT//001', 'LOT/001'),
      ('1 1 2', '1 2 1'),
    ];
    for (final (ref, cmp) in differences) {
      for (final (left, right) in [(ref, cmp), (cmp, ref)]) {
        final reason = '$left vs $right';
        final diff = OcrService.compareTexts(left, right);
        expect(diff.allOk, isFalse, reason: reason);
        expect(diff.similarity, lessThan(100), reason: reason);
        final stage = await OcrService.check(reference, sample,
            entitlements: pro,
            enabled: true,
            recognizeImage: (bytes) async =>
                OcrResult(bytes == reference ? left : right, []));
        expect(stage.status, 'Внимание', reason: reason);
      }
    }
  });

  test('OCR compareTexts normalizes whitespace and case without losing Unicode',
      () {
    final matches = [
      ('A 1 B 2', '  a\t1\nB\u00a02  '),
      ('12.01 1,2 LOT-A/001', '12 . 01  1 , 2  lot - A / 001'),
      ('Доза É ٣ 包装 e\u0301', 'доза é ٣ 包装 E\u0301'),
    ];
    for (final (ref, cmp) in matches) {
      final diff = OcrService.compareTexts(ref, cmp);
      expect(diff.allOk, isTrue, reason: '$ref vs $cmp');
      expect(diff.similarity, 100);
      expect(diff.missing, isEmpty);
      expect(diff.extra, isEmpty);
    }
  });

  test('OCR compareTexts aligns insertions and repeated tokens in order', () {
    final insertion = OcrService.compareTexts('A 1 B 2', 'A 1 X B 2');
    expect(insertion.missing, isEmpty);
    expect(insertion.extra, ['x']);
    expect(insertion.similarity, closeTo(800 / 9, 0.0001));
    final changed = OcrService.compareTexts('A 1 B 2', 'A 2 B 1');
    expect(changed.missing, isNotEmpty);
    expect(changed.extra, isNotEmpty);
    final repeat = OcrService.compareTexts('A A B', 'A B A');
    expect(repeat.similarity, closeTo(200 / 3, 0.0001));
    expect(repeat.missing, hasLength(1));
    expect(repeat.extra, hasLength(1));
  });

  test('OCR web recognizes English, German and Russian and compares digits',
      () async {
    expect(OcrService.isAvailable, isTrue);
    Future<Uint8List> fixture(String file) async {
      final url = Uri.base.resolve('assets/ocr/$file.png');
      final response = await http.get(url);
      expect(response.statusCode, 200, reason: '$url');
      return response.bodyBytes;
    }

    final first = await fixture('reference');
    final second = await fixture('sample');
    final text = await OcrService.recognize(first);
    expect(text.error, isNull, reason: text.error);
    expect(text.fullText.toUpperCase(), contains('PRINT CHECK'));
    expect(text.fullText.toUpperCase(), contains('GRÜNE TINTE'));
    expect(text.fullText.toUpperCase(), contains('ПРОВЕРКА 1'));
    expect(text.blocks, isNotEmpty);
    Future<String> status(Uint8List bytes) async =>
        (await OcrService.check(first, bytes, entitlements: pro, enabled: true))
            .status;
    expect(await status(first), 'OK');
    expect(await status(second), 'Внимание');
    final blank = img.Image(width: 720, height: 245);
    img.fill(blank, color: img.ColorRgb8(255, 255, 255));
    expect(await status(img.encodePng(blank)), 'Не распознано');
    expect(await status(Uint8List(0)), 'Не проверено');
    expect(await status(Uint8List.fromList([0x89, 0x50, 0x4e, 0x47])),
        'Не проверено');
    // Two queued recognitions must not exchange their results; also prove
    // the same worker still recognizes text after malformed input.
    final both = await Future.wait(
        [OcrService.recognize(second), OcrService.recognize(first)]);
    expect(both[0].error, isNull);
    expect(both[1].error, isNull);
    expect(both[0].fullText.toUpperCase(), contains('ПРОВЕРКА 2'));
    expect(both[1].fullText.toUpperCase(), contains('ПРОВЕРКА 1'));
  }, skip: !kIsWeb ? 'Browser-only local OCR.' : false);

  test('OCR stage matches or warns on both paid plans', () async {
    for (final plan in [PlanTier.pro, PlanTier.enterprise]) {
      final calls = <Uint8List>[];
      Future<OcrResult> recognize(Uint8List bytes) async {
        calls.add(bytes);
        return OcrResult(bytes == reference ? 'Доза 1' : 'Доза 2', []);
      }

      final result = await OcrService.check(reference, sample,
          entitlements: EntitlementSnapshot.forPlan(plan),
          enabled: true,
          recognizeImage: recognize);
      expect(calls, [reference, sample]);
      expect(result.status, 'Внимание');
      expect(result.metric, '50.0%');
      final matched = await OcrService.check(reference, sample,
          entitlements: EntitlementSnapshot.forPlan(plan),
          enabled: true,
          recognizeImage: (_) async => const OcrResult('Доза 1', []));
      expect(matched.status, 'OK');
    }
  });
}
