import 'dart:async';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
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

/// Activates [button] as a screen reader does. After a route is removed the
/// navigator drops pointers until the next frame, so a tap never arrives; this
/// does. A missing node or action is ignored silently, so both are checked.
void activate(WidgetTester tester, Finder button) {
  final node = tester.getSemantics(button);
  expect(node.attached, isTrue, reason: 'no semantics node to activate');
  expect(
    node.getSemanticsData().hasAction(SemanticsAction.tap),
    isTrue,
    reason: 'the node cannot be activated',
  );
  tester.binding.performSemanticsAction(
    SemanticsActionEvent(
      type: SemanticsAction.tap,
      viewId: tester.view.viewId,
      nodeId: node.id,
    ),
  );
}

/// Runs [change], or replaces the session of the same account when null,
/// without pumping a frame, and checks that the session really moved.
Future<void> changeWithoutFrame(
  WidgetTester tester,
  SessionApp app,
  SessionChange? change,
) async {
  final auth = app.container.read(authenticationControllerProvider);
  final before = auth.authenticatedSession;
  expect(auth.isCurrentSession(before), isTrue);
  if (change == null) {
    app.session.auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.userUpdated,
        user: testUser,
      ),
    );
    await tester.idle();
  } else {
    await app.session.change(tester, change, frame: false);
  }
  expect(app.account, change == null ? testUser.id : finalAccount[change]);
  expect(auth.isCurrentSession(before), isFalse);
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

  testWidgets('Add guest activated by a screen reader in its own session '
      'adds the guest', (tester) async {
    final app = await openAddGuest(tester);
    activate(tester, dialogButton('Add guest'));
    await tester.pumpAndSettle();
    expect(app.log.calls, ['guest:${testUser.id}']);
    expect(find.text('Add a guest'), findsNothing);
    expect(find.text('Group details'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // The dialog's route is removed on the change, but its buttons can still be
  // activated until the next frame.
  for (final change in [...SessionChange.values, null]) {
    final name = change?.name ?? 'a same-account session replacement';
    for (final label in ['Add guest', 'Cancel']) {
      testWidgets('$label activated before the next frame after $name sends '
          'nothing', (tester) async {
        final app = await openAddGuest(tester);
        await changeWithoutFrame(tester, app, change);
        expect(find.text('Add a guest'), findsOneWidget);
        activate(
          tester,
          label == 'Cancel'
              ? find.widgetWithText(TextButton, 'Cancel')
              : dialogButton('Add guest'),
        );
        await tester.pumpAndSettle();
        expect(app.log.calls, isEmpty);
        expect(find.text('Add a guest'), findsNothing);
        expect(
          find.text(
            change == SessionChange.signOut ? 'Sign in' : 'Group details',
          ),
          findsWidgets,
        );
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('Add guest activated before the next frame after the dialog is '
      'dismissed sends nothing', (tester) async {
    final app = await openAddGuest(tester);
    await tester.tapAt(const Offset(5, 5));
    expect(find.text('Add a guest'), findsOneWidget);
    activate(tester, dialogButton('Add guest'));
    await tester.pumpAndSettle();
    expect(app.log.calls, isEmpty);
    expect(find.text('Add a guest'), findsNothing);
    expect(find.text('Group details'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Neither the keyboard nor the text toolbar is a route, so the dialog stays
  // current beneath them.
  testWidgets('Add guest still submits with the keyboard and the text toolbar '
      'open', (tester) async {
    final app = await openAddGuest(tester);
    tester.view.viewInsets = const FakeViewPadding(bottom: 600);
    addTearDown(tester.view.resetViewInsets);
    await tester.longPress(dialogField('Guest display name'));
    await tester.pumpAndSettle();
    expect(find.byType(AdaptiveTextSelectionToolbar), findsOneWidget);
    expect(tester.testTextInput.isVisible, isTrue);
    activate(tester, dialogButton('Add guest'));
    await tester.pumpAndSettle();
    expect(app.log.calls, ['guest:${testUser.id}']);
    expect(find.text('Add a guest'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
