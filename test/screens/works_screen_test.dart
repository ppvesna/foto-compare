import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: depend_on_referenced_packages
import 'package:file_picker_platform_interface/file_picker_platform_interface.dart';
import 'package:photo_compare/features/organization/organization.dart';
import 'package:photo_compare/features/production/production.dart';
import 'package:photo_compare/features/protocols/protocols.dart';
import 'package:photo_compare/features/protocols/infrastructure/protocol_bundle.dart';
import 'package:photo_compare/screens/works_screen.dart';

void main() {
  testWidgets('organization history opens archive details and downloads ZIP',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final oldPicker = FilePickerPlatform.instance;
    final picker = _ArchiveFilePicker();
    FilePickerPlatform.instance = picker;
    addTearDown(() => FilePickerPlatform.instance = oldPicker);
    final repository = _HistoryArchiveRepository();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
          body: WorksScreen(
        organizationId: 'org-1',
        organizationAccess: OrganizationAccess.forRole(
            organizationId: 'org-1', role: OrganizationRole.employee),
        workflowService: _FakeWorkflowService(sampleBlocked: true),
        protocolCloudRepository: repository,
        onOpenComparison: (_) {},
        onOpenChat: (_) {},
      )),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('work-menu-job-500')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Результаты и история'));
    await tester.pumpAndSettle();
    expect(repository.opens, 0);
    await tester.tap(find.text('Открыть протокол').first);
    await tester.pumpAndSettle();
    expect(find.text('Не удалось открыть протокол: архив недоступен.'),
        findsOneWidget);
    expect(find.text('Скачать ZIP'), findsNothing);
    repository.offline = false;
    await tester.tap(find.text('Повторить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Детали из ZIP', findRichText: true),
        findsOneWidget);
    await tester.tap(find.text('Скачать ZIP'));
    await tester.pumpAndSettle();
    expect(picker.bytes, repository.zip);
    expect(picker.name, 'Trimatrix-protocol-2.zip');
    await tester.tap(find.text('Закрыть').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Открыть протокол').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Старый протокол', findRichText: true),
        findsOneWidget);
    expect(find.text('Скачать ZIP'), findsNothing);
    expect(repository.saves, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets('work register opens status and selected comparison',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakeWorkflowService();
    ProductionComparisonTarget? openedComparison;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.admin,
            ),
            workflowService: service,
            onOpenComparison: (work) => openedComparison = work,
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('VESNA-500'), findsOneWidget);
    expect(find.text('Остановлена'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('work-menu-job-500')));
    await tester.pumpAndSettle();
    expect(find.text('Результаты и история'), findsOneWidget);
    await tester.tap(find.text('Продолжить проверку'));
    await tester.pumpAndSettle();
    expect(openedComparison?.work.jobId, 'job-500');
    expect(openedComparison?.unit.id, 'unit-1');
  });

  for (final (owner, empty, missing) in [
    ('masha', false, false),
    ('other', false, false),
    ('other', true, false),
    ('', false, false),
    ('masha', true, false),
    ('masha', true, true),
  ]) {
    testWidgets(
        'Masha opens work: owner=$owner, empty=$empty, missing=$missing',
        (tester) async {
      await tester.binding.setSurfaceSize(const Size(1100, 760));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final service = _ContinuationWorkflowService(
        owner: owner,
        empty: empty,
        missing: missing,
      );
      ProductionComparisonTarget? opened;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: WorksScreen(
          organizationId: 'org-1',
          currentUserId: 'masha',
          organizationAccess: OrganizationAccess.forRole(
            organizationId: 'org-1',
            role: OrganizationRole.employee,
            functions: const {OrganizationMemberFunction.inspectionSpecialist},
          ),
          workflowService: service,
          overlayMode: true,
          onOpenComparison: (target) => opened = target,
          onOpenChat: (_) {},
        )),
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('work-row-job-500')));
      await tester.pumpAndSettle();
      final needsContinuation = missing || owner != 'masha';
      expect(service.createdBatches, needsContinuation ? 1 : 0);
      expect(service.createdUnits, needsContinuation || empty ? 1 : 0);
      expect(opened?.unit.batchId,
          needsContinuation ? 'batch-continuation' : 'batch-current');
      expect(opened?.unit.id,
          needsContinuation || empty ? 'unit-new' : 'unit-current');
      if (!missing) {
        expect(
            service.batches
                .where((b) => b.id == 'batch-old')
                .first
                .units
                .first
                .id,
            'unit-old');
      }
      expect(tester.takeException(), isNull);
      // Reopening Masha's continuation must reuse it, without more writes.
      await tester.tap(find.byKey(const ValueKey('work-row-job-500')));
      await tester.pumpAndSettle();
      expect(service.createdBatches, needsContinuation ? 1 : 0);
      expect(service.createdUnits, needsContinuation || empty ? 1 : 0);
    });
  }

  testWidgets('work history numbers real inspections instead of units',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.employee,
            ),
            workflowService: _FakeWorkflowService(sampleBlocked: true),
            onOpenComparison: (_) {},
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final workNumber = tester.widget<Text>(find.text('VESNA-500'));
    expect(workNumber.style?.color, const Color(0xFFA22D25));
    expect(find.text('В работе'), findsWidgets);
    expect(find.text('Остановлена'), findsNothing);

    await tester.tap(find.byKey(const ValueKey('work-menu-job-500')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Результаты и история'));
    await tester.pumpAndSettle();

    expect(find.text('Образец №2'), findsOneWidget);
    expect(find.textContaining('Проверен'), findsNWidgets(2));
    expect(find.text('Образец №1'), findsOneWidget);
    expect(find.text('Заблокирован'), findsOneWidget);
    expect(find.textContaining('Партия'), findsNothing);
    expect(find.textContaining('Стопа'), findsNothing);
    expect(find.textContaining('Рулон'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('customer sees work status without comparison controls',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakeWorkflowService(customerMode: true);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.customer,
            ),
            workflowService: service,
            onOpenComparison: (_) {},
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('work-menu-job-500')));
    await tester.pumpAndSettle();

    expect(find.text('В работе'), findsWidgets);
    expect(find.text('Продолжить проверку'), findsNothing);
    expect(find.text('Чат по работе'), findsOneWidget);
  });

  testWidgets('owner observes production details without working controls',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _FakeWorkflowService(readOnlyMode: true);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.owner,
            ),
            workflowService: service,
            onOpenComparison: (_) {},
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('work-menu-job-500')));
    await tester.pumpAndSettle();

    expect(find.text('Результаты и история'), findsOneWidget);
    expect(find.text('Продолжить проверку'), findsNothing);
    expect(find.text('Завершить работу'), findsNothing);
  });

  testWidgets('inspection specialist can create a new work', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 760));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            currentUserId: 'specialist-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.employee,
              functions: const {
                OrganizationMemberFunction.inspectionSpecialist,
              },
            ),
            workflowService: _FakeWorkflowService(readOnlyMode: true),
            customerDirectoryService: MockCustomerDirectoryService(),
            productionJobService: MockProductionJobService(),
            onOpenComparison: (_) {},
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('create-production-work')),
      findsOneWidget,
    );
  });

  testWidgets('work register opens as a closable archive overlay',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var closed = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.admin,
            ),
            workflowService: _FakeWorkflowService(readOnlyMode: true),
            initialView: ProductionWorkView.archived,
            overlayMode: true,
            onClose: () => closed = true,
            onOpenComparison: (_) {},
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Архив'), findsOneWidget);
    expect(find.byKey(const ValueKey('work-view-switch')), findsNothing);
    expect(find.byKey(const ValueKey('close-work-register')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('close-work-register')));
    expect(closed, isTrue);
  });

  testWidgets('active overlay opens comparison by tapping the work row',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    ProductionComparisonTarget? openedComparison;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.admin,
            ),
            workflowService: _FakeWorkflowService(),
            overlayMode: true,
            onOpenComparison: (work) => openedComparison = work,
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Проверка'), findsOneWidget);
    expect(find.byKey(const ValueKey('work-view-switch')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('work-row-job-500')));
    await tester.pumpAndSettle();

    expect(openedComparison?.work.jobId, 'job-500');
    expect(openedComparison?.unit.id, 'unit-1');

    await tester.tap(find.byKey(const ValueKey('work-menu-job-500')));
    await tester.pumpAndSettle();
    expect(find.text('Продолжить проверку'), findsNothing);
    expect(find.text('Результаты и история'), findsOneWidget);
  });

  testWidgets(
      'repeat inspection creates a fresh unit before opening comparison',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(900, 680));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final service = _RepeatWorkflowService();
    ProductionComparisonTarget? openedComparison;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: WorksScreen(
            organizationId: 'org-1',
            currentUserId: 'admin-1',
            organizationAccess: OrganizationAccess.forRole(
              organizationId: 'org-1',
              role: OrganizationRole.admin,
            ),
            workflowService: service,
            initialView: ProductionWorkView.archived,
            overlayMode: true,
            onOpenComparison: (target) => openedComparison = target,
            onOpenChat: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('work-menu-job-repeat')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Повторная проверка'));
    await tester.pumpAndSettle();

    expect(service.restored, isTrue);
    expect(service.createdBatch, isTrue);
    expect(service.createdUnit, isTrue);
    expect(openedComparison?.work.jobStatus, 'active');
    expect(openedComparison?.unit.id, 'unit-repeat');
  });
}

