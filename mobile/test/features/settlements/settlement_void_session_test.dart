import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';
import '../../fakes/settlements_fakes.dart';

void withSettlement(SessionApp app) =>
    app.settlements.settlements = [testSettlement];

void main() {
  dialogSessionTests([
    DialogCase(
      name: 'Group page Void settlement',
      action: 'void-settlement',
      path: AppRoutes.groupDetailPath(testGroup.id),
      opener: find.byTooltip('Void settlement'),
      title: 'Void settlement?',
      confirm: 'Void settlement',
      scroll: true,
      arrange: withSettlement,
    ),
    DialogCase(
      name: 'Settlement history Void',
      action: 'void-settlement',
      path: AppRoutes.settlementHistoryPath(testGroup.id),
      opener: find.widgetWithText(TextButton, 'Void'),
      title: 'Void settlement?',
      confirm: 'Void',
      arrange: withSettlement,
    ),
  ]);

  // Read-only, but it shows A's record: it closes with A's session.
  for (final change in SessionChange.values) {
    testWidgets('settlement details close after ${change.name}', (
      tester,
    ) async {
      final app = SessionApp();
      withSettlement(app);
      await app.start(tester);
      app.container
          .read(appRouterProvider)
          .go(AppRoutes.settlementHistoryPath(testGroup.id));
      await tester.pumpAndSettle();
      await tester.tap(find.text(testSettlement.statement));
      await tester.pumpAndSettle();
      expect(find.text('Settlement details'), findsOneWidget);
      await app.session.change(tester, change);
      expect(
        app.container.read(authenticationControllerProvider).state.user?.id,
        finalAccount[change],
      );
      expect(find.text('Settlement details'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The row built for A, tapped after the change and before the next
    // frame, opens nothing.
    testWidgets('a stale settlement row tap after ${change.name} shows no '
        'details', (tester) async {
      final app = SessionApp();
      withSettlement(app);
      await app.start(tester);
      app.container
          .read(appRouterProvider)
          .go(AppRoutes.settlementHistoryPath(testGroup.id));
      await tester.pumpAndSettle();
      await app.session.change(tester, change, frame: false);
      await tester.tap(
        find.text(testSettlement.statement),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(find.text('Settlement details'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  // Control for the stale row tap above.
  testWidgets('a settlement row tap in its own session shows details', (
    tester,
  ) async {
    final app = SessionApp();
    withSettlement(app);
    await app.start(tester);
    app.container
        .read(appRouterProvider)
        .go(AppRoutes.settlementHistoryPath(testGroup.id));
    await tester.pumpAndSettle();
    await tester.tap(find.text(testSettlement.statement));
    await tester.pumpAndSettle();
    expect(find.text('Settlement details'), findsOneWidget);
  });
}
