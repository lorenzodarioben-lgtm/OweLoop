import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// Starts as A with the Add guest dialog open and a name typed.
Future<SessionApp> openAddGuest(WidgetTester tester) async {
  final app = SessionApp();
  app.groups.addedGuest = const GroupMember(
    id: 'sam-member',
    displayName: 'Sam',
    role: GroupRole.member,
    userId: null,
  );
  await app.start(tester);
  app.container
      .read(appRouterProvider)
      .go(AppRoutes.groupDetailPath(testGroup.id));
  await tester.pumpAndSettle();
  await tester.tap(find.widgetWithText(OutlinedButton, 'Add guest').first);
  await tester.pumpAndSettle();
  await tester.enterText(dialogField('Guest display name'), 'Sam');
  return app;
}

void main() {
  // The barrier is tapped while the add is in flight, and the add then
  // succeeds. Only the dialog may close: the group page beneath stays.
  for (final ms in [20, 1000]) {
    testWidgets('an add completing ${ms}ms after the dialog is dismissed '
        'keeps the group page', (tester) async {
      final app = await openAddGuest(tester);
      final hold = Completer<GroupMember>();
      app.groups.addGuestHandler = ({required groupId, required input}) =>
          hold.future;
      await tester.tap(dialogButton('Add guest'));
      await tester.pump();
      // The barrier, outside the dialog.
      await tester.tapAt(const Offset(5, 5));
      await tester.pump(Duration(milliseconds: ms));
      hold.complete(app.groups.addedGuest!);
      await tester.pumpAndSettle();
      expect(app.log.calls, ['guest:${testUser.id}']);
      expect(find.text('Add a guest'), findsNothing);
      expect(find.text('Group details'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  // The keyboard's done action submits without a pointer, so the shared
  // pointer cases do not cover it. A's dialog is still mounted here, before
  // the next frame.
  for (final change in [null, ...SessionChange.values]) {
    final when = change == null ? 'in its own session' : 'after ${change.name}';
    testWidgets('a keyboard submit of Add guest $when', (tester) async {
      final app = await openAddGuest(tester);
      if (change != null) {
        await app.session.change(tester, change, frame: false);
      }
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(
        app.log.calls,
        change == null ? ['guest:${testUser.id}'] : isEmpty,
      );
      expect(find.text('Add a guest'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