class _RepeatWorkflowService extends _FakeWorkflowService {
  bool restored = false;
  bool createdBatch = false;
  bool createdUnit = false;

  @override
  ProductionWorkSummary get work => ProductionWorkSummary(
        jobId: 'job-repeat',
        jobNumber: 'test 111',
        customerId: 'customer-1',
        customerName: 'VESNA-CLIENT-TEST',
        jobStatus: restored ? 'active' : 'completed',
        stage: ProductionStage.qualityControl,
        flowState: restored
            ? ProductionFlowState.ready
            : ProductionFlowState.completed,
        activeBlockCount: 0,
        updatedAt: DateTime.utc(2026, 10, 9),
        canAdvance: true,
        canAssignControllers: false,
        canBlock: true,
        canUnblock: true,
        isCustomerView: false,
        canCreateBatch: true,
        canComplete: true,
        canRestore: !restored,
      );

  @override
  Future<ProductionWorkPage> listWorks({
    required String organizationId,
    String search = '',
    ProductionWorkView view = ProductionWorkView.active,
    DateTime? cursorUpdatedAt,
    String? cursorId,
    int pageSize = 50,
  }) async =>
      ProductionWorkPage(
        items: view == ProductionWorkView.archived && !restored ? [work] : [],
        hasMore: false,
      );

