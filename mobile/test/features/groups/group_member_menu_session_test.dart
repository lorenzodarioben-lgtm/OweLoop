import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/groups/state/groups_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';
import 'group_dialog_session_test.dart' show memberMenu, riley, settings;

const avery = GroupMember(
  id: 'avery-member',
  displayName: 'Avery',
  role: GroupRole.admin,
  userId: '44444444-4444-4444-4444-444444444444',
);

/// One member-menu choice: the row it is on, the item text, the dialog it
/// opens (null when it mutates straight away), and how to finish it.
class MenuCase {
  const MenuCase({
    required this.action,
    required this.row,
    required this.item,
    this.title,
    this.confirm,
    this.field,
    this.input,
  });

  /// The recording fake's action name.
  final String action;
  final String row;
  final String item;
  final String? title;
  final String? confirm;
  final String? field;
  final String? input;
}

const cases = [
  MenuCase(action: 'role', row: 'Riley', item: 'Make admin'),
  MenuCase(action: 'role', row: 'Avery', item: 'Remove admin role'),
  MenuCase(
    action: 'remove',
    row: 'Riley',
    item: 'Remove member',
    title: 'Remove Riley?',
    confirm: 'Remove member',
  ),
  MenuCase(
    action: 'transfer',
    row: 'Riley',
    item: 'Transfer ownership',
    title: 'Transfer ownership to Riley?',
    confirm: 'Transfer ownership',
  ),
  MenuCase(
    action: 'claim',
    row: 'Morgan',
    item: 'Request account claim',
    title: 'Claim Morgan?',
    confirm: 'Send claim request',
    field: 'Registered email',
    input: 'morgan@example.test',
  ),
];

/// A choice from [menuCase]'s menu after Morgan, a row above it, leaves the
/// list, so [movedIn] is rebuilt in the row the menu was opened on.
class ShiftCase {
  const ShiftCase({
    required this.rows,
    required this.menuCase,
    required this.opened,
    required this.movedIn,
    required this.target,
  });

  final List<GroupMember> rows;
  final MenuCase menuCase;
  final GroupMember opened;
  final String movedIn;

  /// The member id the repository last received for this action.
  final String? Function(FakeGroupsRepository) target;
}

final shiftCases = [
  ShiftCase(
    rows: const [testOwnerMember, testGuestMember, riley, avery],
    menuCase: cases[0],
    opened: riley,
    movedIn: 'Avery',
    target: (groups) => groups.lastRoleChange?.memberId,
  ),
  ShiftCase(
    rows: const [testOwnerMember, testGuestMember, avery, riley],
    menuCase: cases[1],
    opened: avery,
    movedIn: 'Riley',
    target: (groups) => groups.lastRoleChange?.memberId,
  ),
  ShiftCase(
    rows: const [testOwnerMember, testGuestMember, riley, avery],
    menuCase: cases[2],
    opened: riley,
    movedIn: 'Avery',
    target: (groups) => groups.lastRemovedMemberId,
  ),
  ShiftCase(
    rows: const [testOwnerMember, testGuestMember, riley, avery],
    menuCase: cases[3],
    opened: riley,
    movedIn: 'Avery',
    target: (groups) => groups.lastOwnershipTransferMemberId,
  ),
];

final popupItems = find.byWidgetPredicate((widget) => widget is PopupMenuItem);

Future<SessionApp> startOnSettings(
  WidgetTester tester, {
  List<GroupMember> rows = const [
    testOwnerMember,
    testGuestMember,
    riley,
    avery,
  ],
}) async {
  final app = SessionApp();
  app.groups.membersByGroupId[testGroup.id] = rows;
  await app.start(tester);
  app.container.read(appRouterProvider).go(settings);
  await tester.pumpAndSettle();
  return app;
}

/// Opens [menuCase]'s row menu and returns its item.
Future<Finder> openMenu(WidgetTester tester, MenuCase menuCase) async {
  await tester.tap(memberMenu(menuCase.row));
  await tester.pumpAndSettle();
  final item = find.text(menuCase.item).last;
  expect(item, findsOneWidget);
  return item;
}

/// The onSelected callback of the menu button on [row]. The menu's value
/// type is private to the screen, so the field is read dynamically.
Object? onSelectedOf(WidgetTester tester, String row) =>
    (tester.widget(memberMenu(row)) as dynamic).onSelected;

/// Chooses [menuCase] from a fresh menu and finishes any dialog it opens.
Future<void> chooseFresh(WidgetTester tester, MenuCase menuCase) async {
  await tester.tap(await openMenu(tester, menuCase));
  await tester.pumpAndSettle();
  if (menuCase.title case final title?) {
    expect(find.text(title), findsOneWidget);
    if (menuCase.field case final field?) {
      await tester.enterText(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.widgetWithText(TextFormField, field),
        ),
        menuCase.input!,
      );
    }
    await tester.tap(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.widgetWithText(FilledButton, menuCase.confirm!),
      ),
    );
    await tester.pumpAndSettle();
  }
}

