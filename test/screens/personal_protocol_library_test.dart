import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:photo_compare/capabilities/storage/storage.dart';
import 'package:photo_compare/features/protocols/protocols.dart';

void main() {
  testWidgets('finished personal check archives, restores and opens retry',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    CheckHistoryService.checks.value = [];
    final repository = GoogleDriveProtocolCloudRepository(
        storage: MockCloudStorage(location: AssetStorageLocation.googleDrive),
        ownerUserId: 'owner');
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
    await repository.saveProtocol(p,
        referenceImage: Uint8List.fromList([1]),
        sampleImage: Uint8List.fromList([2]),
        previewPng: Uint8List.fromList([3]));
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
    await tester.pumpAndSettle();
    expect(find.textContaining('образец №1'), findsOneWidget);
    final menu = find.byKey(const ValueKey('personal-check-menu-check'));
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('В архив'));
    await tester.pumpAndSettle();
    expect(find.textContaining('образец №1'), findsNothing);
    await tester.tap(find.text('Архив'));
    await tester.pumpAndSettle();
    expect(find.textContaining('образец №1'), findsOneWidget);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Вернуть в работу'));
    await tester.pumpAndSettle();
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
        (await repository.listAccessibleProtocols()).single.protocol.archived,
        isFalse);
    expect(tester.takeException(), isNull);
  });
}