  @override
  Future<void> restoreWork(String jobId) async => restored = true;

  @override
  Future<String> createBatch({
    required String jobId,
    String? employeeUserId,
    required String reason,
    String machine = '',
    String material = '',
    String format = '',
    String inks = '',
  }) async {
    expect(restored, isTrue);
    expect(employeeUserId, 'admin-1');
    expect(reason, 'Повторная проверка образца');
    createdBatch = true;
    return 'batch-repeat';
  }

  @override
  Future<String> createUnit({
    required String batchId,
    required ProductionUnitType type,
  }) async {
    expect(batchId, 'batch-repeat');
    expect(type, ProductionUnitType.stack);
    createdUnit = true;
    return 'unit-repeat';
  }

  @override
  Future<ProductionWorkDetail> loadWork(String jobId) async =>
      ProductionWorkDetail(
        summary: work,
        blocks: const [],
        history: const [],
        batches: [
          ProductionBatch(
            id: 'batch-legacy',
            number: 1,
            employeeName: 'Маша',
            reason: 'Работа создана',
            machine: '',
            material: '',
            format: '',
            inks: '',
            createdAt: DateTime.utc(2026, 10, 3),
          ),
          if (createdBatch)
            ProductionBatch(
              id: 'batch-repeat',
              number: 2,
              employeeUserId: 'admin-1',
              employeeName: 'Анна',
              reason: 'Повторная проверка образца',
              machine: '',
              material: '',
              format: '',
              inks: '',
              createdAt: DateTime.utc(2026, 10, 9),
              units: createdUnit
                  ? [
                      ProductionWorkUnit(
                        id: 'unit-repeat',
                        batchId: 'batch-repeat',
                        batchNumber: 2,
                        number: 1,
                        type: ProductionUnitType.stack,
                        state: ProductionUnitState.checking,
                        inspectionCount: 0,
                        attemptCount: 0,
                        latestScore: null,
                        createdAt: DateTime.utc(2026, 10, 9),
                      ),
                    ]
                  : const [],
            ),
        ],
      );
}

