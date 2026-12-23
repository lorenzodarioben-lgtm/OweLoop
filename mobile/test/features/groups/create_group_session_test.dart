import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/groups/presentation/create_group_screen.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const sameAccountReload = AuthSessionEvent(
  type: AuthSessionEventType.userUpdated,
  user: testUser,
);

const newGroup = AppGroup(
  id: 'new-group',
  name: 'Flat',
  currencyCode: 'AUD',
  currentUserRole: GroupRole.owner,
);

String location(SessionApp app) => app.container
    .read(appRouterProvider)
    .routerDelegate
    .currentConfiguration
    .uri
    .path;

final createButton = find.widgetWithText(FilledButton, 'Create group');
final createScreen = find.byType(CreateGroupScreen, skipOffstage: false);

class CreateGroupApp {
  final app = SessionApp();

  /// `name:account` for each create request, in call order.
  final created = <String>[];

  /// The next create request, then the group reload after it, wait for
  /// these completers.
  Completer<void>? holdCreate;
  Completer<void>? holdReload;
}

/// Starts as A with the Create group form filled in.
Future<CreateGroupApp> openForm(WidgetTester tester) async {
  final harness = CreateGroupApp();
  final app = harness.app;
  app.groups.createGroupHandler = (input) async {
    harness.created.add('${input.name}:${app.account}');
    final hold = harness.holdCreate;
    harness.holdCreate = null;
    await hold?.future;
    final reload = harness.holdReload;
    harness.holdReload = null;
    if (reload != null) {
      app.groups.loadGroupsHandler = () async {
        app.groups.loadGroupsHandler = null;
        await reload.future;
        return [testGroup, newGroup];
      };
    }
    return newGroup;
  };
  await app.start(tester);
  app.container.read(appRouterProvider).push(AppRoutes.newGroup);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Group name'),
    'Flat',
  );
  await tester.tap(find.text('Currency'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('AUD').last);
  await tester.pumpAndSettle();
  return harness;
}

/// Queues [change], or a same-account session replacement when null, and
/// runs microtasks without a frame. Returns the account signed in afterwards.
Future<String?> changeSession(
  WidgetTester tester,
  SessionApp app,
  SessionChange? change,
) async {
  if (change == null) {
    app.session.auth.emit(sameAccountReload);
    await tester.idle();
    return testUser.id;
  }
  return app.session.change(tester, change, frame: false);
}

String changeName(SessionChange? change) =>
    change?.name ?? 'a same-account session replacement';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;

  testWidgets('Create group in its own session creates and opens the group', (
    tester,
  ) async {
    final harness = await openForm(tester);
    await tester.tap(createButton);
    await tester.pumpAndSettle();
    expect(harness.created, ['Flat:${testUser.id}']);
    expect(location(harness.app), AppRoutes.groupDetailPath(newGroup.id));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Create group with the keyboard open opens the group', (
    tester,
  ) async {
    final harness = await openForm(tester);
    await tester.showKeyboard(find.widgetWithText(TextFormField, 'Group name'));
    expect(tester.testTextInput.isVisible, isTrue);
    await tester.tap(createButton);
    await tester.pumpAndSettle();
    expect(harness.created, ['Flat:${testUser.id}']);
    expect(location(harness.app), AppRoutes.groupDetailPath(newGroup.id));
    expect(tester.takeException(), isNull);
  });

  testWidgets('Create group while the currency menu is still closing opens '
      'the group', (tester) async {
    final harness = await openForm(tester);
    await tester.tap(find.text('AUD'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USD').last);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    await tester.tap(createButton);
    await tester.pumpAndSettle();
    expect(harness.created, ['Flat:${testUser.id}']);
    expect(location(harness.app), AppRoutes.groupDetailPath(newGroup.id));
    expect(tester.takeException(), isNull);
  });

  // The menu is on top of the form when the create completes: it was opened in
  // the same frame as the tap, before the form was disabled.
  testWidgets('a create completing under an open currency menu opens the '
      'group', (tester) async {
    final harness = await openForm(tester);
    final hold = harness.holdCreate = Completer<void>();
    await tester.tap(createButton);
    await tester.tap(find.text('AUD'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('USD'), findsWidgets);
    hold.complete();
    await tester.pumpAndSettle();
    expect(harness.created, ['Flat:${testUser.id}']);
    expect(location(harness.app), AppRoutes.groupDetailPath(newGroup.id));
    expect(tester.takeException(), isNull);
  });

  // Back is pressed while the create is in flight. At 20ms and 100ms the form
  // is still playing its exit transition, so it is mounted but no longer the
  // current page; at 2000ms it is gone. The user stays where Back led.
  for (final ms in [20, 100, 2000]) {
    testWidgets('a create completing ${ms}ms after Back keeps the user home', (
      tester,
    ) async {
      final harness = await openForm(tester);
      final hold = harness.holdCreate = Completer<void>();
      await tester.tap(createButton);
      await tester.pump();
      expect(harness.created, ['Flat:${testUser.id}']);
      await tester.pageBack();
      await tester.pump();
      await tester.pump(Duration(milliseconds: ms));
      expect(
        createScreen,
        ms < 2000 ? findsOneWidget : findsNothing,
        reason: 'the exit transition is not where this case needs it',
      );
      hold.complete();
      await tester.pumpAndSettle();
      expect(location(harness.app), AppRoutes.home);
      expect(createScreen, findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  for (final change in [...SessionChange.values, null]) {
    final name = changeName(change);

    // The form was built for A and its button is tapped after the change,
    // before the next frame.
    testWidgets('a Create group tap before the next frame after $name '
        'creates nothing and closes the form', (tester) async {
      final harness = await openForm(tester);
      await changeSession(tester, harness.app, change);
      await tester.tap(createButton);
      await tester.pumpAndSettle();
      expect(harness.created, isEmpty);
      expect(createScreen, findsNothing);
      expect(
        location(harness.app),
        isNot(AppRoutes.groupDetailPath(newGroup.id)),
      );
      expect(tester.takeException(), isNull);
    });

    // A's create is in flight when the session changes, held at the
    // request and then at the group reload after it. It is released after
    // the form has closed, or before the next frame while the form is still
    // mounted. Either way A's new group is never opened in the next session.
    for (final reload in [false, true]) {
      for (final beforeFrame in [false, true]) {
        testWidgets('a Create group held at its '
            '${reload ? 'reload' : 'request'} across $name and released '
            '${beforeFrame ? 'before the next frame' : 'after the form '
                      'closes'} never opens the group', (tester) async {
          final harness = await openForm(tester);
          final hold = Completer<void>();
          if (reload) {
            harness.holdReload = hold;
          } else {
            harness.holdCreate = hold;
          }
          await tester.tap(createButton);
          await tester.pump();
          expect(harness.created, ['Flat:${testUser.id}']);
          await changeSession(tester, harness.app, change);
          if (beforeFrame) {
            hold.complete();
            await tester.idle();
          } else {
            await tester.pumpAndSettle();
            expect(createScreen, findsNothing);
            hold.complete();
          }
          await tester.pumpAndSettle();
          expect(harness.created, ['Flat:${testUser.id}']);
          expect(createScreen, findsNothing);
          expect(
            location(harness.app),
            isNot(AppRoutes.groupDetailPath(newGroup.id)),
          );
          expect(tester.takeException(), isNull);
        });
      }
    }
  }
}
