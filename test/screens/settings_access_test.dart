import 'package:photo_compare/capabilities/storage/domain/cloud_file_sharing.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/auth/auth.dart';
import 'package:photo_compare/features/billing/billing.dart';
import 'package:photo_compare/features/chat/chat.dart';
import 'package:photo_compare/features/capture/capture.dart';
import 'package:photo_compare/features/color_analysis/color_analysis.dart';
import 'package:photo_compare/features/organization/organization.dart';
import 'package:photo_compare/screens/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/services/compare_settings_service.dart';
import 'package:photo_compare/services/calibration_settings_service.dart';

void main() {
  testWidgets('barcode settings persist both switches on reopening',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    Future<void> open(int section) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            key: ValueKey(section),
            initialSection: section,
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.personal(),
            accountProfileService: MockAccountProfileService(),
            onAccessChanged: () async {},
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    List<bool> values() => tester
        .widgetList<Switch>(find.byType(Switch))
        .map((s) => s.value)
        .toList();

    Future<void> saveAndReopen(int section) async {
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
      expect(find.text('Настройки сохранены'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await open(section);
    }

    await open(10);
    expect(values(), [false, false, false, true, true]);
    expect(find.text('Анализ штрихкодов'), findsOneWidget);
    expect(find.text('Сверять значение кода'), findsNothing);
    expect(find.byKey(const ValueKey('barcode-analysis-placeholder')),
        findsNothing);
    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();
    await saveAndReopen(10);
    expect(values(), [false, false, false, false, true]);
    var loaded = await CompareSettingsService.load();
    expect(loaded.barcodeEnabled, isFalse);
    expect(loaded.barcodeValueMatch, isTrue);

    await open(9);
    expect(values(), [true]);
    expect(find.text('Анализ штрихкодов'), findsNothing);
    expect(find.text('Мин.'), findsNothing);
    expect(find.text('Макс.'), findsNothing);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    await saveAndReopen(9);
    expect(values(), [false]);
    loaded = await CompareSettingsService.load();
    expect(loaded.barcodeEnabled, isFalse);
    expect(loaded.barcodeValueMatch, isFalse);

    await open(10);
    await tester.tap(find.byType(Switch).at(3));
    await tester.pumpAndSettle();
    await saveAndReopen(10);
    expect(values(), [false, false, false, true, true]);
    await CompareSettingsService.resetInspectionSettings();
    await CompareSettingsService.resetColorSettings();
    loaded = await CompareSettingsService.load();
    expect(loaded.barcodeEnabled, isTrue);
    expect(loaded.barcodeValueMatch, isFalse);
  });

  for (final allow in [false, true]) {
    testWidgets('cloud receiving email requires consent: $allow',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      final profile = _SharingProfile();
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SettingsScreen(
        entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
        organizationAccess: OrganizationAccess.personal(),
        historyOwnerId: 'pro-user',
        initialSection: 11,
        cloudStorage: _EmailCloud(),
        cloudSharingProfile: profile,
        onAccessChanged: () async {},
        onStorageChanged: () async {},
      ))));
      await tester.pumpAndSettle();
      await tester
          .ensureVisible(find.byKey(const ValueKey('check-supabase-storage')));
      await tester.tap(find.byKey(const ValueKey('check-supabase-storage')));
      await tester.pumpAndSettle();
      expect(profile.saved, isEmpty);
      expect(find.text('Google Drive подключён'), findsOneWidget);
      await tester.tap(allow
          ? find.byKey(const ValueKey('enable-cloud-group-files'))
          : find.text('Только хранение'));
      await tester.pumpAndSettle();
      expect(profile.saved, [allow ? 'drive-owner@example.invalid' : null]);
      final settings = await StorageSettingsService.load(
          scope: StorageSettingsScope.personal('pro-user'));
      expect(settings.primaryLocation, AssetStorageLocation.googleDrive);
    });
  }

  testWidgets('connecting personal cloud saves it immediately for chat',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    var changed = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SettingsScreen(
      entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
      organizationAccess: OrganizationAccess.personal(),
      historyOwnerId: 'pro-user',
      initialSection: 11,
      cloudStorage:
          MockCloudStorage(location: AssetStorageLocation.googleDrive),
      onAccessChanged: () async {},
      onStorageChanged: () async {
        changed++;
      },
    ))));
    await tester.pumpAndSettle();
    await tester
        .ensureVisible(find.byKey(const ValueKey('check-supabase-storage')));
    await tester.tap(find.byKey(const ValueKey('check-supabase-storage')));
    await tester.pumpAndSettle();
    final settings = await StorageSettingsService.load(
        scope: StorageSettingsScope.personal('pro-user'));
    expect(settings.primaryLocation, AssetStorageLocation.googleDrive);
    expect(changed, 1);
    expect(find.text('Облако доступно'), findsOneWidget);
  });

  for (final size in [const Size(1440, 1000), const Size(390, 844)]) {
    testWidgets('five settings groups and internal sections at $size',
        (tester) async {
      SharedPreferences.setMockInitialValues({});
      await tester.binding.setSurfaceSize(size);
      addTearDown(() => tester.binding.setSurfaceSize(null));
      Future<void> open(int section) async {
        await tester.pumpWidget(MaterialApp(
            home: Scaffold(
                body: SettingsScreen(
          key: ValueKey('initial-$section'),
          initialSection: section,
          entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
          organizationAccess: OrganizationAccess.personal(),
          accountProfileService: MockAccountProfileService(),
          onAccessChanged: () async {},
        ))));
        await tester.pumpAndSettle();
      }

      Finder group(int i) => find.byKey(ValueKey('settings-group-$i'));
      Finder tab(int i) => find.byKey(ValueKey('settings-tab-$i'));
      void expectSelected(int groupIndex, int? section) {
        for (var i = 0; i < 5; i++) {
          expect(tester.widget<Semantics>(group(i)).properties.selected,
              i == groupIndex);
        }
        if (section != null) {
          expect(tester.widget<ChoiceChip>(tab(section)).selected, isTrue);
        }
      }

      Future<void> tap(Finder finder) async {
        await tester.tap(finder);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      }

      await open(
          10); // Preserve the old initialSection for comparison settings.
      expect(
          find.byKey(ValueKey(size.width < 900
              ? 'settings-groups-mobile'
              : 'settings-groups-desktop')),
          findsOneWidget);
      for (var i = 0; i < 5; i++) {
        expect(group(i), findsOneWidget);
      }
      expect(group(5), findsNothing);
      expectSelected(3, 10);
      for (final i in [6, 7, 9, 10]) {
        expect(tab(i), findsOneWidget);
      }
      expect(tab(8), findsNothing);
      expect(find.text('Плотности'), findsNothing);
      expect(find.text('Быстрая проверка'), findsOneWidget);
      await tap(tab(6));
      expectSelected(3, 6);
      expect(find.text('Формула Delta E'), findsOneWidget);
      expect(find.text('Сбросить'), findsOneWidget);
      await tap(tab(7));
      expectSelected(3, 7);
      expect(find.text('Сбросить'), findsNothing);
      await tap(group(0));
      expectSelected(0, 0);
      for (var i = 0; i < 3; i++) {
        expect(tab(i), findsOneWidget);
      }
      await tap(tab(1));
      expectSelected(0, 1);
      await tap(group(1));
      expectSelected(1, null);
      expect(
          find.byKey(const ValueKey('settings-internal-tabs')), findsNothing);
      await open(8); // Legacy densities link redirects to print conditions.
      expectSelected(3, 7);
      expect(tab(8), findsNothing);
      expect(find.text('Условия печати'), findsAtLeastNWidgets(1));
      await open(4); // Preserve camera deep link and calibration tab.
      expectSelected(2, 4);
      expect(find.text('Профили камер'), findsOneWidget);
      await tap(tab(5));
      expectSelected(2, 5);
      expect(find.text('Калибровочные точки и лупа'), findsOneWidget);
      await open(11); // Existing storage deep link must not become group index.
      expectSelected(4, null);
      expect(find.text('Место хранения изображений'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('color settings show only functional controls and save them',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await CompareSettingsService.save(const CompareSettings(
      deltaEdgeTolerancePx: 4,
      fastComparisonEnabled: true,
      trimatrixEnabled: true,
    ));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SettingsScreen(
      initialSection: 6,
      entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
      organizationAccess: OrganizationAccess.personal(),
      accountProfileService: MockAccountProfileService(),
      onAccessChanged: () async {},
    ))));
    await tester.pumpAndSettle();
    for (final placeholder in [
      'Цветовой профиль пользователя',
      'ISO Coated v2 / FOGRA39',
      'PSO Coated v3 / FOGRA51',
      'Packaging board custom',
      'Film label custom',
      'Delta E норма',
      'Delta E внимание',
      'Серый баланс',
      'Порог пятен px',
      'Контроль точек CMYK',
    ]) {
      expect(find.text(placeholder), findsNothing);
    }
    expect(find.text('Формула Delta E'), findsOneWidget);
    expect(find.text('Апертура точки'), findsOneWidget);
    expect(find.text('Допуск контура Delta E'), findsOneWidget);
    await tester.tap(find.text(DeltaEFormula.ciede2000.label));
    await tester.tap(find.text(MeasurementAperture.mm5.label));
    tester.widget<Slider>(find.byType(Slider)).onChanged!(2);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Настройки сохранены'), findsOneWidget);
    final color = await ColorMeasurementSettingsService.load();
    expect(color.deltaEFormula, DeltaEFormula.ciede2000);
    expect(color.aperture, MeasurementAperture.mm5);
    final compare = await CompareSettingsService.load();
    expect(compare.deltaEdgeTolerancePx, 2);
    expect(compare.fastComparisonEnabled, isTrue);
    expect(compare.trimatrixEnabled, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('reset is scoped to the active settings section', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final scope = StorageSettingsScope.personal('reset-user');
    final cloud = StorageSettings.defaults.copyWith(
      primaryLocation: AssetStorageLocation.googleDrive,
      syncProtocolMetadata: true,
      syncPreviews: true,
      syncOriginals: true,
    );
    await StorageSettingsService.save(cloud, scope: scope);
    await CalibrationSettingsService.save(const CalibrationPointSettings(
        loupeEnabled: false, loupeZoom: 12, magnetMaxShiftPx: 6));
    await CameraCaptureSettingsService.save(const CameraCaptureSettings(
        lighting: CameraLighting.d50,
        opticalFilter: CameraOpticalFilter.polarizer));
    await ColorMeasurementSettingsService.save(const ColorMeasurementSettings(
        deltaEFormula: DeltaEFormula.ciede2000,
        aperture: MeasurementAperture.mm5));
    await CompareSettingsService.save(const CompareSettings(
        deltaEdgeTolerancePx: 1,
        fastComparisonEnabled: true,
        trimatrixEnabled: true,
        pdfProofEnabled: true,
        barcodeEnabled: false,
        barcodeValueMatch: false,
        ocrEnabled: false));
    var storageChanges = 0;
    Future<void> open(int section) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SettingsScreen(
        key: ValueKey(section),
        initialSection: section,
        entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
        organizationAccess: OrganizationAccess.personal(),
        historyOwnerId: 'reset-user',
        onAccessChanged: () async {},
        onStorageChanged: () async {
          storageChanges++;
        },
      ))));
      await tester.pumpAndSettle();
    }

    Future<void> reset() async {
      await tester.tap(find.text('Сбросить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Да'));
      await tester.pumpAndSettle();
    }

    Future<void> expectCloudAndCameraUnchanged() async {
      final storage = await StorageSettingsService.load(scope: scope);
      expect(storage.primaryLocation, cloud.primaryLocation);
      expect(storage.syncProtocolMetadata, cloud.syncProtocolMetadata);
      expect(storage.syncPreviews, cloud.syncPreviews);
      expect(storage.syncOriginals, cloud.syncOriginals);
      final camera = await CameraCaptureSettingsService.load();
      expect(camera.lighting, CameraLighting.d50);
      expect(camera.opticalFilter, CameraOpticalFilter.polarizer);
      expect(storageChanges, 0);
    }

    await open(6); // Color resets only formula, aperture and color tolerance.
    await reset();
    final color = await ColorMeasurementSettingsService.load();
    expect(
        color.deltaEFormula, ColorMeasurementSettings.defaults.deltaEFormula);
    expect(color.aperture, ColorMeasurementSettings.defaults.aperture);
    final comparison = await CompareSettingsService.load();
    expect(comparison.deltaEdgeTolerancePx,
        CompareSettings.defaults.deltaEdgeTolerancePx);
    expect(comparison.fastComparisonEnabled, isTrue);
    expect(comparison.trimatrixEnabled, isTrue);
    expect(comparison.pdfProofEnabled, isTrue);
    expect(comparison.barcodeEnabled, isFalse);
    expect(comparison.barcodeValueMatch, isFalse);
    expect(comparison.ocrEnabled, isFalse);
    expect((await CalibrationSettingsService.load()).loupeZoom, 12);
    await expectCloudAndCameraUnchanged();
    await CompareSettingsService.save(
        comparison.copyWith(deltaEdgeTolerancePx: 1));
    await open(5); // Calibration must not reset comparison or storage.
    await reset();
    final calibration = await CalibrationSettingsService.load();
    expect(calibration.loupeEnabled,
        CalibrationPointSettings.defaults.loupeEnabled);
    expect(calibration.loupeZoom, CalibrationPointSettings.defaults.loupeZoom);
    expect(calibration.magnetMaxShiftPx,
        CalibrationPointSettings.defaults.magnetMaxShiftPx);
    expect((await CompareSettingsService.load()).deltaEdgeTolerancePx, 1);
    expect((await CompareSettingsService.load()).trimatrixEnabled, isTrue);
    expect((await CompareSettingsService.load()).pdfProofEnabled, isTrue);
    await expectCloudAndCameraUnchanged();
    await open(10); // Inspection resets its switches, not the color tolerance.
    await reset();
    final inspection = await CompareSettingsService.load();
    expect(inspection.deltaEdgeTolerancePx, 1);
    expect(inspection.fastComparisonEnabled, isFalse);
    expect(inspection.trimatrixEnabled, isFalse);
    expect(inspection.pdfProofEnabled, isFalse);
    expect(inspection.barcodeEnabled, isTrue);
    expect(inspection.barcodeValueMatch, isFalse);
    expect(inspection.ocrEnabled, isTrue);
    await expectCloudAndCameraUnchanged();
    for (final section in [8, 9]) {
      await open(section);
      expect(find.text('Сбросить'), findsNothing);
    }
    // Only the storage section may deliberately reset its own scope.
    final otherScope = StorageSettingsScope.personal('other-user');
    await StorageSettingsService.save(cloud, scope: otherScope);
    await open(11);
    await reset();
    expect((await StorageSettingsService.load(scope: scope)).primaryLocation,
        AssetStorageLocation.device);
    expect(
        (await StorageSettingsService.load(scope: otherScope)).primaryLocation,
        AssetStorageLocation.googleDrive);
    expect(storageChanges, 1);
    expect((await CompareSettingsService.load()).deltaEdgeTolerancePx, 1);
    expect((await CameraCaptureSettingsService.load()).lighting,
        CameraLighting.d50);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inspection saves pixel and Trimatrix switches independently',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final usage = MockCheckUsageService(CheckUsageSnapshot(
        usageDateUtc: DateTime.utc(2026, 12, 28),
        used: 3,
        limit: 500,
        scope: 'personal'));
    Widget screen() => MaterialApp(
            home: Scaffold(
                body: SettingsScreen(
          initialSection: 10,
          organizationAccess: OrganizationAccess.personal(),
          checkUsageService: usage,
          onAccessChanged: () async {},
          entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
        )));
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('Быстрая проверка'), findsOneWidget);
    expect(find.byType(Switch), findsNWidgets(5));
    expect(tester.widget<Switch>(find.byType(Switch).first).value, isFalse);
    expect(find.text('Грубый уровень'), findsNothing);
    expect(find.text('Качество JPEG'), findsNothing);
    expect(find.text('AI заключение'), findsNothing);
    expect(find.text('Триматрикс'), findsOneWidget);
    expect(find.text('Цветопроба PDF'), findsOneWidget);
    expect(find.text('Анализ штрихкодов'), findsOneWidget);
    expect(find.text('Распознавание и сверка текста (OCR)'), findsOneWidget);
    final switches = find.byType(Switch);
    for (var i = 0; i < 3; i++) {
      expect(tester.widget<Switch>(switches.at(i)).value, isFalse);
    }
    expect(tester.widget<Switch>(switches.at(3)).value, isTrue);
    expect(tester.widget<Switch>(switches.at(4)).value, isTrue);
    await tester.tap(switches.at(2));
    await tester.pumpAndSettle();
    final beforeSave = await CompareSettingsService.load();
    expect(beforeSave.fastComparisonEnabled, isFalse);
    expect(beforeSave.trimatrixEnabled, isFalse);
    expect(beforeSave.pdfProofEnabled, isFalse);
    await tester.tap(switches.at(1));
    await tester.pumpAndSettle();
    expect(
        find.text(
            'Работает Триматрикс. Настройка быстрой проверки не применяется.'),
        findsOneWidget);
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    final saved = await CompareSettingsService.load();
    expect(saved.fastComparisonEnabled, isTrue);
    expect(saved.trimatrixEnabled, isTrue);
    expect(saved.pdfProofEnabled, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      expect(tester.widget<Switch>(switches.at(i)).value, isTrue);
    }
    await tester.tap(switches.at(2));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    final disabled = await CompareSettingsService.load();
    expect(disabled.fastComparisonEnabled, isTrue);
    expect(disabled.trimatrixEnabled, isTrue);
    expect(disabled.pdfProofEnabled, isFalse);
    expect(disabled.barcodeEnabled, isTrue);
    expect(disabled.ocrEnabled, isTrue);
    expect(usage.snapshot.used, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('OCR switch is paid-only, persists and preserves other settings',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const label = 'Распознавание и сверка текста (OCR)';

    Future<void> open(EntitlementSnapshot entitlements) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            initialSection: 10,
            entitlements: entitlements,
            organizationAccess: OrganizationAccess.personal(),
            accountProfileService: MockAccountProfileService(),
            onAccessChanged: () async {},
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> save() async {
      await tester.tap(find.text('Сохранить'));
      await tester.pumpAndSettle();
    }

    final pro = EntitlementSnapshot.forPlan(PlanTier.pro);
    await open(pro);
    expect(find.text(label), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch).last).value, isTrue);
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    await save();
    expect((await CompareSettingsService.load()).ocrEnabled, isFalse);
    await open(pro);
    expect(tester.widget<Switch>(find.byType(Switch).last).value, isFalse);

    for (final free in [
      EntitlementSnapshot.forPlan(PlanTier.free),
      EntitlementSnapshot.legacyCompatible(),
    ]) {
      await open(free);
      expect(find.text(label), findsNothing);
      expect(find.byType(Switch), findsNWidgets(4));
      await tester.tap(find.text('Сбросить'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Да'));
      await tester.pumpAndSettle();
      expect((await CompareSettingsService.load()).ocrEnabled, isFalse);
    }

    await open(EntitlementSnapshot.forPlan(PlanTier.enterprise));
    expect(find.text(label), findsOneWidget);
    expect(tester.widget<Switch>(find.byType(Switch).last).value, isFalse);
    await tester.tap(find.byType(Switch).last);
    await tester.pumpAndSettle();
    await save();
    final saved = await CompareSettingsService.load();
    expect(saved.ocrEnabled, isTrue);
    expect(saved.barcodeEnabled, isTrue);
    expect(saved.barcodeValueMatch, isTrue);
    expect(saved.pdfProofEnabled, isFalse);
    expect(saved.trimatrixEnabled, isFalse);
    expect(saved.fastComparisonEnabled, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'camera section directly shows profiles without an extra opening step',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SettingsScreen(
      initialSection: 4,
      organizationAccess: OrganizationAccess.personal(),
      onAccessChanged: () async {},
      entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Профили камер'), findsOneWidget);
    expect(find.text('Создать профиль'), findsOneWidget);
    expect(find.text('Открыть профили камер'), findsNothing);
    await tester.tap(find.text('Создать профиль'));
    await tester.pumpAndSettle();
    expect(find.text('Название профиля'), findsOneWidget);
    await tester.enterText(
        find.widgetWithText(TextField, 'Название профиля'), 'Стенд');
    await tester.tap(find.byKey(const ValueKey('settings-group-3')));
    await tester.pumpAndSettle();
    expect(find.text('Изменения не сохранены'), findsOneWidget);
    await tester.tap(find.text('Продолжить заполнение'));
    await tester.pumpAndSettle();
    expect(find.text('Стенд'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('owner adds a nickname to the current account profile',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final profileService = MockAccountProfileService(
      profile: const AccountProfile(
        userId: 'owner-1',
        email: 'owner@example.com',
        nickname: '',
      ),
    );
    var refreshCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.owner,
            ),
            accountProfileService: profileService,
            onAccessChanged: () async => refreshCount++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Аккаунт'));
    await tester.pumpAndSettle();
    expect(find.text('owner@example.com'), findsOneWidget);
    expect(find.text('Сбросить'), findsNothing);
    expect(find.text('Пароль'), findsNothing);
    expect(find.text('Изменить пароль'), findsOneWidget);
    expect(find.text('Синхронизация'), findsNothing);

    await tester.enterText(
      find.widgetWithText(TextField, 'Ник'),
      'Owner_Vesna',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Имя'),
      'Олег',
    );
    await tester.tap(find.text('Сохранить изменения'));
    await tester.pumpAndSettle();

    expect(profileService.profile.nickname, 'owner_vesna');
    expect(profileService.profile.displayName, 'Олег');
    expect(profileService.saveCount, 1);
    expect(refreshCount, 1);
    expect(find.text('Профиль сохранён'), findsOneWidget);
  });

  testWidgets('account section exposes an explicit sign out action',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var signedOut = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
            accountProfileService: MockAccountProfileService(
              profile: const AccountProfile(
                userId: 'user-1',
                email: 'user@example.com',
                nickname: 'user_one',
              ),
            ),
            onAccessChanged: () async {},
            onSignOut: () async => signedOut = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Аккаунт'));
    await tester.pumpAndSettle();

    expect(find.text('Файл'), findsNothing);
    expect(find.text('Профили'), findsNothing);
    expect(find.text('Сохранить изменения'), findsOneWidget);
    expect(find.text('Изменить пароль'), findsOneWidget);
    expect(find.text('Выйти'), findsOneWidget);
    final saveButton = tester.widget<FilledButton>(
      find.byKey(const ValueKey('save-account-profile')),
    );
    expect(saveButton.onPressed, isNull);
    final signOut = find.byKey(const ValueKey('sign-out-account'));
    expect(signOut, findsOneWidget);
    await tester.ensureVisible(signOut);
    await tester.tap(signOut);
    await tester.pump();
    expect(signedOut, isTrue);
  });

  testWidgets('account section changes workspace without signing out',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1200, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var workspaceChanged = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.personal(),
            accountProfileService: MockAccountProfileService(
              profile: const AccountProfile(
                userId: 'user-1',
                email: 'user@example.com',
                nickname: 'user_one',
              ),
            ),
            onAccessChanged: () async {},
            onChangeWorkspace: () async => workspaceChanged = true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Аккаунт'));
    await tester.pumpAndSettle();

    final changeWorkspace = find.byKey(
      const ValueKey('change-workspace'),
    );
    expect(changeWorkspace, findsOneWidget);
    await tester.ensureVisible(changeWorkspace);
    await tester.tap(changeWorkspace);
    await tester.pump();

    expect(workspaceChanged, isTrue);
  });

  testWidgets('user confirms the current password before changing it',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final profileService = MockAccountProfileService(
      profile: const AccountProfile(
        userId: 'user-1',
        email: 'user@example.com',
        nickname: 'user_one',
        displayName: 'Ира',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
            accountProfileService: profileService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Аккаунт'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('open-password-change')));
    await tester.pumpAndSettle();

    final passwordFields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextField),
    );
    expect(passwordFields, findsNWidgets(3));
    expect(find.byTooltip('Показать пароль'), findsNWidgets(3));

    await tester.enterText(passwordFields.at(0), 'current-password');
    await tester.enterText(passwordFields.at(1), 'new-password-123');
    await tester.enterText(passwordFields.at(2), 'different-password');
    await tester.tap(find.byKey(const ValueKey('password-change-submit')));
    await tester.pumpAndSettle();

    expect(find.text('Новые пароли не совпадают.'), findsOneWidget);
    expect(profileService.passwordChangeCount, 0);

    await tester.enterText(passwordFields.at(2), 'new-password-123');
    await tester.pump();
    expect(find.text('Новые пароли не совпадают.'), findsNothing);
    expect(find.text('Пароли совпадают.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('password-change-submit')));
    await tester.pumpAndSettle();

    expect(profileService.passwordChangeCount, 1);
    expect(profileService.lastCurrentPassword, 'current-password');
    expect(profileService.lastNewPassword, 'new-password-123');
    expect(find.text('Пароль изменён'), findsOneWidget);
  });

  testWidgets('shows effective server plan, role, and capabilities',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot(
              plan: PlanTier.pro,
              personalPlan: PlanTier.free,
              scope: EntitlementScope.organization,
              organizationId: 'organization-1',
              capabilities:
                  EntitlementSnapshot.forPlan(PlanTier.pro).capabilities,
              limits: EntitlementSnapshot.forPlan(PlanTier.pro).limits,
            ),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.employee,
            ),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Текущий доступ'), findsOneWidget);
    expect(find.text('Личный план'), findsWidgets);
    expect(find.text('Рабочий план'), findsWidgets);
    expect(find.text('Старт'), findsWidgets);
    expect(find.text('Pro'), findsWidgets);
    expect(find.text('Сотрудник'), findsWidgets);
    expect(find.text('vesna'), findsOneWidget);
    expect(find.text('Точная Delta E'), findsOneWidget);
    expect(find.text('Функции в конкретной работе'), findsOneWidget);
    expect(find.text('Представитель заказчика'), findsOneWidget);
    expect(find.text('Дизайнер'), findsOneWidget);
    expect(find.text('Специалист проверки'), findsOneWidget);
    expect(find.text('Мест в команде'), findsOneWidget);
    expect(find.text('Представителей заказчиков'), findsOneWidget);
    expect(find.text('20'), findsNWidgets(2));
    expect(find.text('Тестирование доступа'), findsNothing);
    expect(find.text('Обновить права с сервера'), findsNothing);
    expect(find.text('Сбросить'), findsNothing);
    expect(find.text('Сохранить'), findsNothing);
  });

  testWidgets('shows why an expired Pro workspace uses Free capabilities',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final expiredAccess = EntitlementSnapshot.forPlan(PlanTier.free).copyWith(
      configuredPlan: PlanTier.pro,
      personalPlan: PlanTier.pro,
      scope: EntitlementScope.organization,
      organizationId: 'organization-1',
      validUntil: DateTime.utc(2026, 7, 30),
      subscriptionStatus: 'active',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: expiredAccess,
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.owner,
            ),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Рабочий план'), findsOneWidget);
    expect(find.text('Тариф по подписке'), findsOneWidget);
    expect(find.text('30.07.2026'), findsNothing);
    expect(find.textContaining('истёк 30.07.2026'), findsOneWidget);
    expect(
      find.textContaining('применяются возможности тарифа «Старт»'),
      findsOneWidget,
    );
  });

  testWidgets('shows honest storage provider status without fake sync',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            cloudStorage: MockCloudStorage(),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Хранение'));
    await tester.pumpAndSettle();

    expect(find.text('Место хранения изображений'), findsOneWidget);
    expect(find.text('На этом устройстве'), findsNothing);
    expect(find.text('Облако Trimatrix'), findsWidgets);
    expect(find.text('Google Drive'), findsNothing);
    expect(find.text('Сервер организации'), findsNothing); // Enterprise only.
    expect(find.text('Синхронизация с сервером'), findsNothing);

    await tester.tap(
      find.byKey(const ValueKey('check-supabase-storage')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Облако доступно'), findsOneWidget);
    await tester.tap(find.text('ОК'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Подключено: mock-account'), findsOneWidget);

    await tester.tap(find.text('Облако Trimatrix').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить').last);
    await tester.pumpAndSettle();

    expect(
      find.textContaining('Новые протоколы, эталоны'),
      findsOneWidget,
    );
    final settings = await StorageSettingsService.load(
      scope: StorageSettingsScope.organization('organization-1'),
    );
    expect(settings.primaryLocation, AssetStorageLocation.supabaseStorage);
    expect(settings.syncProtocolMetadata, isTrue);
    expect(settings.syncPreviews, isTrue);
    expect(settings.syncOriginals, isTrue);
  });

  testWidgets('owner prepares and sends an organization invitation',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService();
    final customerService = MockCustomerDirectoryService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService: service,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('team-draft-row')), findsOneWidget);
    expect(find.text('Сохранить'), findsNothing);

    final fields = find.descendant(
      of: find.byKey(const ValueKey('team-draft-row')),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'ivan@example.com');
    await tester.enterText(fields.at(1), 'printer_ivan');
    await tester.enterText(fields.at(2), 'Иван Иванов');
    await tester.tap(find.byKey(const ValueKey('team-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить сотрудника'));
    await tester.pumpAndSettle();

    expect(service.lastInvitation?.email, 'ivan@example.com');
    expect(service.lastInvitation?.nickname, 'printer_ivan');
    expect(service.lastInvitation?.role, OrganizationRole.employee);
    expect(
      service.lastInvitation?.functions,
      contains(OrganizationMemberFunction.inspectionSpecialist),
    );
  });

  testWidgets('owner invites a customer representative from customers tab',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService();
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'CLIENT-1',
          name: 'Заказчик 1',
          active: true,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService: service,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('add-representative-customer-1')),
    );
    await tester.pumpAndSettle();
    expect(find.text('новый представитель'), findsOneWidget);
    final invitationFields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    expect(invitationFields, findsNWidgets(3));
    await tester.enterText(invitationFields.at(0), 'client@example.com');
    await tester.enterText(invitationFields.at(1), 'client_user');
    await tester.enterText(invitationFields.at(2), 'Представитель');
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить представителя'));
    await tester.pumpAndSettle();

    expect(service.lastInvitation?.role, OrganizationRole.customer);
    expect(service.lastInvitation?.nickname, 'client_user');
    expect(service.lastInvitation?.customerId, 'customer-1');
  });

  testWidgets('customer seat limit keeps representative draft values',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService(
      invitationError: const OrganizationInvitationException(
        code: 'customer_seat_limit',
        message: 'invitation_customer_seat_limit',
      ),
    );
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'C-0001',
          name: 'Заказчик 1',
          active: true,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: service,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('add-representative-customer-1')),
    );
    await tester.pumpAndSettle();

    var fields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'limit@example.com');
    await tester.enterText(fields.at(1), 'limit_customer');
    await tester.enterText(fields.at(2), 'Лимит Тест');
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить представителя'));
    await tester.pumpAndSettle();

    expect(find.text('Приглашение не отправлено'), findsOneWidget);
    expect(
      find.textContaining(
        'Достигнут лимит представителей заказчиков текущего плана.',
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('ОК'));
    await tester.pumpAndSettle();
    fields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    expect(tester.widget<TextField>(fields.at(0)).controller?.text,
        'limit@example.com');
    expect(tester.widget<TextField>(fields.at(1)).controller?.text,
        'limit_customer');
    expect(
        tester.widget<TextField>(fields.at(2)).controller?.text, 'Лимит Тест');
    expect(find.text('новый представитель'), findsOneWidget);
  });

  testWidgets('known full customer pool stops before saving or inviting',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'customer-member-1',
          userId: 'customer-user-1',
          email: 'existing@example.com',
          nickname: 'existing_customer',
          displayName: 'Существующий представитель',
          role: OrganizationRole.customer,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );
    final customerService = MockCustomerDirectoryService();
    final limitedEntitlements =
        EntitlementSnapshot.forPlan(PlanTier.pro).copyWith(limits: const {
      UsageLimit.checksPerDay: 500,
      UsageLimit.savedReferences: 50,
      UsageLimit.organizationSeats: 20,
      UsageLimit.customerRepresentativeSeats: 1,
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: limitedEntitlements,
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: service,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    final fields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    await tester.enterText(fields.at(0), 'Новый заказчик');
    await tester.enterText(fields.at(1), 'new@example.com');
    await tester.enterText(fields.at(2), 'new_customer');
    await tester.enterText(fields.at(3), 'Новый представитель');
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить представителя'));
    await tester.pumpAndSettle();

    expect(find.text('Нет свободных мест для представителей'), findsOneWidget);
    expect(find.textContaining('Использовано 1 из 1'), findsOneWidget);
    expect(customerService.savedCustomer, isNull);
    expect(service.lastInvitation, isNull);
  });

  testWidgets('display label reuses a customer instead of creating a duplicate',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService();
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-2',
          organizationId: 'organization-1',
          code: 'C-0002',
          name: 'VESNA-CLIENT-OTHER',
          active: true,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    final customerFields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    await tester.enterText(
      customerFields.at(0),
      'C-0002 — VESNA-CLIENT-OTHER',
    );
    await tester.enterText(customerFields.at(1), 'sergey@example.com');
    await tester.enterText(customerFields.at(2), 'vesna_customer_test3');
    await tester.enterText(customerFields.at(3), 'Сергей');
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить представителя'));
    await tester.pumpAndSettle();

    expect(customerService.savedCustomer, isNull);
    expect(organizationService.lastInvitation?.customerId, 'customer-2');
  });

  testWidgets('shows one customer row for each representative', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'C-0001',
          name: 'Типография Весна',
          active: true,
          representatives: const [
            OrganizationCustomerRepresentative(
              userId: 'representative-1',
              email: 'one@example.com',
              nickname: 'client_one',
              displayName: 'Первый представитель',
              pending: false,
            ),
            OrganizationCustomerRepresentative(
              invitationId: 'invitation-2',
              email: 'two@example.com',
              nickname: 'client_two',
              displayName: 'Второй представитель',
              pending: true,
            ),
          ],
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService:
                MockOrganizationAdministrationService(),
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Типография Весна'), findsNWidgets(2));
    expect(find.text('Первый представитель'), findsOneWidget);
    expect(find.text('Второй представитель'), findsOneWidget);
    expect(find.text('активен'), findsWidgets);
    expect(find.text('ожидает регистрации'), findsOneWidget);
  });

  testWidgets('administrator corrects an active representative display name',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'C-0001',
          name: 'Типография',
          active: true,
          representatives: const [
            OrganizationCustomerRepresentative(
              userId: 'representative-1',
              email: 'client@example.com',
              nickname: 'client_one',
              displayName: 'Анна',
              pending: false,
            ),
          ],
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService:
                MockOrganizationAdministrationService(),
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с заказчиком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить представителя'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const ValueKey('customer-representative-display-name')),
      'Ира',
    );
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(customerService.updatedRepresentative?.customerId, 'customer-1');
    expect(customerService.updatedRepresentative?.userId, 'representative-1');
    expect(customerService.updatedRepresentative?.invitationId, isNull);
    expect(customerService.updatedRepresentative?.email, 'client@example.com');
    expect(customerService.updatedRepresentative?.nickname, 'client_one');
    expect(customerService.updatedRepresentative?.displayName, 'Ира');
  });

  testWidgets('administrator corrects and resends a pending representative',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService();
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'C-0001',
          name: 'Типография',
          active: true,
          representatives: const [
            OrganizationCustomerRepresentative(
              invitationId: 'invitation-1',
              email: 'wrong@example.com',
              nickname: 'wrong_name',
              displayName: 'Анна',
              pending: true,
            ),
          ],
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с заказчиком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить представителя'));
    await tester.pumpAndSettle();

    final editableFields = find.descendant(
      of: find.byType(AlertDialog),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(editableFields.at(0), 'ira@example.com');
    await tester.enterText(editableFields.at(1), 'client_ira');
    await tester.enterText(editableFields.at(2), 'Ира');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();

    expect(customerService.updatedRepresentative?.invitationId, 'invitation-1');
    expect(customerService.updatedRepresentative?.email, 'ira@example.com');
    expect(customerService.updatedRepresentative?.nickname, 'client_ira');
    expect(customerService.updatedRepresentative?.displayName, 'Ира');
    expect(organizationService.lastInvitation?.email, 'ira@example.com');
    expect(organizationService.lastInvitation?.nickname, 'client_ira');
    expect(organizationService.lastInvitation?.customerId, 'customer-1');
  });

  testWidgets('owner links an existing customer account from the row menu',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'customer-member-1',
          userId: 'customer-user-1',
          email: 'customer@example.com',
          nickname: 'employee_test3',
          displayName: 'Тестовый заказчик',
          role: OrganizationRole.customer,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'CLIENT-1',
          name: 'Заказчик 1',
          active: true,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с заказчиком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать зарегистрированного'));
    await tester.pumpAndSettle();
    expect(find.text('employee_test3'), findsOneWidget);
    await tester.tap(find.text('Подключить'));
    await tester.pumpAndSettle();

    expect(customerService.savedCustomer?.customerId, 'customer-1');
    expect(customerService.savedCustomer?.customerUserId, 'customer-user-1');
  });

  testWidgets('owner can restore an archived customer', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'archived-customer',
          organizationId: 'organization-1',
          code: 'OLD',
          name: 'Архивный заказчик',
          active: false,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService:
                MockOrganizationAdministrationService(),
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Архивный заказчик'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('show-archived-customers')));
    await tester.pumpAndSettle();
    expect(find.textContaining('Архивный заказчик'), findsOneWidget);
    await tester.tap(find.byTooltip('Действия с заказчиком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Восстановить из архива'));
    await tester.pumpAndSettle();

    expect(customerService.restoredCustomerId, 'archived-customer');
  });

  testWidgets('owner changes an active employee role to administrator',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'employee-1',
          userId: 'employee-1',
          email: 'ivan@example.com',
          nickname: 'printer_ivan',
          displayName: 'Иван',
          role: OrganizationRole.employee,
          functions: const {
            OrganizationMemberFunction.inspectionSpecialist,
          },
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService: service,
            customerDirectoryService: MockCustomerDirectoryService(),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Действия с участником'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить роль и функции'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-edit-role')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Администратор').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('team-edit-save')));
    await tester.pumpAndSettle();

    expect(service.lastMemberUpdate?.organizationId, 'organization-1');
    expect(service.lastMemberUpdate?.userId, 'employee-1');
    expect(service.lastMemberUpdate?.role, OrganizationRole.admin);
  });

  testWidgets('administrator cannot change another administrator',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'admin-2',
          userId: 'admin-2',
          email: 'admin@example.com',
          nickname: 'admin_two',
          displayName: 'Администратор 2',
          role: OrganizationRole.admin,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
        OrganizationParticipant(
          id: 'employee-1',
          userId: 'employee-1',
          email: 'ivan@example.com',
          nickname: 'printer_ivan',
          displayName: 'Иван',
          role: OrganizationRole.employee,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: service,
            customerDirectoryService: MockCustomerDirectoryService(),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();

    final adminActions = find.descendant(
      of: find.byKey(const ValueKey('team-row-admin-2')),
      matching: find.byWidgetPredicate((widget) => widget is PopupMenuButton),
    );
    final employeeActions = find.descendant(
      of: find.byKey(const ValueKey('team-row-employee-1')),
      matching: find.byWidgetPredicate((widget) => widget is PopupMenuButton),
    );
    final adminButton = tester.widget(adminActions) as dynamic;
    final employeeButton = tester.widget(employeeActions) as dynamic;
    expect(adminButton.enabled, false);
    expect(employeeButton.enabled, true);
  });

  testWidgets('administrator adds a customer with an automatic code',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'employee-1',
          userId: 'employee-1',
          email: 'employee@example.com',
          nickname: 'employee_one',
          displayName: 'Сотрудник',
          role: OrganizationRole.employee,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );
    final customerService = MockCustomerDirectoryService(
      requireExplicitCode: true,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('customer-draft-row')), findsOneWidget);

    final customerFields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    expect(customerFields, findsNWidgets(4));
    await tester.enterText(customerFields.at(0), 'Типография Весна');
    await tester.enterText(customerFields.at(1), 'client@example.com');
    await tester.enterText(customerFields.at(2), 'client_one');
    await tester.enterText(customerFields.at(3), 'Представитель');
    await tester.tap(
      find.byKey(const ValueKey('customer-responsible-select')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('employee_one').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить представителя'));
    await tester.pumpAndSettle();

    expect(customerService.savedCustomer?.code, 'C-0001');
    expect(customerService.savedCustomer?.name, 'Типография Весна');
    expect(customerService.savedCustomer?.managerUserId, 'employee-1');
    expect(organizationService.lastInvitation?.email, 'client@example.com');
    expect(organizationService.lastInvitation?.nickname, 'client_one');
    expect(organizationService.lastInvitation?.role, OrganizationRole.customer);
    expect(
      organizationService.lastInvitation?.customerId,
      'mock-customer-1',
    );
    expect(
      customerService.savedCustomer?.organizationId,
      'organization-1',
    );
  });

  testWidgets('administrator saves a customer without a representative',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService();
    final customerService = MockCustomerDirectoryService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    final customerFields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    await tester.enterText(customerFields.at(0), 'Заказчик без кабинета');
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранить без представителя'));
    await tester.pumpAndSettle();

    expect(customerService.savedCustomer?.name, 'Заказчик без кабинета');
    expect(organizationService.lastInvitation, isNull);
  });

  testWidgets('customer request links an exact existing customer in one tap',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'C-0001',
          name: 'VESNA-CLIENT-TEST',
          active: true,
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
      requests: [
        OrganizationCustomerRequest(
          id: 'request-1',
          organizationId: 'organization-1',
          requestedName: 'VESNA-CLIENT-TEST',
          workNumber: 'VESNA-CHAT-TEST-001',
          createdAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService:
                MockOrganizationAdministrationService(),
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    expect(find.text('Связать с созданным'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('resolve-customer-request-request-1')),
    );
    await tester.pumpAndSettle();

    expect(customerService.resolvedRequest?.requestId, 'request-1');
    expect(customerService.resolvedRequest?.customerId, 'customer-1');
    expect(find.text('Связать с созданным'), findsNothing);
  });

  testWidgets('customer request prefills combined creation and invitation',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'employee-1',
          userId: 'employee-1',
          email: 'employee@example.com',
          nickname: 'employee_one',
          displayName: 'Сотрудник',
          role: OrganizationRole.employee,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );
    final customerService = MockCustomerDirectoryService(
      requireExplicitCode: true,
      requests: [
        OrganizationCustomerRequest(
          id: 'request-1',
          organizationId: 'organization-1',
          requestedName: 'Новый заказчик',
          workNumber: 'WORK-1',
          requestedByUserId: 'employee-1',
          createdAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();

    expect(find.text('Заполнить данные'), findsOneWidget);
    await tester.tap(
      find.byKey(const ValueKey('resolve-customer-request-request-1')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Данные заявки заполнены'), findsOneWidget);
    await tester.tap(find.text('ОК'));
    await tester.pumpAndSettle();
    final customerFields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    expect(
      tester.widget<TextField>(customerFields.at(0)).controller?.text,
      'Новый заказчик',
    );
    await tester.enterText(customerFields.at(1), 'new@example.com');
    await tester.enterText(customerFields.at(2), 'new_customer');
    await tester.enterText(customerFields.at(3), 'Новый представитель');
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Пригласить представителя'));
    await tester.pumpAndSettle();

    expect(customerService.savedCustomer?.code, 'C-0001');
    expect(customerService.savedCustomer?.name, 'Новый заказчик');
    expect(customerService.savedCustomer?.managerUserId, 'employee-1');
    expect(customerService.resolvedRequest?.requestId, 'request-1');
    expect(organizationService.lastInvitation?.email, 'new@example.com');
    expect(organizationService.lastInvitation?.customerId, 'mock-customer-1');
  });

  testWidgets('customer edit tolerates an unavailable linked participant',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final organizationService = MockOrganizationAdministrationService(
      participants: [
        OrganizationParticipant(
          id: 'customer-member-1',
          userId: 'customer-user-1',
          email: 'customer@example.com',
          nickname: 'customer_one',
          displayName: 'Заказчик',
          role: OrganizationRole.customer,
          functions: const {},
          status: OrganizationParticipantStatus.active,
          emailSent: true,
          createdAt: DateTime.utc(2026),
        ),
      ],
    );
    final customerService = MockCustomerDirectoryService(
      customers: [
        OrganizationCustomer(
          id: 'customer-1',
          organizationId: 'organization-1',
          code: 'TEST',
          name: 'Тестовый заказчик',
          active: true,
          customerUserId: 'unavailable-user',
          customerUserNickname: 'old_customer',
          createdAt: DateTime.utc(2026),
          updatedAt: DateTime.utc(2026),
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.owner,
            ),
            organizationAdministrationService: organizationService,
            customerDirectoryService: customerService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    expect(find.text('Тестовый заказчик'), findsNothing);
    await tester.tap(find.text('Заказчики'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byTooltip('Действия с заказчиком'));
    await tester.tap(find.byTooltip('Действия с заказчиком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Изменить заказчика'));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    final draftFields = find.descendant(
      of: find.byKey(const ValueKey('customer-draft-row')),
      matching: find.byType(TextField),
    );
    expect(
      tester.widget<TextField>(draftFields.at(0)).controller?.text,
      'Тестовый заказчик',
    );
    await tester.tap(find.byKey(const ValueKey('customer-draft-actions')));
    await tester.pumpAndSettle();
    expect(find.text('Сохранить изменения'), findsOneWidget);
  });

  testWidgets('personal Pro uses equal groups instead of corporate roles',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SettingsScreen(
      initialSection: 3,
      entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
      organizationAccess: OrganizationAccess.personal(),
      onAccessChanged: () async {},
    ))));
    await tester.pumpAndSettle();
    expect(find.text('Группы Pro'), findsOneWidget);
    expect(find.text('Создать организацию'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Enterprise user creates an organization and becomes owner',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = MockOrganizationAdministrationService();
    var accessRefreshes = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.enterprise),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: null,
              role: OrganizationRole.personal,
            ),
            organizationAdministrationService: service,
            onAccessChanged: () async => accessRefreshes++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    expect(find.text('Создание организации'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'Trimatrix Test Print');
    await tester.tap(find.text('Создать организацию'));
    await tester.pumpAndSettle();

    expect(service.lastCreatedOrganizationName, 'Trimatrix Test Print');
    expect(accessRefreshes, 1);
  });

  testWidgets('owner activates an organization plan from billing settings',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final paymentService = MockPaymentService(
      profile: const BillingProfile(
        billingEmail: 'billing@vesna.example',
        legalName: 'Vesna',
      ),
    );
    var refreshCount = 0;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.free),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.owner,
            ),
            paymentService: paymentService,
            onAccessChanged: () async => refreshCount++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Тариф и оплата'));
    await tester.pumpAndSettle();
    expect(find.text('Тариф организации'), findsOneWidget);
    expect(find.text('29 €'), findsOneWidget);
    expect(
      find.widgetWithText(TextField, 'Номер карты'),
      findsNothing,
    );
    expect(find.widgetWithText(TextField, 'CVV'), findsNothing);

    await tester.tap(find.text('Год'));
    await tester.pumpAndSettle();
    expect(find.text('290 €'), findsOneWidget);

    await tester.tap(find.text('Активировать тестовую подписку'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Да'));
    await tester.pumpAndSettle();

    expect(paymentService.lastScope, BillingScope.organization);
    expect(paymentService.lastOrganizationId, 'organization-1');
    expect(paymentService.lastActivation?.period, BillingPeriod.year);
    expect(refreshCount, 1);
    expect(find.text('Тариф активирован'), findsOneWidget);
  });

  testWidgets('administrator cannot manage the organization subscription',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final paymentService = MockPaymentService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.admin,
            ),
            paymentService: paymentService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Тариф и оплата'));
    await tester.pumpAndSettle();

    expect(find.text('Тариф организации'), findsNothing);
    expect(find.textContaining('управляет только владелец'), findsOneWidget);
    expect(find.text('Активировать тестовую подписку'), findsNothing);
    expect(find.text('Сохранить реквизиты'), findsNothing);
    expect(find.text('Выбор подписки'), findsNothing);
    expect(paymentService.lastScope, isNull);
    expect(paymentService.lastOrganizationId, isNull);
  });

  testWidgets('access shows shared server check usage for the organization',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final usageService = MockCheckUsageService(
      CheckUsageSnapshot(
        usageDateUtc: DateTime.utc(2026, 9, 12),
        used: 3,
        limit: 500,
        scope: 'organization',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro).copyWith(
              scope: EntitlementScope.organization,
              organizationId: 'organization-1',
            ),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.admin,
            ),
            checkUsageService: usageService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Использовано сегодня'), findsOneWidget);
    expect(find.text('3 из 500'), findsOneWidget);
  });

  testWidgets('opening access again refreshes check usage from the server',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final usageService = MockCheckUsageService(
      CheckUsageSnapshot(
        usageDateUtc: DateTime.utc(2026, 9, 13),
        used: 0,
        limit: 500,
        scope: 'organization',
      ),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro).copyWith(
              scope: EntitlementScope.organization,
              organizationId: 'organization-1',
            ),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'vesna',
              role: OrganizationRole.admin,
            ),
            checkUsageService: usageService,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('0 из 500'), findsOneWidget);
    usageService.snapshot = CheckUsageSnapshot(
      usageDateUtc: DateTime.utc(2026, 9, 13),
      used: 1,
      limit: 500,
      scope: 'organization',
    );

    await tester.tap(find.text('Доступ'));
    await tester.pumpAndSettle();

    expect(usageService.loadCalls, 2);
    expect(find.text('1 из 500'), findsOneWidget);
  });

  testWidgets('administrator creates a chat team in organization settings',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1100));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final chatRepository = MockChatRepository(
      currentUserId: 'admin-1',
      contacts: const [
        ChatContact(
          userId: 'employee-1',
          displayName: 'Маша',
          nickname: 'masha_check',
          roleLabel: 'Сотрудник',
          canAddToTeam: true,
        ),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              role: OrganizationRole.admin,
            ),
            organizationAdministrationService:
                MockOrganizationAdministrationService(),
            customerDirectoryService: MockCustomerDirectoryService(),
            chatRepository: chatRepository,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Организация').first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Команды чата'));
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('settings-create-chat-team')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('settings-chat-team-name')),
      'Смена тест',
    );
    await tester.tap(
      find.byKey(const ValueKey('settings-chat-team-member-employee-1')),
    );
    await tester.tap(
      find.byKey(const ValueKey('settings-save-chat-team')),
    );
    await tester.pumpAndSettle();

    expect(find.text('Смена тест'), findsOneWidget);
    expect(
      chatRepository.threads
          .where((thread) => thread.kind == ChatThreadKind.team)
          .single
          .title,
      'Смена тест',
    );
  });
}

class _SharingProfile implements CloudSharingProfile {
  final saved = <String?>[];
  @override
  Future<String?> loadEmail() async => null;
  @override
  Future<void> publishEmail(String? email) async {
    saved.add(email);
  }
}

class _EmailCloud extends MockCloudStorage {
  _EmailCloud() : super(location: AssetStorageLocation.googleDrive);
  @override
  Future<CloudConnection> connect() async =>
      currentConnection = const CloudConnection(
          state: CloudConnectionState.connected,
          accountLabel: 'drive-owner@example.invalid');
}