class _FakeWorkflowService implements ProductionWorkflowService {
  final bool customerMode;
  final bool readOnlyMode;
  final bool sampleBlocked;

  _FakeWorkflowService({
    this.customerMode = false,
    this.readOnlyMode = false,
    this.sampleBlocked = false,
  });

  ProductionWorkSummary get work => ProductionWorkSummary(
        jobId: 'job-500',
        jobNumber: 'VESNA-500',
        customerId: 'customer-1',
        customerName: 'Заказчик 500',
        jobStatus: 'active',
        stage: ProductionStage.printing,
        flowState: sampleBlocked
            ? ProductionFlowState.ready
            : ProductionFlowState.blocked,
        activeBlockCount: sampleBlocked ? 0 : 1,
        hasBlockedSamples: sampleBlocked,
        updatedAt: DateTime.utc(2026, 10, 3),
        canAdvance: !customerMode && !readOnlyMode,
        canAssignControllers: false,
        canBlock: !customerMode && !readOnlyMode,
        canUnblock: !customerMode && !readOnlyMode,
        isCustomerView: customerMode,
        canCreateBatch: !customerMode && !readOnlyMode,
        canComplete: !customerMode && !readOnlyMode,
        canRestore: false,
      );

  @override
  Stream<void> watchWorks(String organizationId) => const Stream.empty();

  @override
  Future<ProductionWorkPage> listWorks({
    required String organizationId,
    String search = '',
    ProductionWorkView view = ProductionWorkView.active,
    DateTime? cursorUpdatedAt,
    String? cursorId,
    int pageSize = 50,
  }) async =>
      ProductionWorkPage(items: [work], hasMore: false);

  @override
  Future<ProductionWorkDetail> loadWork(String jobId) async =>
      ProductionWorkDetail(
        summary: work,
        blocks: [
          ProductionJobBlock(
            id: 'block-1',
            stage: ProductionStage.printing,
            scopeLabel: 'Листы 120–180',
            reason: 'Полоса по краю',
            customerVisible: true,
            createdByName: 'Маша',
            createdAt: DateTime.utc(2026, 10, 3),
            resolutionNote: '',
          ),
        ],
        history: [
          ProductionStageEvent(
            id: 'event-1',
            toStage: ProductionStage.printing,
            eventType: 'blocked',
            note: 'Полоса по краю',
            actorName: 'Маша',
            createdAt: DateTime.utc(2026, 10, 3),
          ),
        ],
        batches: customerMode
            ? const []
            : [
                ProductionBatch(
                  id: 'batch-1',
                  number: 1,
                  employeeName: 'Маша',
                  reason: 'Работа создана',
                  machine: '',
                  material: 'Бумага',
                  format: '',
                  inks: '',
                  createdAt: DateTime.utc(2026, 10, 3),
                  units: [
                    ProductionWorkUnit(
                      id: 'unit-1',
                      batchId: 'batch-1',
                      batchNumber: 1,
                      number: 1,
                      type: ProductionUnitType.stack,
                      state: ProductionUnitState.blocked,
                      inspectionCount: 1,
                      attemptCount: 2,
                      latestScore: 82.4,
                      createdAt: DateTime.utc(2026, 10, 3),
                    ),
                  ],
                ),
              ],
      );

  @override
  Future<List<ProductionWorker>> listWorkers(String jobId) async => const [];

  @override
  Future<List<ProductionWorker>> listOrganizationWorkers(
    String organizationId,
  ) async =>
      const [];

