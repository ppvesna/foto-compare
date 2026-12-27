import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class CompareSettings {
  final int deltaEdgeTolerancePx;
  final bool fastComparisonEnabled;
  final bool trimatrixEnabled;

  const CompareSettings({
    required this.deltaEdgeTolerancePx,
    this.fastComparisonEnabled = false,
    this.trimatrixEnabled = false,
  });

  static const defaults = CompareSettings(deltaEdgeTolerancePx: 4);

  int pixelStepFor({required bool fullComparisonAllowed}) =>
      fastComparisonEnabled || !fullComparisonAllowed ? 2 : 1;

  CompareSettings copyWith({
    int? deltaEdgeTolerancePx,
    bool? fastComparisonEnabled,
    bool? trimatrixEnabled,
  }) {
    return CompareSettings(
      trimatrixEnabled: trimatrixEnabled ?? this.trimatrixEnabled,
      deltaEdgeTolerancePx: deltaEdgeTolerancePx ?? this.deltaEdgeTolerancePx,
      fastComparisonEnabled:
          fastComparisonEnabled ?? this.fastComparisonEnabled,
    );
  }
}

class CompareSettingsService {
  static const _trimatrixKey = 'compare.trimatrixEnabled';
  static const _fastComparisonKey = 'compare.fastComparisonEnabled';
  static const _deltaEdgeToleranceKey = 'compare.deltaEdgeTolerancePx';

  static final ValueNotifier<CompareSettings> notifier =
      ValueNotifier<CompareSettings>(CompareSettings.defaults);

  static Future<CompareSettings> load() async {
    final prefs = await SharedPreferences.getInstance();
    final settings = CompareSettings(
      trimatrixEnabled: prefs.getBool(_trimatrixKey) ?? false,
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
    notifier.value = normalized;
  }

  // These fields belong to different sections of the settings screen.
  static Future<void> resetColorSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt(
        _deltaEdgeToleranceKey, CompareSettings.defaults.deltaEdgeTolerancePx);
    await load();
  }

  static Future<void> resetInspectionSettings() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(
        _fastComparisonKey, CompareSettings.defaults.fastComparisonEnabled);
    await prefs.setBool(
        _trimatrixKey, CompareSettings.defaults.trimatrixEnabled);
    await load();
  }

  static Future<void> reset() => save(CompareSettings.defaults);
}
