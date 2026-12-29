import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CompareSettings {
  final int deltaEdgeTolerancePx;
  final bool fastComparisonEnabled;
  final bool trimatrixEnabled;
  final bool pdfProofEnabled;
  final bool barcodeEnabled;
  final bool ocrEnabled;
  final bool barcodeValueMatch;

  const CompareSettings({
    required this.deltaEdgeTolerancePx,
    this.fastComparisonEnabled = false,
    this.trimatrixEnabled = false,
    this.pdfProofEnabled = false,
    this.barcodeEnabled = true,
    this.ocrEnabled = true,
    this.barcodeValueMatch = true,
  });

  static const defaults = CompareSettings(deltaEdgeTolerancePx: 4);

  int pixelStepFor({required bool fullComparisonAllowed}) =>
      fastComparisonEnabled || !fullComparisonAllowed ? 2 : 1;

  CompareSettings copyWith({
    int? deltaEdgeTolerancePx,
    bool? fastComparisonEnabled,
    bool? trimatrixEnabled,
    bool? pdfProofEnabled,
    bool? barcodeEnabled,
    bool? ocrEnabled,
    bool? barcodeValueMatch,
  }) {
    return CompareSettings(
      trimatrixEnabled: trimatrixEnabled ?? this.trimatrixEnabled,
      pdfProofEnabled: pdfProofEnabled ?? this.pdfProofEnabled,
      barcodeEnabled: barcodeEnabled ?? this.barcodeEnabled,
      ocrEnabled: ocrEnabled ?? this.ocrEnabled,
      barcodeValueMatch: barcodeValueMatch ?? this.barcodeValueMatch,
      deltaEdgeTolerancePx: deltaEdgeTolerancePx ?? this.deltaEdgeTolerancePx,
      fastComparisonEnabled:
          fastComparisonEnabled ?? this.fastComparisonEnabled,
    );
  }
}

class CompareSettingsService {
  static const _barcodeEnabledKey = 'compare.barcodeEnabled';
  static const _ocrEnabledKey = 'compare.ocrEnabled';
  static const _barcodeValueMatchKey = 'compare.barcodeValueMatch';
  static const _pdfProofKey = 'compare.pdfProofEnabled';
  static const _trimatrixKey = 'compare.trimatrixEnabled';
  static const _fastComparisonKey = 'compare.fastComparisonEnabled';
  static const _deltaEdgeToleranceKey = 'compare.deltaEdgeTolerancePx';

  static final ValueNotifier<CompareSettings> notifier =
      ValueNotifier<CompareSettings>(CompareSettings.defaults);

  static Future<CompareSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final settings = CompareSettings(
      trimatrixEnabled: prefs.getBool(_trimatrixKey) ?? false,
      pdfProofEnabled: prefs.getBool(_pdfProofKey) ??
          CompareSettings.defaults.pdfProofEnabled,
      barcodeEnabled: prefs.getBool(_barcodeEnabledKey) ??
          CompareSettings.defaults.barcodeEnabled,
      ocrEnabled:
          prefs.getBool(_ocrEnabledKey) ?? CompareSettings.defaults.ocrEnabled,
      barcodeValueMatch: prefs.getBool(_barcodeValueMatchKey) ??
          CompareSettings.defaults.barcodeValueMatch,
      fastComparisonEnabled: prefs.getBool(_fastComparisonKey) ??
          CompareSettings.defaults.fastComparisonEnabled,
      deltaEdgeTolerancePx: (prefs.getInt(_deltaEdgeToleranceKey) ??
              CompareSettings.defaults.deltaEdgeTolerancePx)
          .clamp(0, 6),
    );
    notifier.value = settings;
    return settings;
  }

  static Future<void> save(CompareSettings settings) async {
    final normalized = CompareSettings(
      trimatrixEnabled: settings.trimatrixEnabled,
      pdfProofEnabled: settings.pdfProofEnabled,
      barcodeEnabled: settings.barcodeEnabled,
      ocrEnabled: settings.ocrEnabled,
      barcodeValueMatch: settings.barcodeValueMatch,
      fastComparisonEnabled: settings.fastComparisonEnabled,
      deltaEdgeTolerancePx: settings.deltaEdgeTolerancePx.clamp(0, 6),
    );
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
      _deltaEdgeToleranceKey,
      normalized.deltaEdgeTolerancePx,
    );
    await prefs.setBool(_fastComparisonKey, normalized.fastComparisonEnabled);
    await prefs.setBool(_trimatrixKey, normalized.trimatrixEnabled);
    await prefs.setBool(_pdfProofKey, normalized.pdfProofEnabled);
    await prefs.setBool(_barcodeEnabledKey, normalized.barcodeEnabled);
    await prefs.setBool(_ocrEnabledKey, normalized.ocrEnabled);
    await prefs.setBool(_barcodeValueMatchKey, normalized.barcodeValueMatch);
    notifier.value = normalized;
  }

  // These fields belong to different sections of the settings screen.
  static Future<void> resetColorSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
        _deltaEdgeToleranceKey, CompareSettings.defaults.deltaEdgeTolerancePx);
    await load();
  }

  static Future<void> resetInspectionSettings({bool resetOcr = true}) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(
        _fastComparisonKey, CompareSettings.defaults.fastComparisonEnabled);
    await prefs.setBool(
        _trimatrixKey, CompareSettings.defaults.trimatrixEnabled);
    await prefs.setBool(_pdfProofKey, CompareSettings.defaults.pdfProofEnabled);
    await prefs.setBool(
        _barcodeEnabledKey, CompareSettings.defaults.barcodeEnabled);
    if (resetOcr) {
      await prefs.setBool(_ocrEnabledKey, CompareSettings.defaults.ocrEnabled);
    }
    await load();
  }

  static Future<void> reset() => save(CompareSettings.defaults);
}