void main() {
  // Controls: in A's own session each choice reaches the repository as A.
  for (final menuCase in cases) {
    testWidgets('${menuCase.item} on ${menuCase.row} in its own session '
        'sends as A', (tester) async {
      final app = await startOnSettings(tester);
      await chooseFresh(tester, menuCase);
      expect(app.log.calls, ['${menuCase.action}:${testUser.id}']);
      expect(tester.takeException(), isNull);
    });
  }

  // Each change ends as A with the same group and members, so only the
  // session token tells the old menu from the new one.
  final keyKeepingChanges = <String, void Function(SessionApp)>{
    'A to B to A': (app) => app.session.emitNow(SessionChange.switchAndReturn),
    'sign-out and sign-in again as A': (app) => app.session.auth
      ..emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut))
      ..emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: testUser,
        ),
      ),
  };
  for (final MapEntry(key: name, value: emit) in keyKeepingChanges.entries) {
    for (final menuCase in cases) {
      // The menu was opened as A; after the change the page rebuilds with a
      // new onSelected before the old menu's item is tapped.
      testWidgets('${menuCase.item} on ${menuCase.row} picked from A\'s menu '
          'after $name and a rebuild does nothing', (tester) async {
        final app = await startOnSettings(tester);
        final auth = app.container.read(authenticationControllerProvider);
        final opened = auth.authenticatedSession;
        final item = await openMenu(tester, menuCase);
        final openedOnSelected = onSelectedOf(tester, menuCase.row);
        emit(app);
        await tester.idle();
        await tester.pump();
        // The page was rebuilt: each build makes a new onSelected closure.
        expect(
          identical(onSelectedOf(tester, menuCase.row), openedOnSelected),
          isFalse,
        );
        // The settings page is still the one on screen, and the old menu
        // still takes the tap below rather than missing.
        expect(find.text('Group settings'), findsOneWidget);
        expect(item.hitTestable(), findsOneWidget);
        expect(app.account, testUser.id);
        expect(auth.authenticatedSession, isNotNull);
        expect(identical(auth.authenticatedSession, opened), isFalse);
        await tester.tap(item, warnIfMissed: false);
        await tester.pumpAndSettle();
        expect(app.log.calls, isEmpty, reason: 'sent from the old menu');
        if (menuCase.title case final title?) {
          expect(find.text(title), findsNothing, reason: 'opened from it');
        }
        expect(popupItems, findsNothing, reason: 'the old menu stayed open');
        expect(find.text('Group settings'), findsOneWidget);
        expect(tester.takeException(), isNull);
        // The new session's own choice is sent, so an empty record above is
        // not a disabled control.
        await chooseFresh(tester, menuCase);
        expect(app.log.calls, ['${menuCase.action}:${testUser.id}']);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Same session throughout: only the member list changes under the menu.
  for (final shift in shiftCases) {
    final menuCase = shift.menuCase;
    testWidgets('${menuCase.item} picked from ${menuCase.row}\'s menu after '
        'a row above leaves and ${shift.movedIn} takes its place does '
        'nothing', (tester) async {
      final app = await startOnSettings(tester, rows: shift.rows);
      final slot = tester.getTopLeft(
        find.widgetWithText(ListTile, menuCase.row),
      );
      final item = await openMenu(tester, menuCase);
      app.groups.membersByGroupId[testGroup.id] = [
        for (final member in shift.rows)
          if (member.id != testGuestMember.id) member,
      ];
      await app.container
          .read(groupDetailControllerProvider(testGroup.id))
          .load();
      await tester.pump();
      // The rows shifted under the open menu, which still takes the tap.
      expect(find.widgetWithText(ListTile, 'Morgan'), findsNothing);
      expect(
        tester.getTopLeft(find.widgetWithText(ListTile, shift.movedIn)),
        slot,
      );
      expect(item.hitTestable(), findsOneWidget);
      await tester.tap(item, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(app.log.calls, isEmpty, reason: 'sent from the old menu');
      expect(find.byType(AlertDialog), findsNothing, reason: 'opened from it');
      expect(popupItems, findsNothing, reason: 'the old menu stayed open');
      expect(find.text('Group settings'), findsOneWidget);
      expect(tester.takeException(), isNull);
      // A fresh menu on the member who moved still acts on that member.
      await chooseFresh(tester, menuCase);
      expect(app.log.calls, ['${menuCase.action}:${testUser.id}']);
      expect(shift.target(app.groups), shift.opened.id);
      expect(tester.takeException(), isNull);
    });
  }
}
