import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/billing/billing.dart';
import 'package:photo_compare/features/organization/organization.dart';
import 'package:photo_compare/features/print_proofing/print_proofing.dart';
import 'package:photo_compare/screens/settings_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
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
    expect(value('white-l'), isEmpty);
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
    expect(value('white-condition'), 'D50 · M1');
    await enter('c-density', '');
    await enter('c-tvi-5', '');
    await enter('whiteness', '');
    await tester.tap(find.text('Сохранить изменения'));
    await tester.pumpAndSettle();
    final updated = service.conditions.single;
    expect(updated.id, created.id);
    expect(updated.parameters.channels[PrintInkChannel.c]!.density100, isNull);
    expect(updated.parameters.channels[PrintInkChannel.c]!.tvi.containsKey(5),
        isFalse);
    expect(updated.parameters.channels[PrintInkChannel.c]!.tvi[50], 12);
    expect(updated.parameters.paperWhiteness, isNull);
    await tester.ensureVisible(edit);
    await tester.tap(edit);
    await tester.pumpAndSettle();
    expect(value('c-density'), isEmpty);
    expect(value('c-tvi-5'), isEmpty);
    expect(value('whiteness'), isEmpty);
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
    expect(find.text('ожидает шкалу и фотографию'), findsOneWidget);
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
