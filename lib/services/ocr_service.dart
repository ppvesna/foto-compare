import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import '../features/billing/domain/entitlement.dart';
import '../features/protocols/domain/check_protocol.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:path_provider/path_provider.dart';
import 'ocr_web_stub.dart' if (dart.library.js_interop) 'ocr_web.dart'
    as browser;

class OcrBlock {
  final String text;
  final double left, top, right, bottom;
  const OcrBlock(this.text, this.left, this.top, this.right, this.bottom);
}

class OcrResult {
  final String fullText;
  final List<OcrBlock> blocks;
  final String? error; // null = успех, строка = причина сбоя
  const OcrResult(this.fullText, this.blocks, {this.error});
  bool get isEmpty => fullText.trim().isEmpty;
  bool get hasError => error != null;
}

class TextDiff {
  final List<String> missing; // есть в эталоне, нет в фото
  final List<String> extra; // есть в фото, нет в эталоне
  final double similarity; // 0–100%
  final List<int> missingIndices, extraIndices;

  const TextDiff({
    required this.missing,
    required this.extra,
    required this.similarity,
    this.missingIndices = const [],
    this.extraIndices = const [],
  });

  bool get allOk => similarity == 100 && missing.isEmpty && extra.isEmpty;
}

class OcrService {
  static bool isAllowed(EntitlementSnapshot entitlements) =>
      entitlements.plan != PlanTier.free &&
      entitlements.allows(ProductCapability.ocr);

  static bool get isAvailable => kIsWeb
      ? browser.isBrowserOcrAvailable
      : (defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS);

  static const notChecked = CheckProtocolStage(
    name: 'Текст / OCR',
    status: 'Не проверено',
    metric: 'нет данных',
    comment: 'Распознавание текста ещё не выполнено.',
  );

  static CheckProtocolStage _stage(
          String status, String metric, String comment) =>
      CheckProtocolStage(
          name: notChecked.name,
          status: status,
          metric: metric,
          comment: comment);

  static Future<CheckProtocolStage> check(
    Uint8List reference,
    Uint8List sample, {
    required EntitlementSnapshot entitlements,
    required bool enabled,
    Future<OcrResult> Function(Uint8List)? recognizeImage,
    void Function(bool isReference, OcrResult result)? onScan,
    void Function(TextDiff diff)? onCompared,
    void Function(String message)? onDiagnostic,
    void Function(bool isReference, int percent)? onProgress,
  }) async {
    if (!isAllowed(entitlements)) {
      return _stage(
          'Недоступно', 'не проверялся', 'OCR не входит в текущий план.');
    }
    if (!enabled) {
      return _stage('Отключено', 'не проверялся',
          'Распознавание текста отключено в настройках.');
    }
    if (!isAvailable && recognizeImage == null) {
      return _stage('Недоступно', 'не проверялся',
          'Распознавание текста недоступно на этой платформе.');
    }
    final scan = recognizeImage ?? recognize;
    var side = 'Эталон';
    try {
      // The native service uses a timestamp-based temporary filename.
      // Keep the two recognitions sequential so they cannot overwrite it.
      Future<OcrResult> read(Uint8List bytes, bool isReference) => kIsWeb &&
              recognizeImage == null
          ? recognize(bytes,
              onProgress: (percent) => onProgress?.call(isReference, percent))
          : scan(bytes).timeout(const Duration(seconds: 15));
      final ref = await read(reference, true);
      onScan?.call(true, ref);
      side = 'Образец';
      final cmp = await read(sample, false);
      onScan?.call(false, cmp);
      if (ref.hasError || cmp.hasError) {
        onDiagnostic?.call([
          if (ref.hasError) 'Эталон: ${ref.error}',
          if (cmp.hasError) 'Образец: ${cmp.error}'
        ].join(' · '));
        return _stage('Не проверено', 'ошибка распознавания',
            'Не удалось распознать текст на одном или обоих изображениях.');
      }
      if (_tokenize(ref.fullText).isEmpty || _tokenize(cmp.fullText).isEmpty) {
        return _stage('Не распознано', 'нет текста для сверки',
            'На одном или обоих изображениях нет распознанного текста.');
      }
      final diff = compareTexts(ref.fullText, cmp.fullText);
      onCompared?.call(diff);
      return _stage(
          diff.allOk ? 'OK' : 'Внимание',
          '${diff.similarity.toStringAsFixed(1)}%',
          diff.allOk
              ? 'Текст совпадает по распознанным словам и числам.'
              : 'Есть пропущенные или лишние слова и числа.');
    } catch (error) {
      onDiagnostic?.call('$side: $error');
      return _stage('Не проверено', 'ошибка распознавания',
          'Не удалось выполнить распознавание текста.');
    }
  }

