import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';

void main() {
  testWidgets('conflict warning disables only its own row after refresh',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    final repo = _LibraryFixture();
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: PersonalProtocolLibrary(
            repository: repo, ownerUserId: 'owner', onRetry: (_) {})));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Обновить'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Конфликт версий в Google Drive · ревизия 1'),
        findsOneWidget);
    for (final id in ['one', 'two', 'three']) {
      final menu = tester.widget<PopupMenuButton<String>>(
          find.byKey(ValueKey('personal-check-menu-$id')));
      expect(menu.enabled, id != 'one');
    }
    await tester.tap(find.byKey(const ValueKey('personal-check-menu-two')));
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<PopupMenuItem<String>>(find.ancestor(
                of: find.text('Скачать проверку (ZIP)'),
                matching: find.byType(PopupMenuItem<String>)))
            .enabled,
        isTrue);
  });

  testWidgets('finished personal check archives, restores and opens retry',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    final p = CheckProtocol(
        id: 'check',
        ownerUserId: 'owner',
        createdAt: DateTime.utc(2026, 12, 19),
        score: 90,
        verdict: 'OK',
        refSize: '',
        cmpSize: '',
        labId: '',
        labMatch: null,
        stages: [],
        inspectionDecision: 'approved');
    final repository = (await tester.runAsync(() async {
      final repo = GoogleDriveProtocolCloudRepository(
          storage: MockCloudStorage(location: AssetStorageLocation.googleDrive),
          ownerUserId: 'owner');
      await repo.saveProtocol(p,
          referenceImage: Uint8List.fromList([1]),
          sampleImage: Uint8List.fromList([2]),
          previewPng: Uint8List.fromList([3]));
      return repo;
    }))!;
    CheckProtocol? retry;
    await tester.binding.setSurfaceSize(const Size(1100, 800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
        home: Builder(
            builder: (context) => Scaffold(
                body: TextButton(
                    onPressed: () => showDialog<void>(
                        context: context,
                        builder: (_) => PersonalProtocolLibrary(
                            repository: repository,
                            ownerUserId: 'owner',
                            onRetry: (p) => retry = p)),
                    child: const Text('Открыть'))))));
    await tester.tap(find.text('Открыть'));
    await _waitForText(tester, 'образец №1');
    expect(find.textContaining('образец №1'), findsOneWidget);
    final menu = find.byKey(const ValueKey('personal-check-menu-check'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('В архив'));
    await _waitForText(tester, 'Проверок пока нет');
    expect(find.textContaining('образец №1'), findsNothing);
    await tester.tap(find.text('Архив'));
    await tester.pumpAndSettle();
    expect(find.textContaining('образец №1'), findsOneWidget);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Вернуть в работу'));
    await _waitForText(tester, 'Архив пуст');
    expect(find.textContaining('образец №1'), findsNothing);
    await tester.tap(find.text('Рабочие'));
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Проверить ещё раз'));
    await tester.pumpAndSettle();
    expect(retry?.id, 'check');
    expect(find.byType(PersonalProtocolLibrary), findsNothing);
    expect(
        (await tester.runAsync(() => repository.listAccessibleProtocols()))!
            .single
            .protocol
            .archived,
        isFalse);
    expect(tester.takeException(), isNull);
  });
}

Future<void> _waitForText(WidgetTester tester, String label) async {
  final target = find.textContaining(label);
  for (var frame = 0; frame < 50; frame++) {
    await tester.pump(const Duration(milliseconds: 20));
    if (target.evaluate().isNotEmpty) return;
    // Let pending browser work complete between simulated frames.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  }
  expect(target, findsOneWidget);
}

class _LibraryFixture extends GoogleDriveProtocolCloudRepository {
  _LibraryFixture() : super(storage: MockCloudStorage(), ownerUserId: 'owner');

  @override
  Future<List<CloudProtocolRecord>> listAccessibleProtocols(
          {int limit = 30}) async =>
      [
        for (final id in ['one', 'two', 'three'])
          CloudProtocolRecord(
              protocol: CheckProtocol(
                  id: id,
                  ownerUserId: 'owner',
                  createdAt: DateTime.utc(2026),
                  score: 90,
                  verdict: 'OK',
                  refSize: '',
                  cmpSize: '',
                  labId: '',
                  labMatch: null,
                  stages: const []),
              ownerUserId: 'owner',
              conflictRevision: id == 'one' ? 1 : null)
      ];
}
