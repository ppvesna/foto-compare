import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/billing/billing.dart';
import 'package:photo_compare/features/organization/organization.dart';
import 'package:photo_compare/features/production/production.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_bundle.dart';
import 'package:photo_compare/features/references/references.dart';
import 'package:photo_compare/screens/compare_screen.dart';
import 'package:photo_compare/widgets/pixel_text.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';

void main() {
  test('recognition corners follow real perspective and source resize', () {
    const corners = [
      Offset(1000, 500),
      Offset(1200, 500),
      Offset(1200, 600),
      Offset(1000, 600),
    ];
    const source = Size(4000, 2000);
    final reference = projectRecognitionCorners(corners, sourceSize: source);
    expect(reference.first, const Offset(.25, .25));
    final projected = projectRecognitionCorners(corners,
        sourceSize: source,
        alignedSize: const Size(800, 400),
        homography: const [1, 0, 20, 0, 1, 10, .001, 0, 1],
        sourceScale: .4);
    expect(projected.first.dx, closeTo(420 / 1.4 / 800, 1e-8));
    expect(projected.first.dy, closeTo(210 / 1.4 / 400, 1e-8));
    expect(
        projectRecognitionCorners(corners,
            sourceSize: source,
            alignedSize: const Size(800, 400),
            homography: const [1, 0, 0, 0, 1, 0, 0, 0, 0]),
        isEmpty);
  });

  testWidgets('comparison side tools stay narrow, equal and reachable',
      (tester) async {
    final names = [
      'ΔE',
      'Геометрия',
      'Наложение',
      'Точка',
      'Лупа',
      'Штрихкоды',
      'OCR',
      'AI-анализ'
    ];
    for (final size in [const Size(1100, 620), const Size(390, 220)]) {
      await tester.binding.setSurfaceSize(size);
      var selected = '';
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: ComparisonSideTools(
            canvas: SizedBox.expand(key: const ValueKey('test-canvas')),
            tools: (height, compact) => [
              for (final name in names)
                SizedBox(
                  height: height,
                  child: TextButton(
                    key: ValueKey(name),
                    onPressed: () => selected = name,
                    child: Text(name,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                  ),
                ),
            ],
          ),
        ),
      ));
      await tester.pumpAndSettle();
      final panel = find.byKey(const ValueKey('comparison-side-tools'));
      final canvas = tester.getRect(find.byKey(const ValueKey('test-canvas')));
      final rect = tester.getRect(panel);
      expect(rect.width, inInclusiveRange(size.width * .15, size.width * .20));
      expect(rect.right, closeTo(canvas.right - 5, 1));
      expect(rect.bottom, closeTo(canvas.bottom - 5, 1));
      expect(rect.height, lessThan(canvas.height));
      final buttonWidth =
          tester.getSize(find.byKey(const ValueKey('ΔE'))).width;
      expect(tester.getSize(find.byKey(const ValueKey('AI-анализ'))).width,
          buttonWidth);
      expect(selected, isEmpty);
      await tester.ensureVisible(find.byKey(const ValueKey('AI-анализ')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('AI-анализ')));
      expect(selected, 'AI-анализ');
      expect(tester.takeException(), isNull);
    }
    await tester.binding.setSurfaceSize(null);
  });

  testWidgets('personal Pro retries a cloud sample from its checked cell',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    CheckHistoryService.lastCheck.value = null;
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    final repository = GoogleDriveProtocolCloudRepository(
        storage: MockCloudStorage(location: AssetStorageLocation.googleDrive),
        ownerUserId: 'retry-owner');
    final protocol = CheckProtocol(
        id: 'retry-check',
        ownerUserId: 'retry-owner',
        jobId: 'job-local',
        referenceId: 'reference',
        createdAt: DateTime.utc(2026, 12, 19),
        score: 90,
        verdict: 'OK',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        sampleNo: 7,
        inspectionDecision: 'blocked',
        stages: const []);
    await repository.saveProtocol(protocol,
        referenceImage: base64Decode(png), sampleImage: base64Decode(png));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CompareScreen(
                entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
                organizationAccess: OrganizationAccess.personal(),
                historyOwnerId: 'retry-owner',
                protocolCloudRepository: repository))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-mode-comparison')));
    await tester.pumpAndSettle();
    final checked =
        find.byKey(const ValueKey('repeat-sample-local-retry-check'));
    expect(
        find.byWidgetPredicate(
            (widget) => widget is PixelText && widget.text == 'ОБРАЗЕЦ 8'),
        findsAtLeastNWidgets(1));
    await tester.ensureVisible(checked);
    await tester.tap(checked);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Проверить ещё раз'));
    await tester.pumpAndSettle();
    expect(find.text('Загрузить эталон'), findsNothing);
    expect(
        (await repository.listAccessibleProtocols())
            .single
            .protocol
            .inspectionDecision,
        'blocked');
    await tester.tap(find.byKey(const ValueKey('workspace-mode-sample')));
    await tester.pumpAndSettle();
    expect(find.text('Загрузить образец'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'new personal Pro check uses a saved reference only by explicit choice',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    SharedPreferences.setMockInitialValues({});
    final store = ReferenceStorage(ownerUserId: 'pro-author');
    await store.saveProfile(
        id: 'old-reference',
        bytes: base64Decode(png),
        label: 'Сохранённый эталон');
    Widget screen() => MaterialApp(
            home: Scaffold(
                body: CompareScreen(
          entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
          organizationAccess: OrganizationAccess.personal(),
          historyOwnerId: 'pro-author',
        )));
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('Загрузить эталон'), findsOneWidget);
    await tester
        .tap(find.byKey(const ValueKey('workspace-mode-reference-menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбрать сохранённый'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Сохранённый эталон'));
    // Close the sheet before waiting for the real image codec outside fake time.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ОК'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-mode-reference')));
    await tester.pumpAndSettle();
    expect(find.text('Загрузить эталон'), findsNothing);
    expect((await store.loadProfiles()).single.id, 'old-reference');
    // Returning for a new check must not silently reuse the explicit old choice.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await tester.pumpWidget(screen());
    await tester.pumpAndSettle();
    expect(find.text('Загрузить эталон'), findsOneWidget);
    expect((await store.loadProfiles()).single.id, 'old-reference');
    expect(tester.takeException(), isNull);
  });

  testWidgets('personal Pro author decides a sample and persists each change',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1440, 1000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = const [];
    CheckHistoryService.lastCheck.value = null;
    addTearDown(() {
      CheckHistoryService.checks.value = const [];
      CheckHistoryService.lastCheck.value = null;
    });
    final protocol = CheckProtocol(
      id: 'personal-check',
      ownerUserId: 'pro-author',
      jobId: 'personal-job',
      createdAt: DateTime.utc(2026, 12, 19),
      score: 96,
      verdict: 'Проходит',
      refSize: '10x10',
      cmpSize: '10x10',
      labId: '-',
      labMatch: null,
      stages: const [],
    );
    await CheckHistoryService.saveLast(protocol);
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CompareScreen(
      entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
      organizationAccess: OrganizationAccess.personal(),
      historyOwnerId: 'pro-author',
      initialJob: const ProductionJobContext(
          jobId: 'personal-job',
          jobNumber: '',
          customerName: '',
          customerConfirmed: false),
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-mode-comparison')));
    await tester.pumpAndSettle();
    final badge =
        find.byKey(const ValueKey('sample-decision-local-personal-check'));
    await tester.ensureVisible(badge);
    await tester.tap(badge);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Допустить'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Отмена'));
    await tester.pumpAndSettle();
    expect(
        CheckHistoryService.checks.value.single.inspectionDecision, 'pending');
    await tester.tap(badge);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Допустить'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Допустить'));
    await tester.pumpAndSettle();
    expect(find.text('Допущен'), findsOneWidget);
    await tester.ensureVisible(badge);
    await tester.tap(badge);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, 'Неверный цвет');
    await tester.tap(find.widgetWithText(FilledButton, 'Заблокировать'));
    await tester.pumpAndSettle();
    expect(find.text('Заблокирован'), findsOneWidget);
    CheckHistoryService.checks.value = const [];
    CheckHistoryService.lastCheck.value = null;
    await CheckHistoryService.load();
    expect(
        CheckHistoryService.checks.value.single.inspectionDecision, 'blocked');
    expect(CheckHistoryService.checks.value.single.inspectionDecisionNote,
        'Неверный цвет');
    expect(CheckHistoryService.checks.value.single.inspectionDecisionAt,
        isNotNull);
    await tester.pumpAndSettle();
    await tester.ensureVisible(badge);
    await tester.tap(badge);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Допустить'));
    await tester.pumpAndSettle();
    expect(
        CheckHistoryService.checks.value.single.inspectionDecision, 'approved');
    expect(CheckHistoryService.checks.value.single.inspectionDecisionNote,
        isEmpty);
    expect(tester.takeException(), isNull);
  });

  for (final personal in [true, false]) {
    testWidgets(
        'free or corporate personal-role cannot decide local samples $personal',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1440, 1000));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      CheckHistoryService.checks.value = const [];
      CheckHistoryService.lastCheck.value = null;
      addTearDown(() {
        CheckHistoryService.checks.value = const [];
        CheckHistoryService.lastCheck.value = null;
      });
      await CheckHistoryService.saveLast(CheckProtocol(
        id: 'restricted',
        ownerUserId: 'author',
        organizationId: personal ? '' : 'org',
        jobId: 'job',
        createdAt: DateTime.utc(2026, 12, 19),
        score: 90,
        verdict: 'Проходит',
        refSize: '1x1',
        cmpSize: '1x1',
        labId: '-',
        labMatch: null,
        stages: const [],
      ));
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: CompareScreen(
        entitlements: EntitlementSnapshot.forPlan(
            personal ? PlanTier.free : PlanTier.pro),
        organizationAccess: personal
            ? OrganizationAccess.personal()
            : OrganizationAccess.forRole(
                organizationId: 'org',
                organizationName: 'Enterprise',
                role: OrganizationRole.personal),
        historyOwnerId: 'author',
        initialJob: const ProductionJobContext(
            jobId: 'job',
            jobNumber: '',
            customerName: '',
            customerConfirmed: false),
      ))));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace-mode-comparison')));
      await tester.pumpAndSettle();
      expect(find.text('Без решения'), findsOneWidget);
      expect(find.byKey(const ValueKey('sample-decision-local-restricted')),
          findsNothing);
    });
  }

  testWidgets('comparison workflow fits a short desktop viewport',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 430));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final commandBar = find.byKey(const ValueKey('workspace-command-bar'));
    final primaryAction =
        find.byKey(const ValueKey('workspace-primary-action'));
    final status = find.byKey(const ValueKey('current-status-text'));
    expect(commandBar, findsOneWidget);
    expect(primaryAction, findsOneWidget);
    expect(status, findsOneWidget);
    expect(tester.getSize(commandBar).height, lessThanOrEqualTo(50));
    expect(
      tester.getTopLeft(status).dx,
      lessThan(300),
    );
    expect(
      tester.getTopLeft(status).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(commandBar).dy),
    );

    final scrollbar = find.byType(Scrollbar);
    final parameters = find.byKey(const ValueKey('active-parameter-0'));
    final statusOffset =
        tester.getTopLeft(status) - tester.getTopLeft(primaryAction);
    expect(parameters, findsNothing);

    final scrollController = tester.widget<Scrollbar>(scrollbar).controller!;
    expect(scrollController.position.maxScrollExtent, greaterThan(0));
    scrollController.jumpTo(scrollController.position.maxScrollExtent);
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(status) - tester.getTopLeft(primaryAction),
      statusOffset,
    );
    expect(parameters, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('comparison HUD fits a narrow phone viewport', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('active-parameter-0')),
      findsNothing,
    );
    expect(
      find.byKey(const ValueKey('workspace-primary-action')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('customer sees chat handoff, not workflow', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    int? destination;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.customer,
            ),
            onNavigate: (value) => destination = value,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('comparison-role-restricted')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('workspace-primary-action')),
      findsNothing,
    );
    expect(find.text('Указать работу'), findsNothing);
    expect(
      find.textContaining('Заказчик не загружает эталоны'),
      findsOneWidget,
    );

    await tester.tap(find.byKey(const ValueKey('comparison-open-chat')));
    await tester.pump();

    expect(destination, 2);
    expect(tester.takeException(), isNull);
  });

  testWidgets('overflow menu opens the full inspector on demand',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Данные и параметры'));
    await tester.pumpAndSettle();

    expect(find.text('Данные и параметры'), findsOneWidget);
    expect(find.text('АКТИВНЫЕ ДАННЫЕ'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('workspace bar does not duplicate the app navigation',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('workspace-navigation-menu')),
      findsNothing,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('personal comparison starts directly with the reference',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Загрузить эталон'), findsOneWidget);
    expect(find.text('Нажмите на изображение'), findsOneWidget);
    expect(find.textContaining('Следующий шаг:'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('comparison shows previous samples before a new sample is loaded',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    addTearDown(() => CheckHistoryService.checks.value = const []);
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [
      CheckProtocol(
        id: 'check-5',
        createdAt: DateTime(2026, 11, 2, 10, 20),
        ownerUserId: 'operator-1',
        organizationId: 'organization-1',
        jobId: 'job-1',
        jobNumber: 'WORK-001',
        customerId: 'customer-1',
        customerName: 'Заказчик',
        customerConfirmed: true,
        score: 93,
        verdict: 'Предварительно',
        refSize: '100×100',
        cmpSize: '100×100',
        labId: '-',
        referenceId:
            DateTime(2026, 11, 2, 10, 5).microsecondsSinceEpoch.toString(),
        referenceLabel: 'Эталон 1',
        cameraProfileId: 'camera-3',
        cameraProfileName: 'Камера Пети',
        sampleLabel: 'Отпечаток 5',
        sampleNo: 5,
        labMatch: null,
        stages: const [],
      ),
      CheckProtocol(
        id: 'check-4',
        createdAt: DateTime(2026, 11, 2, 10, 15),
        ownerUserId: 'operator-1',
        organizationId: 'organization-1',
        jobId: 'job-1',
        jobNumber: 'WORK-001',
        customerId: 'customer-1',
        customerName: 'Заказчик',
        customerConfirmed: true,
        score: 81,
        verdict: 'Предварительно',
        refSize: '100×100',
        cmpSize: '100×100',
        labId: '-',
        referenceId: 'reference-1',
        referenceLabel: 'Эталон 1',
        sampleLabel: 'Отпечаток 4',
        sampleNo: 4,
        labMatch: null,
        inspectionDecision: 'blocked',
        stages: const [],
      ),
    ];

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            initialJob: const ProductionJobContext(
              jobId: 'job-1',
              jobNumber: 'WORK-001',
              customerId: 'customer-1',
              customerName: 'Заказчик',
              customerConfirmed: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(const ValueKey('workspace-mode-comparison')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sample-check-ledger')), findsOneWidget);
    expect(find.text('№5'), findsOneWidget);
    expect(find.text('Этап'), findsOneWidget);
    expect(find.text('Проверен'), findsNWidgets(2));
    expect(find.text('Статус'), findsOneWidget);
    expect(find.text('№4'), findsOneWidget);
    expect(find.text('—'), findsNWidgets(2));
    expect(find.text('10:05 02.11.2026'), findsOneWidget);
    expect(find.text('Время проверки'), findsOneWidget);
    expect(find.text('Камера'), findsOneWidget);
    expect(find.text('Камера Пети'), findsOneWidget);
    expect(find.text('10:20 02.11.2026'), findsOneWidget);
    expect(find.text('10:15 02.11.2026'), findsOneWidget);
    expect(find.text('Заблокирован'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('organization ledger loads archived attempts on expansion',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final repository = _ArchivedSampleRepository();
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CompareScreen(
      entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
      organizationAccess: OrganizationAccess.forRole(
          organizationId: 'organization-1', role: OrganizationRole.employee),
      initialJob: const ProductionJobContext(
          jobId: 'job-1',
          jobNumber: 'WORK-001',
          customerId: 'customer-1',
          customerName: 'Заказчик',
          customerConfirmed: true),
      productionWorkflowService:
          _NineSampleWorkflowService(recheckedAfterBlock: true),
      protocolCloudRepository: repository,
    ))));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('workspace-mode-comparison')));
    await tester.pumpAndSettle();
    expect(repository.opened, isEmpty);
    final sample = find.text('№9');
    await tester.ensureVisible(sample);
    await tester.tap(sample);
    await tester.pumpAndSettle();
    expect(find.text('ΔE для protocol-9'), findsOneWidget);
    expect(find.text('Скачать ZIP'), findsOneWidget);
    expect(repository.opened, ['protocol-9']);
    final previous = find.textContaining('Попытка №1 ·');
    await tester.ensureVisible(previous);
    await tester.tap(previous);
    await tester.pumpAndSettle();
    expect(find.text('ΔE для protocol-8'), findsOneWidget);
    expect(find.text('Скачать ZIP'), findsNWidgets(2));
    expect(repository.opened, ['protocol-9', 'protocol-8']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('sample numbering continues from the complete work history',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.employee,
            ),
            initialJob: const ProductionJobContext(
              jobId: 'job-1',
              jobNumber: 'WORK-001',
              customerId: 'customer-1',
              customerName: 'Заказчик',
              customerConfirmed: true,
            ),
            productionWorkflowService: _NineSampleWorkflowService(),
            protocolCloudRepository: _SampleProtocolRepository(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final sampleNumber = tester.widget<PixelText>(
      find.byKey(const ValueKey('current-sample-number')),
    );
    expect(sampleNumber.text, 'ОБРАЗЕЦ 10');
    await tester.tap(
      find.byKey(const ValueKey('workspace-mode-comparison')),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('sample-check-ledger')), findsOneWidget);
    expect(find.text('№9'), findsOneWidget);
    expect(find.text('Допущен'), findsWidgets);
    final sample = find.text('№9');
    final row = find.ancestor(of: sample, matching: find.byType(InkWell)).first;
    final aiVerdict =
        find.descendant(of: row, matching: find.text('AI: расхождений нет'));
    expect(aiVerdict, findsOneWidget);
    await tester.ensureVisible(sample);
    await tester.tap(sample);
    await tester.pumpAndSettle();

    final metric = find.text('ΔE для protocol-8');
    expect(metric, findsOneWidget);
    expect(tester.getTopLeft(metric).dy,
        greaterThan(tester.getBottomLeft(sample).dy));
    expect(aiVerdict, findsOneWidget);
    expect(
        find.descendant(of: row, matching: find.text('90.0%')), findsOneWidget);
    expect(
        find.descendant(of: row, matching: find.text('Маша')), findsOneWidget);
    expect(find.byType(BottomSheet), findsNothing);

    await tester.tap(sample);
    await tester.pumpAndSettle();
    expect(metric, findsNothing);

    final aiCell = find.byTooltip('AI-отчёт · образец №9');
    await tester.ensureVisible(aiCell);
    await tester.tap(aiCell);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sample-ai-report')), findsOneWidget);
    expect(find.text('На оттиске видна полоса.'), findsOneWidget);
    expect(find.text('Проверить подачу краски.'), findsOneWidget);
    expect(metric, findsNothing);

    await tester.tap(aiCell);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('sample-ai-report')), findsNothing);

    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Данные и параметры'));
    await tester.pumpAndSettle();
    expect(find.text('Работа и образец'), findsOneWidget);
    expect(find.text('Протокол проверки'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final (role, status, repeated, action) in [
    (OrganizationRole.employee, 'checking', false, 'Допустить'),
    (OrganizationRole.employee, 'checking', false, 'Заблокировать'),
    (OrganizationRole.employee, 'blocked', false, null),
    (OrganizationRole.employee, 'approved', false, null),
    (OrganizationRole.employee, 'blocked', true, 'Допустить'),
    (OrganizationRole.admin, 'checking', false, null),
  ]) {
    testWidgets('${role.name}: $status, retry=$repeated, action=$action',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 700));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      SharedPreferences.setMockInitialValues({});
      final repository = _SampleProtocolRepository();
      final approve = action == 'Допустить';
      final workflow = _NineSampleWorkflowService(
        latestStatus: status,
        recheckedAfterBlock: repeated,
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: CompareScreen(
              entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
              organizationAccess: OrganizationAccess.forRole(
                organizationId: 'organization-1',
                role: role,
                functions: const {
                  OrganizationMemberFunction.inspectionSpecialist
                },
              ),
              initialJob: const ProductionJobContext(
                jobId: 'job-1',
                jobNumber: 'WORK-001',
                customerId: 'customer-1',
                customerName: 'Заказчик',
                customerConfirmed: true,
              ),
              productionWorkflowService: workflow,
              protocolCloudRepository: repository,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('workspace-mode-comparison')));
      await tester.pumpAndSettle();

      final sample = find.text('№9');
      final row =
          find.ancestor(of: sample, matching: find.byType(InkWell)).first;
      final decisionTooltip =
          status == 'checking' ? 'Назначить решение' : 'Допустить';
      final button = find.descendant(
        of: row,
        matching: find.byTooltip(decisionTooltip),
      );
      expect(find.text('№10'), findsNothing);
      if (action == null) {
        expect(button, findsNothing);
        if (role == OrganizationRole.employee) {
          final stage = find.byTooltip('Проверен · образец №9');
          await tester.ensureVisible(stage);
          await tester.tap(stage);
          await tester.pumpAndSettle();
          expect(repository.requestedSource, isNull);
          await tester.tap(find.text('Проверить ещё раз'));
          await tester.pumpAndSettle();
          expect(repository.requestedSource,
              ('organization-1', 'job-1', 'employee-1', 'protocol-8'));
          expect(find.text('Использовать эталон и загрузить образец'),
              findsOneWidget);
          expect(
              find.byKey(const ValueKey('sample-check-ledger')), findsNothing);

          final referenceMenu =
              find.byKey(const ValueKey('workspace-mode-reference-menu'));
          await tester.tap(referenceMenu);
          await tester.pumpAndSettle();
          expect(find.text('Другой эталон'), findsOneWidget);
          await tester.tap(find.text('Другой эталон'));
          await tester.pumpAndSettle();
          expect(find.text('Открыть файл'), findsOneWidget);
        }
        return;
      }

      expect(button, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      if (status == 'checking') {
        expect(find.text('Допустить'), findsOneWidget);
        expect(find.text('Заблокировать'), findsOneWidget);
        await tester.tap(find.text(action));
        await tester.pumpAndSettle();
      }
      expect(workflow.changedAttempt, isNull);
      expect(workflow.latestStatus, status);
      if (!approve) {
        await tester.enterText(find.byType(TextField), 'Дефект печати');
      }
      final dialog = find.byType(AlertDialog);
      await tester.tap(find.descendant(
        of: dialog,
        matching: find.widgetWithText(FilledButton, action),
      ));
      await tester.pumpAndSettle();

      expect(workflow.changedAttempt, repeated ? 'attempt-9' : 'attempt-8');
      expect(workflow.latestStatus, approve ? 'approved' : 'blocked');
      expect(workflow.latestNote, approve ? '' : 'Дефект печати');
      expect(
          find.descendant(
              of: row,
              matching: find.text(
                approve ? 'Допущен' : 'Заблокирован',
              )),
          findsOneWidget);
      expect(button, findsNothing);
      if (repeated) {
        await tester.ensureVisible(sample);
        await tester.tap(sample);
        await tester.pumpAndSettle();
        expect(find.textContaining('Попытка №1'), findsOneWidget);
      }
    });
  }

  testWidgets('empty comparison keeps the main photo background',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.free),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final photo = find.byWidgetPredicate(
      (widget) =>
          widget is Image &&
          widget.image is AssetImage &&
          (widget.image as AssetImage).assetName ==
              'assets/images/start-hero-prism-lab.png',
    );
    expect(photo, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('comparison header owns navigation without floating controls',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    int? destination;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
            onNavigate: (value) => destination = value,
            canOpenChat: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('comparison-open-chat-action')),
      findsNothing,
    );
    for (final key in const [
      'workspace-mode-reference',
      'workspace-mode-sample',
      'workspace-mode-comparison',
    ]) {
      final mode = find.byKey(ValueKey(key));
      expect(mode, findsOneWidget);
      expect(
        find.descendant(of: mode, matching: find.byType(Icon)),
        findsNothing,
      );
    }
    final nextSample = tester.widget<IconButton>(
        find.byKey(const ValueKey('comparison-next-sample')));
    expect(nextSample.onPressed, isNull);
    expect((nextSample.icon as Icon).icon, Icons.arrow_forward_rounded);
    expect(nextSample.style!.foregroundColor!.resolve({WidgetState.disabled}),
        const Color(0xFFA9BEC3));
    expect(nextSample.style!.foregroundColor!.resolve({}),
        const Color(0xFFD5E2E5));
    final settings =
        find.byKey(const ValueKey('comparison-open-settings-action'));
    expect(settings, findsOneWidget);
    await tester.tap(settings);
    await tester.pump();
    expect(destination, 3);
    expect(tester.takeException(), isNull);
  });

  testWidgets('workspace overflow shows useful preparation actions',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();

    expect(find.text('Все этапы'), findsOneWidget);
    expect(find.text('Данные и параметры'), findsOneWidget);
    expect(find.text('Выбрать сохранённый эталон'), findsOneWidget);
    expect(find.text('Начать заново'), findsOneWidget);
    expect(find.text('AI-анализ'), findsNothing);
    expect(find.text('Новая проверка'), findsNothing);
    expect(find.text('Сохранить результат'), findsNothing);
    expect(find.text('Экспорт…'), findsNothing);
    expect(find.text('Горячие клавиши'), findsNothing);
    expect(find.text('Краткий протокол'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'reference saves on forward transition and keeps replacement actions',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('workspace-mode-reference-menu')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Другой эталон'), findsOneWidget);
    expect(find.text('Изменить рамку'), findsOneWidget);
    expect(find.text('Сохранить эталон'), findsNothing);
    expect(find.text('Выбрать сохранённый'), findsOneWidget);
    await tester.tapAt(const Offset(580, 680));
    await tester.pumpAndSettle();

    await tester.tap(
      find.byKey(const ValueKey('workspace-mode-sample-menu')),
    );
    await tester.pumpAndSettle();
    expect(find.text('Другой образец'), findsOneWidget);
    expect(find.text('Изменить рамку'), findsOneWidget);
    expect(find.text('Сохранить эталон'), findsNothing);
    expect(find.text('Выбрать сохранённый'), findsNothing);
    expect(
      find.byKey(const ValueKey('workspace-mode-comparison-menu')),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'sample menu opens camera profile selection without changing history',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: CompareScreen(
          entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
          organizationAccess: OrganizationAccess.legacyPersonal(),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final history = List<CheckProtocol>.of(CheckHistoryService.checks.value);
    await tester.tap(find.byKey(const ValueKey('workspace-mode-sample-menu')));
    await tester.pumpAndSettle();
    expect(find.text('Сменить профиль камеры'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('sample-menu-camera-profile')));
    await tester.pumpAndSettle();
    expect(find.text('Профиль камеры'), findsOneWidget);
    expect(find.byKey(const ValueKey('sample-camera-none')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byKey(const ValueKey('sample-camera-none')));
    await tester.pumpAndSettle();
    expect(find.text('Профиль камеры'), findsNothing);
    expect(
        tester
            .widget<Text>(find.byKey(const ValueKey('current-sample-camera')))
            .data,
        'Без профиля');
    expect(CheckHistoryService.checks.value, history);
    expect(tester.takeException(), isNull);
  });

  testWidgets('guest inspector does not expose stored work history',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [
      CheckProtocol(
        id: 'old-organization-check',
        createdAt: DateTime.utc(2026, 10, 8),
        jobId: 'job-secret',
        jobNumber: 'VESNA-SECRET-WORK',
        customerName: 'Скрытый заказчик',
        score: 92,
        verdict: 'Предварительно',
        refSize: '100×100',
        cmpSize: '100×100',
        labId: 'lab-secret',
        labMatch: 92,
        stages: const [],
      ),
    ];
    addTearDown(() => CheckHistoryService.checks.value = const []);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.free),
            organizationAccess: OrganizationAccess.legacyPersonal(),
            showStoredHistory: false,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Данные и параметры'));
    await tester.pumpAndSettle();

    expect(find.textContaining('VESNA-SECRET-WORK'), findsNothing);
    expect(find.textContaining('Скрытый заказчик'), findsNothing);
    expect(find.text('Протокол проверки'), findsNothing);
    expect(find.text('ID для базы'), findsNothing);
    expect(find.text('Работа'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('personal workspace does not expose organization work history',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [
      CheckProtocol(
        id: 'organization-check',
        createdAt: DateTime.utc(2026, 10, 8),
        ownerUserId: 'user-1',
        organizationId: 'organization-1',
        jobId: 'job-secret',
        jobNumber: 'VESNA-SECRET-WORK',
        customerName: 'Скрытый заказчик',
        score: 92,
        verdict: 'Предварительно',
        refSize: '100×100',
        cmpSize: '100×100',
        labId: 'lab-secret',
        labMatch: 92,
        stages: const [],
      ),
    ];
    addTearDown(() => CheckHistoryService.checks.value = const []);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.personal(),
            historyOwnerId: 'user-1',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Данные и параметры'));
    await tester.pumpAndSettle();

    expect(find.textContaining('VESNA-SECRET-WORK'), findsNothing);
    expect(find.textContaining('Скрытый заказчик'), findsNothing);
    expect(find.text('Протокол проверки'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('overflow menu opens the complete workflow', (tester) async {
    await tester.binding.setSurfaceSize(const Size(590, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.legacyPersonal(),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Ещё'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Все этапы'));
    await tester.pumpAndSettle();

    expect(find.text('Все этапы'), findsOneWidget);
    expect(find.text('Загрузить эталон'), findsAtLeastNWidgets(1));
    expect(tester.takeException(), isNull);
  });

  testWidgets('job dialog refreshes customers created after screen opened',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final customerService = MockCustomerDirectoryService();
    final now = DateTime.utc(2026, 9, 12);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            customerDirectoryService: customerService,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    customerService.customers.add(
      OrganizationCustomer(
        id: 'customer-1',
        organizationId: 'organization-1',
        code: 'C-0001',
        name: 'Новый заказчик',
        active: true,
        createdAt: now,
        updatedAt: now,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('workspace-primary-action')));
    await tester.pumpAndSettle();
    final customerField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Заказчик: код или название',
    );
    await tester.enterText(customerField, 'Новый');
    await tester.pumpAndSettle();

    expect(find.text('C-0001 · Новый заказчик'), findsOneWidget);
  });

  testWidgets('long job number uses the full inspector row', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    const jobNumber = 'VESNA-ISOLATION-TEST-002';

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            initialJob: const ProductionJobContext(
              jobId: 'job-1',
              jobNumber: jobNumber,
              customerId: 'customer-1',
              customerName: 'Заказчик',
              customerConfirmed: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final jobValue = find.byKey(const ValueKey('active-status-value-РАБОТА'));
    expect(jobValue, findsOneWidget);
    expect(
      find.ancestor(of: jobValue, matching: find.byType(Tooltip)),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('organization job restores only its assigned reference',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    SharedPreferences.setMockInitialValues({});
    final store = ReferenceStorage(
        ownerUserId: 'guest', organizationId: 'organization-1');
    await store.saveProfile(
        id: 'reference-job-1',
        label: 'Эталон работы 1',
        bytes: base64Decode(png));
    await store.bindToJob(jobId: 'job-1', referenceId: 'reference-job-1');
    await store.saveProfile(
        id: 'reference-other',
        label: 'Эталон другой работы',
        bytes: base64Decode(png));
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            initialJob: const ProductionJobContext(
              jobId: 'job-1',
              jobNumber: 'WORK-001',
              customerId: 'customer-1',
              customerName: 'Заказчик',
              customerConfirmed: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 200));
    await tester.pumpAndSettle();
    expect((await store.loadActiveProfile())?.id, 'reference-job-1');

    final stageLabels = tester
        .widgetList<Semantics>(find.byType(Semantics))
        .map((widget) => widget.properties.label)
        .whereType<String>()
        .where((label) => label.startsWith('Образец.'))
        .toList();
    expect(
      stageLabels,
      contains('Образец. Снимите или загрузите проверяемую распечатку'),
    );
    final referenceTooltip = tester.widget<Tooltip>(
      find
          .ancestor(
            of: find.byKey(const ValueKey('active-status-value-ЭТАЛОН')),
            matching: find.byType(Tooltip),
          )
          .first,
    );
    expect(referenceTooltip.message,
        matches(RegExp(r'^ЭТАЛОН \d{2}\.\d{2}\.\d{4} \d{2}:\d{2}')));
    expect(tester.takeException(), isNull);
  });

  testWidgets('new organization job does not borrow global active reference',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    const png =
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=';
    SharedPreferences.setMockInitialValues({
      'reference_profiles_v2': jsonEncode([
        {
          'id': 'reference-other',
          'label': 'Чужой эталон',
          'bytes': png,
          'layoutProfile': null,
          'createdAt': '2026-10-26T11:00:00.000Z',
        },
      ]),
      'reference_profiles_active_id_v2': 'reference-other',
    });

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: CompareScreen(
            entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'organization-1',
              organizationName: 'Vesna',
              role: OrganizationRole.admin,
            ),
            initialJob: const ProductionJobContext(
              jobId: 'job-new',
              jobNumber: 'WORK-NEW',
              customerId: 'customer-1',
              customerName: 'Заказчик',
              customerConfirmed: true,
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Эталон. Загрузите цифровой файл',
      ),
      findsOneWidget,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reference point helper fits, focuses and closes on narrow view',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final png = base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => ReferencePointHelperDialog(
                    bytes: png,
                    imageSize: const Size(100, 100),
                    points: const [Offset(12, 18), Offset(96, 94)],
                    activeIndex: 2,
                  ),
                ),
                child: const Text('Открыть'),
              ),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Открыть'));
    await tester.pumpAndSettle();
    expect(find.text('Эталон · точка 2'), findsOneWidget);

    await tester.tap(find.byTooltip('К точке 2'));
    await tester.pump();
    await tester.tap(find.byTooltip('Увеличить'));
    await tester.pump();
    await tester.tap(find.byTooltip('Вся карта'));
    await tester.pump();
    await tester.tap(find.byTooltip('Закрыть'));
    await tester.pumpAndSettle();

    expect(find.text('Эталон · точка 2'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}

class _SampleProtocolRepository extends MockProtocolCloudRepository
    implements OrganizationProtocolLookup, OrganizationProtocolReference {
  (String, String, String, String)? requestedSource;

  @override
  Future<Uint8List?> loadOrganizationReference({
    required String organizationId,
    required String jobId,
    required String ownerUserId,
    required String protocolId,
  }) async {
    requestedSource = (organizationId, jobId, ownerUserId, protocolId);
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    );
  }

  @override
  Future<Map<(String, String), CheckProtocol>> loadOrganizationProtocols({
    required String organizationId,
    required Set<String> protocolIds,
  }) async {
    if (organizationId != 'organization-1') return const {};
    return {
      for (final protocolId in protocolIds)
        ('employee-1', protocolId): CheckProtocol.fromJson(CheckProtocol(
          id: protocolId,
          createdAt: DateTime.utc(2026, 11, 2, 10, 8),
          score: 90,
          verdict: 'Проверен',
          refSize: '100×100',
          cmpSize: '100×100',
          labId: '-',
          labMatch: null,
          aiAnalysisPerformed: protocolId == 'protocol-8',
          aiVerdict: protocolId == 'protocol-8' ? 'AI: расхождений нет' : '',
          aiReport: protocolId == 'protocol-8'
              ? const AiAnalysis(
                  verdict: 'AI: расхождений нет',
                  score: 90,
                  summary: 'На оттиске видна полоса.',
                  issues: [],
                  recommendations: ['Проверить подачу краски.'],
                )
              : null,
          stages: [
            CheckProtocolStage(
              name: 'Цвет',
              status: 'Проверен',
              metric: 'ΔE для $protocolId',
              comment: '',
            ),
          ],
        ).toJson()),
    };
  }
}

class _NineSampleWorkflowService implements ProductionWorkflowService {
  _NineSampleWorkflowService({
    this.latestStatus = 'approved',
    this.recheckedAfterBlock = false,
  });

  final bool recheckedAfterBlock;

  String latestStatus;
  String latestNote = '';
  String? changedAttempt;

  @override
  Future<void> decideInspection({
    required String attemptId,
    required String expectedStatus,
    required ProductionInspectionDecision decision,
    String note = '',
  }) async {
    if (expectedStatus != latestStatus) throw StateError('Status changed');
    changedAttempt = attemptId;
    latestStatus = decision.name;
    latestNote = note;
  }

  @override
  Future<List<ProductionInspectionHistoryItem>> listInspectionHistory({
    required String organizationId,
    String search = '',
    int limit = 100,
  }) async {
    return List.generate(
      recheckedAfterBlock ? 10 : 9,
      (index) => ProductionInspectionHistoryItem(
        attemptId: 'attempt-$index',
        jobId: 'job-1',
        jobNumber: 'WORK-001',
        customerName: 'Заказчик',
        batchNumber: 1,
        unitNumber: 1,
        unitType: ProductionUnitType.stack,
        inspectionNumber: index == 9 ? 9 : index + 1,
        attemptNumber: index == 9 ? 2 : 1,
        sampleNumber: index == 9 ? 9 : index + 1,
        recheckedAfterBlock: index == 9 && latestStatus == 'blocked',
        protocolOwnerUserId: 'employee-1',
        protocolId: 'protocol-$index',
        score: 90,
        attemptedByUserId: 'employee-1',
        attemptedByName: 'Маша',
        attemptedAt: DateTime.utc(2026, 11, 2, 10, index),
        decisionStatus: index >= 8 ? latestStatus : 'approved',
        decisionNote: index >= 8 ? latestNote : '',
      ),
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _ArchivedSampleRepository extends _SampleProtocolRepository
    implements OrganizationProtocolArchive {
  final opened = <String>[];
  final _bundles = <String, Uint8List>{};
  @override
  Future<Map<(String, String), CheckProtocol>> loadOrganizationProtocols({
    required String organizationId,
    required Set<String> protocolIds,
  }) async {
    final full = await super.loadOrganizationProtocols(
        organizationId: organizationId, protocolIds: protocolIds);
    return full.map((key, protocol) {
      final scoped = CheckProtocol.fromJson({
        ...protocol.toJson(),
        'organizationId': organizationId,
        'ownerUserId': key.$1,
        'jobId': 'job-1'
      });
      _bundles[protocol.id] = ProtocolBundle.full(scoped,
          reference: Uint8List(1), sample: Uint8List(1), preview: Uint8List(1));
      return MapEntry(
          key,
          CheckProtocol.fromJson({
            ...scoped.toJson(),
            'stages': [],
            'archiveState': 'saved',
            'archiveAssetId': 'archive-${protocol.id}'
          }));
    });
  }

  @override
  Future<({CheckProtocol protocol, Uint8List? zip})> openOrganizationProtocol(
      CheckProtocol card) async {
    opened.add(card.id);
    final zip = _bundles[card.id]!;
    return (protocol: ProtocolBundle.readProtocol(zip), zip: zip);
  }
}