  static Future<OcrResult> recognize(
    Uint8List bytes, {
    void Function(int percent)? onProgress,
  }) async {
    // Local Tesseract on the web; existing ML Kit on Android/iOS.
    if (kIsWeb) {
      try {
        return await browser.recognizeBrowserText(bytes,
            onProgress: onProgress);
      } catch (error) {
        return OcrResult('', [], error: error.toString());
      }
    }
    File? tmp;
    TextRecognizer? recognizer;
    try {
      final dir = await getTemporaryDirectory();
      tmp =
          File('${dir.path}/ocr_${DateTime.now().millisecondsSinceEpoch}.jpg');
      await tmp.writeAsBytes(bytes);

      // Существующая модель Latin; сверка сохраняет Unicode,
      // но набор распознаваемых письменностей зависит от модели.
      recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final inputImage = InputImage.fromFilePath(tmp.path);
      final recognized = await recognizer.processImage(inputImage);

      final blocks = recognized.blocks
          .map((b) => OcrBlock(
                b.text,
                b.boundingBox.left.toDouble(),
                b.boundingBox.top.toDouble(),
                b.boundingBox.right.toDouble(),
                b.boundingBox.bottom.toDouble(),
              ))
          .toList();

      return OcrResult(recognized.text, blocks);
    } catch (e) {
      // Возвращаем ошибку для отображения в UI
      return OcrResult('', [], error: e.toString());
    } finally {
      await recognizer?.close();
      if (tmp != null) {
        try {
          await tmp.delete();
        } catch (_) {
          // Temporary cleanup must not replace the OCR result with an error.
        }
      }
    }
  }

