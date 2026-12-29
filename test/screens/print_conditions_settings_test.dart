import 'dart:typed_data';
import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:image/image.dart' as img;
// The existing image_picker plugin's platform interface provides a test double.
// ignore: depend_on_referenced_packages
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:photo_compare/features/capture/capture.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/screens/compare_screen.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/billing/billing.dart';
import 'package:photo_compare/features/organization/organization.dart';
import 'package:photo_compare/features/print_proofing/print_proofing.dart';
import 'package:photo_compare/screens/settings_screen.dart';
import 'package:photo_compare/services/compare_settings_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('PDF proof keeps both photos, profile selection and quota intact',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakePrintConditionService(personal: true);
    final condition = await service.createQuickDraft(
      workspaceId: 'proof-user',
      draft: const PrintConditionDraft(
        displayName: 'Плёнка на станке',
        machineName: 'A',
        materialName: 'Плёнка',
        inkSet: 'CMYK',
      ),
    );
    final now = DateTime.utc(2026, 12, 28);
    final camera = CameraCalibrationProfile(
      id: 'camera-test',
      name: 'Камера A',
      camera: '',
      lens: '',
      lighting: '',
      opticalFilter: '',
      measurementCondition: CalibrationMeasurementCondition.m1,
      patches: const [],
      enabled: true,
      createdAt: now,
      updatedAt: now,
      model: CameraCalibrationModel(
        labCoefficients: List.filled(12, 0),
        densityCoefficients: null,
        validationMeanDeltaE: null,
        validationMaxDeltaE: null,
        validationDensityMae: null,
        calculatedAt: now,
      ),
    );
    await CameraCalibrationProfileService.save(camera, makeActive: false);
    final quota = MockCheckUsageService(CheckUsageSnapshot(
      usageDateUtc: now,
      used: 3,
      limit: 500,
      scope: 'personal',
    ));
    final ref =
        Uint8List.fromList(img.encodePng(img.Image(width: 4, height: 4)));
    final sample =
        Uint8List.fromList(img.encodePng(img.Image(width: 5, height: 5)));
    final picker = _ProofTestImagePicker([ref, sample]);
    final previous = ImagePickerPlatform.instance;
    ImagePickerPlatform.instance = picker;
    addTearDown(() => ImagePickerPlatform.instance = previous);
    final pdf = _onePageProofPdf();
    var loads = 0;
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: CompareScreen(
        entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
        organizationAccess: OrganizationAccess.personal(),
        historyOwnerId: 'proof-user',
        printConditionService: service,
        checkUsageService: quota,
        pdfPicker: () async {
          loads++;
          return _ProofMemoryFile(pdf, 'proof.pdf', 'application/pdf');
        },
      )),
    ));
    await tester.pumpAndSettle();
    Finder key(String value) => find.byKey(ValueKey(value));
    Future<void> tap(Finder finder) async {
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    expect(key('comparison-pdf-proof'), findsNothing);
    expect(tester.getTopLeft(key('comparison-print-profile')).dy,
        lessThan(tester.getTopLeft(key('comparison-camera-profile')).dy));
    expect(
        find.descendant(
            of: key('comparison-print-profile'),
            matching: find.text('Не выбран')),
        findsOneWidget);
    await tap(key('workspace-mode-reference-menu'));
    expect(key('reference-menu-pdf'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tap(key('workspace-mode-sample-menu'));
    expect(key('sample-menu-pdf-proof'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await CompareSettingsService.save(
        CompareSettings.defaults.copyWith(pdfProofEnabled: true));
    await tester.pumpAndSettle();

    await tap(key('comparison-camera-profile'));
    await tap(key('sample-camera-camera-test'));
    expect(find.text('Камера A'), findsOneWidget);
    await tap(key('comparison-print-profile'));
    expect(tester.getTopLeft(key('print-profile-none')).dy,
        lessThan(tester.getTopLeft(key('print-profile-${condition.id}')).dy));
    expect(
        find.descendant(
            of: key('print-profile-none'), matching: find.byIcon(Icons.check)),
        findsOneWidget);
    await tap(key('print-profile-${condition.id}'));
    expect(find.text('Плёнка на станке'), findsOneWidget);

    Finder photo(Uint8List bytes) => find.byWidgetPredicate((w) {
          if (w is! Image) return false;
          final image = w.image;
          final original = image is ResizeImage ? image.imageProvider : image;
          return original is MemoryImage && listEquals(original.bytes, bytes);
        });

    Future<void> loadPhoto(String view, String item, Uint8List bytes) async {
      await tap(key('workspace-mode-$view-menu'));
      await tap(find.text(item));
      await tester.tap(find.text('Галерея'));
      // Browser image decoding completes outside the widget test's fake clock.
      // Wait for the actual photo instead of assuming a fixed decode time.
      final loaded = photo(bytes);
      for (var attempt = 0; attempt < 100; attempt++) {
        await tester.pump(const Duration(milliseconds: 50));
        expect(tester.takeException(), isNull);
        if (loaded.evaluate().isNotEmpty) break;
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 50)));
      }
      expect(loaded, findsWidgets, reason: '$view photo did not load');
      await tester.pumpAndSettle();
    }

    await loadPhoto('reference', 'Другой эталон', ref);
    await loadPhoto('sample', 'Другой образец', sample);
    final loadCalls = quota.loadCalls;
    await tap(key('workspace-mode-sample-menu'));
    await tap(key('sample-menu-pdf-proof'));
    expect(find.text('PDF-эталон не загружен'), findsOneWidget);
    expect(loads, 0, reason: 'Sample menu must never open the file picker');
    expect(key('pdf-proof-workspace'), findsNothing);
    await tap(find.text('ОК'));
    expect(photo(sample), findsWidgets);
    await tap(key('workspace-mode-reference-menu'));
    await tap(key('reference-menu-pdf'));
    expect(find.text('PDF-эталон загружен'), findsOneWidget);
    await tap(find.text('ОК'));
    expect(photo(sample), findsWidgets);
    await tap(key('workspace-mode-sample-menu'));
    await tap(key('sample-menu-pdf-proof'));
    expect(key('pdf-proof-workspace'), findsOneWidget);
    expect(find.textContaining('Цветопроба не рассчитана'), findsOneWidget);
    expect(key('workspace-mode-comparison'), findsNothing);
    expect(photo(sample), findsNothing);
    expect(find.textContaining('Плёнка на станке'), findsOneWidget);
    await tap(key('pdf-proof-toggle'));
    expect(find.text('Исходный PDF · без профиля'), findsOneWidget);
    expect(find.textContaining('Цветопроба не рассчитана'), findsNothing);
    await tap(key('pdf-proof-toggle'));
    expect(find.textContaining('Цветопроба не рассчитана'), findsOneWidget);
    await tester.binding.setSurfaceSize(const Size(390, 700));
    await tester.pumpAndSettle();
    expect(key('pdf-proof-workspace'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    await tester.pumpAndSettle();
    await tap(key('pdf-proof-exit'));
    expect(key('pdf-proof-workspace'), findsNothing);
    expect(find.text('Камера A'), findsOneWidget);
    expect(find.text('Плёнка на станке'), findsOneWidget);
    expect(photo(sample), findsWidgets);
    await tap(key('workspace-mode-reference'));
    expect(photo(ref), findsWidgets);
    await CompareSettingsService.save(
        CompareSettings.defaults.copyWith(pdfProofEnabled: false));
    await tester.pumpAndSettle();
    await tap(key('workspace-mode-reference-menu'));
    expect(key('reference-menu-pdf'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(photo(ref), findsWidgets);
    await tap(key('workspace-mode-sample-menu'));
    expect(key('sample-menu-pdf-proof'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(quota.snapshot.used, 3);
    expect(quota.snapshot.limit, 500);
    expect(quota.loadCalls, loadCalls);
    expect(CheckHistoryService.checks.value, isEmpty);
    expect(CheckHistoryService.lastCheck.value, isNull);
    expect(loads, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'print profile form saves restores edits and clears optional fields',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakePrintConditionService(personal: true);
    Widget screen() => MaterialApp(
            home: Scaffold(
                body: SettingsScreen(
          initialSection: 7,
          historyOwnerId: 'account-a',
          entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
          organizationAccess: OrganizationAccess.personal(),
          personalPrintConditionService: service,
          onAccessChanged: () async {},
        )));
    Finder field(String name) => find.byKey(ValueKey('print-condition-$name'));
    Future<void> enter(String name, String value) async {
      await tester.ensureVisible(field(name));
      await tester.enterText(field(name), value);
      await tester.pumpAndSettle();
    }

    String value(String name) =>
        tester.widget<TextField>(field(name)).controller!.text;
    Future<void> select(String name, String label) async {
      await tester.ensureVisible(field(name));
      await tester.tap(field(name));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label).last);
      await tester.pumpAndSettle();
    }

    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    await tester
        .tap(find.byKey(const ValueKey('create-quick-print-condition')));
    await tester.pumpAndSettle();
    expect(value('c-density'), isEmpty);
    expect(find.text('Не задан'), findsAtLeastNWidgets(1));
    await enter('name', 'Мой профиль');
    await enter('machine', 'Станок 1');
    await enter('material', 'Плёнка 25');
    await select('method', 'Флексо');
    await select('material-type', 'Плёнка');
    expect(value('c-density'), isEmpty);
    await enter('c-density', '1,35');
    await enter('c-density-tolerance', '0.1');
    for (final entry in {95: '2', 75: '8', 50: '12', 25: '5', 5: '0'}.entries) {
      await enter('c-tvi-${entry.key}', entry.value);
    }
    await enter('c-tvi-tolerance', '3');
    await enter('c-minimum-dot', '2');
    await tester.ensureVisible(field('visual-white'));
    tester.widget<Slider>(field('visual-white')).onChanged!(91);
    await tester.pumpAndSettle();
    await tester.ensureVisible(field('measured-white'));
    await tester.tap(field('measured-white'));
    await tester.pumpAndSettle();
    expect(value('white-l'), isEmpty);
    await enter('white-l', '91');
    await enter('white-a', '-1');
    await enter('white-b', '0');
    await enter('white-condition', 'D50 · M1');
    await enter('whiteness', '110');
    await tester.tap(find.text('Создать черновик'));
    await tester.pumpAndSettle();
    final created = service.conditions.single;
    expect(created.parameters.method, PrintMethod.flexo);
    expect(created.parameters.materialType, PrintMaterialType.film);
    expect(created.parameters.channels[PrintInkChannel.c]!.tvi[5], 0);
    expect(created.parameters.materialWhitePoint!.b, 0);
    expect(created.mediaWhitePoint, isNull);
    expect(created.parameters.paperWhiteness, 110);
    expect(created.parameters.visualWhitePercent, 91);
    expect(created.parameters.channels.containsKey(PrintInkChannel.m), isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    final edit = find.byKey(ValueKey('edit-print-condition-${created.id}'));
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(value('name'), 'Мой профиль');
    expect(value('c-density'), '1.35');
    expect(value('c-tvi-5'), '0');
    expect(value('m-density'), isEmpty);
    expect(tester.widget<Slider>(field('visual-white')).value, 91);
    await tester.ensureVisible(field('white-set-clear'));
    await tester.tap(field('white-set-clear'));
    await tester.pumpAndSettle();
    await enter('c-density', '');
    await enter('c-tvi-5', '');

    await tester.tap(find.text('Сохранить изменения'));
    await tester.pumpAndSettle();
    final updated = service.conditions.single;
    expect(updated.id, created.id);
    expect(updated.parameters.channels[PrintInkChannel.c]!.density100, isNull);
    expect(updated.parameters.channels[PrintInkChannel.c]!.tvi.containsKey(5),
        isFalse);
    expect(updated.parameters.channels[PrintInkChannel.c]!.tvi[50], 12);
    expect(updated.parameters.paperWhiteness, 110);
    expect(updated.parameters.materialWhitePoint!.l, 91);
    expect(updated.parameters.whitePointMeasurementCondition, 'D50 · M1');
    expect(updated.parameters.visualWhitePercent, isNull);
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(value('c-density'), isEmpty);
    expect(value('c-tvi-5'), isEmpty);
    expect(tester.widget<Slider>(field('visual-white')).value, 100);
    expect(find.text('Не задан'), findsAtLeastNWidgets(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('personal Pro can create print profiles, Free cannot',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final personal = _FakePrintConditionService(personal: true);
    final organization = _FakePrintConditionService();
    Future<void> open(PlanTier plan) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: SettingsScreen(
        initialSection: 7,
        historyOwnerId: 'account-a',
        entitlements: EntitlementSnapshot.forPlan(plan),
        organizationAccess: OrganizationAccess.personal(),
        personalPrintConditionService: personal,
        printConditionService: organization,
        onAccessChanged: () async {},
      ))));
      await tester.pumpAndSettle();
    }

    final create = find.byKey(const ValueKey('create-quick-print-condition'));
    final import = find.byKey(const ValueKey('import-icc-print-condition'));
    await open(PlanTier.free);
    expect(create, findsNothing);
    expect(import, findsNothing);
    await open(PlanTier.pro);
    expect(create, findsOneWidget);
    expect(import, findsOneWidget);
    expect(find.text('Профили недоступны'), findsNothing);
    await tester.tap(create);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('print-condition-machine')), 'Станок A');
    await tester.enterText(
        find.byKey(const ValueKey('print-condition-material')), 'Плёнка');
    await tester.tap(find.text('Создать черновик'));
    await tester.pumpAndSettle();
    expect(personal.conditions.single.ownerUserId, 'account-a');
    expect(personal.conditions.single.organizationId, isNull);
    expect(organization.conditions, isEmpty);
    expect(find.text('Станок A · Плёнка · CMYK'), findsOneWidget);
    expect(find.text('Заказчикам'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('inspection specialist creates an honest quick condition draft',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _FakePrintConditionService();

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.employee,
            ),
            initialSection: 7,
            printConditionService: service,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('create-quick-print-condition')),
    );
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('print-condition-machine')),
      'Машина 2',
    );
    await tester.enterText(
      find.byKey(const ValueKey('print-condition-material')),
      'K-120',
    );
    await tester.tap(find.text('Создать черновик'));
    await tester.pumpAndSettle();

    expect(service.conditions, hasLength(1));
    expect(service.conditions.single.source, PrintConditionSource.quickCamera);
    expect(service.conditions.single.status, PrintConditionStatus.draft);
    expect(
      find.byKey(const ValueKey('print-condition-name')),
      findsNothing,
    );
    expect(find.text('Машина 2 · K-120 · CMYK'), findsOneWidget);
    expect(find.text('ручные параметры, без подтверждения измерениями'),
        findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('customer cannot create organization print conditions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.customer,
            ),
            initialSection: 7,
            printConditionService: _FakePrintConditionService(),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('create-quick-print-condition')),
      findsNothing,
    );
    expect(
      find.textContaining('Представитель использует только условия'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('administrator sees archive authority without create actions',
      (tester) async {
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            initialSection: 7,
            printConditionService: _FakePrintConditionService(
              canManage: false,
              canAdminister: true,
            ),
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('create-quick-print-condition')),
      findsNothing,
    );
    expect(
      find.textContaining('Администратор может окончательно удалить'),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('specialist archives and restores a print condition',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _FakePrintConditionService(
      conditions: [_condition(id: 'condition-1')],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SettingsScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.employee,
            ),
            initialSection: 7,
            printConditionService: service,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final archiveButton =
        find.byKey(const ValueKey('archive-print-condition-condition-1'));
    await tester.ensureVisible(archiveButton);
    await tester.tap(archiveButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('В архив'));
    await tester.pumpAndSettle();
    expect(service.conditions.single.status, PrintConditionStatus.archived);

    await tester.tap(
      find.byKey(const ValueKey('archived-print-conditions')),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('restore-print-condition-condition-1')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('administrator permanently deletes only unused archive entry',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = _FakePrintConditionService(
      canManage: false,
      canAdminister: true,
      conditions: [
        _condition(
          id: 'unused',
          status: PrintConditionStatus.archived,
        ),
        _condition(
          id: 'used',
          status: PrintConditionStatus.archived,
          usedInJobs: true,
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
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            initialSection: 7,
            printConditionService: service,
            onAccessChanged: () async {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('archived-print-conditions')),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('delete-print-condition-unused')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('delete-print-condition-used')),
      findsNothing,
    );
    expect(find.textContaining('нельзя удалить из истории'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

class _FakePrintConditionService implements PrintConditionService {
  final bool canManage;
  final bool canAdminister;
  final bool personal;
  final List<PrintCondition> conditions;

  _FakePrintConditionService({
    this.canManage = true,
    this.canAdminister = false,
    this.personal = false,
    List<PrintCondition>? conditions,
  }) : conditions = conditions ?? [];

  @override
  Future<bool> canManageConditions(String organizationId) async => canManage;

  @override
  Future<bool> canAdministerConditions(String organizationId) async =>
      canAdminister;

  @override
  Future<List<PrintCondition>> listConditions(
    String organizationId, {
    bool includeArchived = false,
  }) async =>
      List.unmodifiable(
        includeArchived
            ? conditions
            : conditions.where(
                (condition) =>
                    condition.status != PrintConditionStatus.archived,
              ),
      );

  @override
  Future<PrintCondition> createQuickDraft({
    required String workspaceId,
    required PrintConditionDraft draft,
  }) async {
    final now = DateTime.utc(2026, 10, 3);
    final condition = PrintCondition(
      id: 'condition-${conditions.length + 1}',
      organizationId: personal ? null : workspaceId,
      ownerUserId: personal ? workspaceId : null,
      displayName: draft.displayName,
      machineName: draft.machineName,
      materialName: draft.materialName,
      inkSet: draft.inkSet,
      source: PrintConditionSource.quickCamera,
      status: PrintConditionStatus.draft,
      measurementCondition: draft.measurementCondition,
      parameters: draft.parameters,
      customerVisible: false,
      createdAt: now,
      updatedAt: now,
    );
    conditions.add(condition);
    return condition;
  }

  @override
  Future<PrintCondition> createIccDraft({
    required String workspaceId,
    required PrintConditionDraft draft,
    required String fileName,
    required Uint8List bytes,
    required IccProfileInspection inspection,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<PrintCondition> updateDraft(
      {required String workspaceId,
      required String conditionId,
      required PrintConditionDraft draft}) async {
    final index = conditions.indexWhere((p) => p.id == conditionId);
    return conditions[index] = draft.applyTo(conditions[index]);
  }

  @override
  Future<void> archiveCondition(String conditionId) async {
    _replace(
      conditionId,
      (condition) => _condition(
        id: condition.id,
        displayName: condition.displayName,
        status: PrintConditionStatus.archived,
        usedInJobs: condition.usedInJobs,
      ),
    );
  }

  @override
  Future<void> restoreCondition(String conditionId) async {
    _replace(
      conditionId,
      (condition) => _condition(
        id: condition.id,
        displayName: condition.displayName,
      ),
    );
  }

  @override
  Future<void> deleteConditionPermanently(String conditionId,
      {String? workspaceId}) async {
    conditions.removeWhere((condition) => condition.id == conditionId);
  }

  void _replace(
    String id,
    PrintCondition Function(PrintCondition condition) replace,
  ) {
    final index = conditions.indexWhere((condition) => condition.id == id);
    conditions[index] = replace(conditions[index]);
  }
}

PrintCondition _condition({
  required String id,
  String displayName = 'Машина 2 · K-120 · CMYK',
  PrintConditionStatus status = PrintConditionStatus.draft,
  bool usedInJobs = false,
}) {
  final now = DateTime.utc(2026, 10, 3);
  return PrintCondition(
    id: id,
    organizationId: 'organization-1',
    displayName: displayName,
    machineName: 'Машина 2',
    materialName: 'K-120',
    inkSet: 'CMYK',
    source: PrintConditionSource.quickCamera,
    status: status,
    measurementCondition: 'D50 · 2° · M1',
    customerVisible: false,
    usedInJobs: usedInJobs,
    createdAt: now,
    updatedAt: now,
  );
}

class _ProofTestImagePicker extends ImagePickerPlatform {
  final List<Uint8List> images;
  _ProofTestImagePicker(this.images);

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async =>
      _ProofMemoryFile(images.removeAt(0), 'photo.png', 'image/png');
}

// Test the already-selected file bytes, not browser file-picker/Blob I/O.
// XFile.fromData uses asynchronous FileReader on web.
class _ProofMemoryFile extends XFile {
  final Uint8List _bytes;

  _ProofMemoryFile(this._bytes, String name, String mimeType)
      : super(name, name: name, mimeType: mimeType);

  @override
  Future<Uint8List> readAsBytes() async => _bytes;
}

/// A real single-page PDF with a visible color rectangle and a byte-offset xref.
Uint8List _onePageProofPdf() {
  const stream = '0.2 0.6 0.8 rg\n20 20 120 80 re f\n';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 160 120] '
        '/Resources << >> /Contents 4 0 R >>',
    '<< /Length ${ascii.encode(stream).length} >>\nstream\n'
        '${stream}endstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length); // The document consists entirely of ASCII bytes.
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${objects.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write('trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xref\n%%EOF\n');
  return Uint8List.fromList(ascii.encode(pdf.toString()));
}
