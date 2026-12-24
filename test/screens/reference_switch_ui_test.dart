import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photo_compare/features/billing/billing.dart';
import 'package:photo_compare/features/organization/organization.dart';
import 'package:photo_compare/features/references/references.dart';
import 'package:photo_compare/main.dart' show GuestComparisonShell;
import 'package:photo_compare/screens/compare_screen.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('reference picker follows A → B → guest → A', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1100, 700));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    SharedPreferences.setMockInitialValues({});
    final png = base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=');
    const owners = ['A', 'B', 'guest'];
    for (final owner in owners) {
      final store = ReferenceStorage(ownerUserId: owner);
      await tester.runAsync(() async {
        await store.saveProfile(
            id: 'same-id', label: 'Эталон $owner', bytes: png);
      });
      addTearDown(store.clear);
    }

    for (final owner in [...owners, 'A']) {
      await tester.pumpWidget(MaterialApp(
        home: owner == 'guest'
            ? GuestComparisonShell(onExit: () {})
            : Scaffold(
                body: CompareScreen(
                  key: ValueKey(owner),
                  historyOwnerId: owner,
                  organizationAccess: OrganizationAccess.personal(),
                  entitlements: EntitlementSnapshot.forPlan(PlanTier.pro),
                ),
              ),
      ));
      await tester.pumpAndSettle();
      // Let the browser finish the queued IndexedDB read before opening the menu.
      await tester
          .runAsync(() => ReferenceStorage(ownerUserId: owner).loadProfiles());
      await tester.pumpAndSettle();
      await tester
          .tap(find.byKey(const ValueKey('workspace-mode-reference-menu')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Выбрать сохранённый'));
      await tester.pumpAndSettle();
      expect(find.text('Выберите эталон'), findsOneWidget);
      for (final candidate in owners) {
        expect(find.text('Эталон $candidate'),
            candidate == owner ? findsOneWidget : findsNothing,
            reason: 'Открыт экран пользователя $owner');
      }
      await tester.tapAt(const Offset(20, 20));
      await tester.pumpAndSettle();
    }
  });
}