  @override
  Future<List<ProductionInspectionHistoryItem>> listInspectionHistory({
    required String organizationId,
    String search = '',
    int limit = 100,
  }) async {
    if (customerMode) return const [];
    return [
      ProductionInspectionHistoryItem(
        attemptId: 'attempt-2',
        jobId: 'job-500',
        jobNumber: 'VESNA-500',
        customerName: 'Заказчик 500',
        batchNumber: 1,
        unitNumber: 1,
        unitType: ProductionUnitType.stack,
        inspectionNumber: 2,
        attemptNumber: 1,
        protocolOwnerUserId: 'employee-1',
        protocolId: 'protocol-2',
        score: 93.2,
        attemptedByUserId: 'employee-1',
        attemptedByName: 'Маша',
        attemptedAt: DateTime.utc(2026, 10, 3, 11),
        decisionStatus: 'checking',
        decisionNote: '',
      ),
      ProductionInspectionHistoryItem(
        attemptId: 'attempt-1',
        jobId: 'job-500',
        jobNumber: 'VESNA-500',
        customerName: 'Заказчик 500',
        batchNumber: 1,
        unitNumber: 1,
        unitType: ProductionUnitType.stack,
        inspectionNumber: 1,
        attemptNumber: 1,
        protocolOwnerUserId: 'employee-1',
        protocolId: 'protocol-1',
        score: 82.4,
        attemptedByUserId: 'employee-1',
        attemptedByName: 'Маша',
        attemptedAt: DateTime.utc(2026, 10, 3, 10),
        decisionStatus: 'blocked',
        decisionNote: 'Полоса по краю',
      ),
    ];
  }

  @override
  Future<String> createBatch({
    required String jobId,
    String? employeeUserId,
    required String reason,
    String machine = '',
    String material = '',
    String format = '',
    String inks = '',
  }) async =>
      'batch-2';

  @override
  Future<String> createUnit({
    required String batchId,
    required ProductionUnitType type,
  }) async =>
      'unit-2';

  @override
  Future<String> recordInspectionAttempt({
    required String unitId,
    required String protocolId,
    required double score,
  }) async =>
      'inspection-1';

  @override
  Future<String> recordInspectionRetry({
    required String attemptId,
    required String protocolId,
    required double score,
  }) async =>
      'inspection-1';

  @override
  Future<void> decideInspection({
    required String attemptId,
    required String expectedStatus,
    required ProductionInspectionDecision decision,
    String note = '',
  }) async {}

  @override
  Future<void> blockUnit({
    required String unitId,
    required String reason,
  }) async {}

  @override
  Future<void> completeWork(String jobId) async {}

  @override
  Future<void> restoreWork(String jobId) async {}

  @override
  Future<ProductionStage> advanceStage(String jobId,
          {String note = ''}) async =>
      ProductionStage.qualityControl;

  @override
  Future<String> blockWork({
    required String jobId,
    required String scopeLabel,
    required String reason,
    bool customerVisible = false,
  }) async =>
      'block-2';

  @override
  Future<void> resolveBlock(String blockId, {String note = ''}) async {}

  @override
  Future<List<ProductionControllerCandidate>> listControllerCandidates(
    String jobId,
  ) async =>
      const [];

  @override
  Future<void> setController({
    required String jobId,
    required String userId,
    required bool canBlock,
    required bool canUnblock,
  }) async {}
}

class _ContinuationWorkflowService extends _FakeWorkflowService {
  final List<ProductionBatch> batches = [];
  int createdBatches = 0;
  int createdUnits = 0;

  _ContinuationWorkflowService(
      {required String owner, required bool empty, required bool missing}) {
    if (missing) return;
    batches.add(_batch('batch-old', 1, 'other', units: [
      _unit('unit-old', 'batch-old', 1),
    ]));
    if (!missing) {
      batches.add(_batch('batch-current', 2, owner,
          units: empty
              ? []
              : [
                  _unit('unit-current', 'batch-current', 2),
                ]));
    }
  }

