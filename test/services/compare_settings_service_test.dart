import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/services/compare_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('legacy settings keep edge tolerance and default to full comparison',
      () async {
    SharedPreferences.setMockInitialValues({'compare.deltaEdgeTolerancePx': 3});
    final settings = await CompareSettingsService.load();
    expect(settings.deltaEdgeTolerancePx, 3);
    expect(settings.fastComparisonEnabled, isFalse);
    expect(settings.trimatrixEnabled, isFalse);
    expect(settings.pixelStepFor(fullComparisonAllowed: true), 1);
    expect(settings.pixelStepFor(fullComparisonAllowed: false), 2);
  });

  test('fast mode persists independently of edge tolerance and resets safely',
      () async {
    SharedPreferences.setMockInitialValues({});
    await CompareSettingsService.save(CompareSettings.defaults.copyWith(
      deltaEdgeTolerancePx: 2,
      fastComparisonEnabled: true,
    ));
    var settings = await CompareSettingsService.load();
    expect(settings.fastComparisonEnabled, isTrue);
    expect(settings.deltaEdgeTolerancePx, 2);
    expect(settings.pixelStepFor(fullComparisonAllowed: true), 2);
    await CompareSettingsService.save(
        settings.copyWith(deltaEdgeTolerancePx: 5));
    settings = await CompareSettingsService.load();
    expect(settings.fastComparisonEnabled, isTrue);
    await CompareSettingsService.reset();
    settings = await CompareSettingsService.load();
    expect(settings.fastComparisonEnabled, isFalse);
    expect(settings.deltaEdgeTolerancePx, 4);
  });
  test('Trimatrix selection persists without erasing the fast pixel preference',
      () async {
    SharedPreferences.setMockInitialValues({});
    await CompareSettingsService.save(CompareSettings.defaults
        .copyWith(trimatrixEnabled: true, fastComparisonEnabled: true));
    var settings = await CompareSettingsService.load();
    expect(settings.trimatrixEnabled, isTrue);
    expect(settings.fastComparisonEnabled, isTrue);
    await CompareSettingsService.save(
        settings.copyWith(trimatrixEnabled: false));
    settings = await CompareSettingsService.load();
    expect(settings.trimatrixEnabled, isFalse);
    expect(settings.fastComparisonEnabled, isTrue);
    await CompareSettingsService.reset();
    expect((await CompareSettingsService.load()).trimatrixEnabled, isFalse);
  });
}