  static TextDiff compareTexts(String ref, String cmp) {
    final refWords = _tokenize(ref);
    final cmpWords = _tokenize(cmp);

    if (refWords.isEmpty && cmpWords.isEmpty) {
      return const TextDiff(missing: [], extra: [], similarity: 0);
    }
    if (refWords.isEmpty) {
      return TextDiff(missing: [], extra: cmpWords, similarity: 0);
    }
    if (cmpWords.isEmpty) {
      return TextDiff(missing: refWords, extra: [], similarity: 0);
    }

    // Strip the equal prefix/suffix first, then align the remaining tokens
    // in order. A reordered token is reported as missing at its old position
    // and extra at its new position rather than being counted as a match.
    var prefix = 0;
    final commonLength =
        refWords.length < cmpWords.length ? refWords.length : cmpWords.length;
    while (prefix < commonLength && refWords[prefix] == cmpWords[prefix]) {
      prefix++;
    }
    var suffix = 0;
    while (suffix < commonLength - prefix &&
        refWords[refWords.length - suffix - 1] ==
            cmpWords[cmpWords.length - suffix - 1]) {
      suffix++;
    }
    final refMiddle = refWords.sublist(prefix, refWords.length - suffix);
    final cmpMiddle = cmpWords.sublist(prefix, cmpWords.length - suffix);
    final missing = <String>[];
    final extra = <String>[];
    final missingIndices = <int>[], extraIndices = <int>[];
    var matched = prefix + suffix;

    final m = refMiddle.length;
    final n = cmpMiddle.length;
    // Bound the quadratic alignment for exceptionally long OCR outputs.
    // Conservatively report the unmatched middle rather than risk a false OK
    // or an excessive allocation on a browser/mobile device.
    if (m == 0 || n == 0 || (m + 1) * (n + 1) > 4000000) {
      missing.addAll(refMiddle);
      extra.addAll(cmpMiddle);
      missingIndices.addAll(List.generate(m, (i) => prefix + i));
      extraIndices.addAll(List.generate(n, (i) => prefix + i));
    } else {
      // Longest common subsequence; preserves insertion/deletion alignment
      // while requiring the original order of words/numbers.
      final lcs = List.generate(m + 1, (_) => Uint32List(n + 1));
      for (var i = m - 1; i >= 0; i--) {
        for (var j = n - 1; j >= 0; j--) {
          final down = lcs[i + 1][j];
          final right = lcs[i][j + 1];
          lcs[i][j] = refMiddle[i] == cmpMiddle[j]
              ? 1 + lcs[i + 1][j + 1]
              : (down >= right ? down : right);
        }
      }
      var i = 0, j = 0;
      while (i < m && j < n) {
        if (refMiddle[i] == cmpMiddle[j]) {
          matched++;
          i++;
          j++;
        } else if (lcs[i + 1][j] >= lcs[i][j + 1]) {
          missingIndices.add(prefix + i);
          missing.add(refMiddle[i++]);
        } else {
          extraIndices.add(prefix + j);
          extra.add(cmpMiddle[j++]);
        }
      }
      missing.addAll(refMiddle.skip(i));
      extra.addAll(cmpMiddle.skip(j));
      for (; i < m; i++) {
        missingIndices.add(prefix + i);
      }
      for (; j < n; j++) {
        extraIndices.add(prefix + j);
      }
    }

    final total = refWords.length + cmpWords.length;
    final similarity = (matched * 2 / total * 100).clamp(0.0, 100.0);

    return TextDiff(
        missing: missing,
        extra: extra,
        similarity: similarity,
        missingIndices: missingIndices,
        extraIndices: extraIndices);
  }

  /// Use the same token positions as compareTexts; never guess locations
  /// from just the value of a repeated word.
  static List<OcrBlock> changedBlocks(OcrResult result, List<int> indices) {
    final tokens = _tokenize(result.fullText);
    final blockTokens = result.blocks.map((b) => _tokenize(b.text)).toList();
    final flattened = blockTokens.expand((words) => words).toList();
    if (flattened.length != tokens.length) return [];
    for (var i = 0; i < tokens.length; i++) {
      if (flattened[i] != tokens[i]) return [];
    }
    final changed = indices.toSet();
    var start = 0;
    final blocks = <OcrBlock>[];
    for (var i = 0; i < blockTokens.length; i++) {
      final end = start + blockTokens[i].length;
      if (changed.any((index) => index >= start && index < end)) {
        blocks.add(result.blocks[i]);
      }
      start = end;
    }
    return blocks;
  }

  static List<String> _tokenize(String text) {
    // Keep Unicode letters, combining marks, numbers and single-character
    // tokens. Internal separators are part of dates, decimals and lot codes;
    // do not split them into an unordered bag of words or drop the separator.
    // Whitespace around a separator (often introduced by OCR) is immaterial.
    const word = r'[\p{L}\p{N}][\p{L}\p{M}\p{N}\p{Pc}]*';
    const separator = r'[.\-,/:+#\\\u2010-\u2015\u2212]';
    final pattern = RegExp(
        '(?:(?:[+\\-\\u2212][.,]?|[.,])(?=\\p{N}))?$word(?:\\s*(?:$separator\\s*)+$word)*',
        unicode: true);
    return pattern
        .allMatches(text.toLowerCase())
        .map((match) => match.group(0)!.replaceAll(RegExp(r'\s+'), ''))
        .toList();
  }
}