  ProductionBatch _batch(String id, int number, String owner,
          {List<ProductionWorkUnit> units = const []}) =>
      ProductionBatch(
        id: id,
        number: number,
        employeeUserId: owner,
        employeeName: owner,
        reason: 'Проверка',
        machine: 'Станок',
        material: 'Бумага',
        format: 'А4',
        inks: 'CMYK',
        createdAt: DateTime.utc(2026, 11, number),
        units: units,
      );

  ProductionWorkUnit _unit(String id, String batchId, int batchNumber) =>
      ProductionWorkUnit(
        id: id,
        batchId: batchId,
        batchNumber: batchNumber,
        number: 1,
        type: ProductionUnitType.stack,
        state: ProductionUnitState.checking,
        inspectionCount: 0,
        attemptCount: 0,
        latestScore: null,
        createdAt: DateTime.utc(2026, 11, 1),
      );

  @override
  Future<ProductionWorkDetail> loadWork(String jobId) async =>
      ProductionWorkDetail(
          summary: work,
          blocks: const [],
          history: const [],
          batches: List.of(batches));

  @override
  Future<String> createBatch(
      {required String jobId,
      String? employeeUserId,
      required String reason,
      String machine = '',
      String material = '',
      String format = '',
      String inks = ''}) async {
    expect(employeeUserId, 'masha');
    expect(machine, batches.isEmpty ? '' : 'Станок');
    expect(material, batches.isEmpty ? '' : 'Бумага');
    expect(format, batches.isEmpty ? '' : 'А4');
    expect(inks, batches.isEmpty ? '' : 'CMYK');
    createdBatches++;
    batches.add(_batch('batch-continuation', 3, employeeUserId!));
    return 'batch-continuation';
  }

  @override
  Future<String> createUnit(
      {required String batchId, required ProductionUnitType type}) async {
    final index = batches.indexWhere((batch) => batch.id == batchId);
    final batch = batches[index];
    // Reproduces the server's P0001 restriction for a foreign batch.
    if (batch.employeeUserId != 'masha') {
      throw StateError('P0001: create a new continuation batch');
    }
    createdUnits++;
    batches[index] = _batch(batch.id, batch.number, batch.employeeUserId,
        units: [_unit('unit-new', batch.id, batch.number)]);
    return 'unit-new';
  }
}

class _ArchiveFilePicker extends FilePickerPlatform {
  Uint8List? bytes;
  String? name;
  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    this.bytes = bytes;
    name = fileName;
    return Uri.file('/tmp/$fileName');
  }
}

class _HistoryArchiveRepository extends MockProtocolCloudRepository
    implements OrganizationProtocolLookup, OrganizationProtocolArchive {
  bool offline = true;
  int opens = 0;
  CheckProtocol _full(String id) => CheckProtocol(
          id: id,
          ownerUserId: 'employee-1',
          organizationId: 'org-1',
          jobId: 'job-500',
          createdAt: DateTime.utc(2026, 12, 30),
          score: 90,
          verdict: 'OK',
          refSize: '',
          cmpSize: '',
          labId: '',
          labMatch: null,
          stages: [
            CheckProtocolStage(
                name: 'OCR',
                status: 'OK',
                metric: '',
                comment:
                    id == 'protocol-2' ? 'Детали из ZIP' : 'Старый протокол')
          ]);
  late final zip = ProtocolBundle.full(_full('protocol-2'),
      reference: Uint8List(1), sample: Uint8List(1), preview: Uint8List(1));
  @override
  Future<Map<(String, String), CheckProtocol>> loadOrganizationProtocols({
    required String organizationId,
    required Set<String> protocolIds,
  }) async =>
      {
        for (final id in protocolIds)
          ('employee-1', id): id == 'protocol-2'
              ? CheckProtocol.fromJson({
                  ..._full(id).toJson(),
                  'stages': [],
                  'archiveAssetId': 'archive-2',
                  'archiveState': 'saved'
                })
              : _full(id),
      };
  @override
  Future<({CheckProtocol protocol, Uint8List? zip})> openOrganizationProtocol(
      CheckProtocol card) async {
    opens++;
    if (card.archiveAssetId.isEmpty) return (protocol: card, zip: null);
    if (offline) throw StateError('offline');
    return (protocol: ProtocolBundle.readProtocol(zip), zip: zip);
  }
}
