import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/guest_claims_fakes.dart';
import '../../fakes/invitations_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const riley = GroupMember(
  id: 'riley-member',
  displayName: 'Riley',
  role: GroupRole.member,
  userId: '33333333-3333-3333-3333-333333333333',
);

/// The member menu on [name]'s row.
Finder memberMenu(String name) => find
    .descendant(
      of: find.widgetWithText(ListTile, name),
      matching: find.byWidgetPredicate((widget) => widget is PopupMenuButton),
    )
    .first;

void withRiley(SessionApp app) => app.groups.membersByGroupId[testGroup.id] = [
  testOwnerMember,
  testGuestMember,
  riley,
];

void asRole(SessionApp app, GroupRole role, {DateTime? archivedAt}) =>
    app.groups.groupsById[testGroup.id] = AppGroup(
      id: testGroup.id,
      name: testGroup.name,
      currencyCode: testGroup.currencyCode,
      currentUserRole: role,
      archivedAt: archivedAt,
    );

final settings = AppRoutes.groupSettingsPath(testGroup.id);
final detail = AppRoutes.groupDetailPath(testGroup.id);

void main() {
  dialogSessionTests([
    DialogCase(
      name: 'Archive group',
      action: 'archive',
      path: settings,
      opener: find.widgetWithText(FilledButton, 'Archive group'),
      title: 'Archive group?',
      confirm: 'Archive group',
      scroll: true,
    ),
    DialogCase(
      name: 'Reopen group',
      action: 'reopen',
      path: settings,
      opener: find.widgetWithText(FilledButton, 'Reopen group'),
      title: 'Reopen group?',
      confirm: 'Reopen group',
      scroll: true,
      arrange: (app) =>
          asRole(app, GroupRole.owner, archivedAt: DateTime.utc(2026, 8)),
    ),
    DialogCase(
      name: 'Remove member',
      action: 'remove',
      path: settings,
      menu: memberMenu('Morgan'),
      opener: find.text('Remove member'),
      title: 'Remove Morgan?',
      confirm: 'Remove member',
    ),
    DialogCase(
      name: 'Transfer ownership',
      action: 'transfer',
      path: settings,
      menu: memberMenu('Riley'),
      opener: find.text('Transfer ownership'),
      title: 'Transfer ownership to Riley?',
      confirm: 'Transfer ownership',
      arrange: withRiley,
    ),
    DialogCase(
      name: 'Request account claim',
      action: 'claim',
      path: settings,
      menu: memberMenu('Morgan'),
      opener: find.text('Request account claim'),
      title: 'Claim Morgan?',
      confirm: 'Send claim request',
      field: 'Registered email',
      input: 'morgan@example.test',
    ),
    DialogCase(
      name: 'Add guest',
      action: 'guest',
      path: detail,
      opener: find.widgetWithText(OutlinedButton, 'Add guest').first,
      title: 'Add a guest',
      confirm: 'Add guest',
      field: 'Guest display name',
      input: 'Sam',
      arrange: (app) => app.groups.addedGuest = const GroupMember(
        id: 'sam-member',
        displayName: 'Sam',
        role: GroupRole.member,
        userId: null,
      ),
    ),
    DialogCase(
      name: 'Leave group',
      action: 'leave',
      path: detail,
      opener: find.widgetWithText(TextButton, 'Leave group'),
      title: 'Leave group?',
      confirm: 'Leave group',
      arrange: (app) => asRole(app, GroupRole.admin),
    ),
    DialogCase(
      name: 'Revoke claim request',
      action: 'revoke-claim',
      path: settings,
      opener: find.descendant(
        of: find.widgetWithText(ListTile, 'Morgan'),
        matching: find.widgetWithText(TextButton, 'Revoke'),
      ),
      title: 'Revoke claim request?',
      confirm: 'Revoke request',
      scroll: true,
      arrange: (app) =>
          app.guestClaims.groupClaimRequests = [testSentGuestClaimRequest],
    ),
    DialogCase(
      name: 'Revoke invitation',
      action: 'revoke-invitation',
      path: settings,
      opener: find.descendant(
        of: find.widgetWithText(ListTile, 'morgan@example.test'),
        matching: find.byType(TextButton),
      ),
      title: 'Revoke invitation?',
      confirm: 'Revoke invitation',
      scroll: true,
      arrange: (app) =>
          app.invitations.groupInvitations = [testSentGroupInvitation],
    ),
  ]);

  // The Send invitation button built for A, tapped after the change and
  // before the next frame, sends nothing; in A's own session it sends as A.
  for (final change in [null, ...SessionChange.values]) {
    final when = change == null ? 'in its own session' : 'after ${change.name}';
    testWidgets('a Send invitation tap $when', (tester) async {
      final app = SessionApp();
      await app.start(tester);
      app.container.read(appRouterProvider).go(settings);
      await tester.pumpAndSettle();
      final send = find.widgetWithText(FilledButton, 'Send invitation');
      await tester.scrollUntilVisible(
        send,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Registered email'),
        'riley@example.test',
      );
      if (change != null) {
        await app.session.change(tester, change, frame: false);
      }
      await tester.tap(send, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(
        app.log.calls,
        change == null ? ['invite:${testUser.id}'] : isEmpty,
      );
      expect(tester.takeException(), isNull);
    });
  }

  // A menu item that mutates without a dialog: a menu opened by A and
  // selected after the change, before the next frame, changes nothing.
  for (final change in SessionChange.values) {
    testWidgets('a stale Make admin selection after ${change.name} sends '
        'nothing', (tester) async {
      final app = SessionApp();
      withRiley(app);
      await app.start(tester);
      app.container.read(appRouterProvider).go(settings);
      await tester.pumpAndSettle();
      await tester.tap(memberMenu('Riley'));
      await tester.pumpAndSettle();
      final now = await app.session.change(tester, change, frame: false);
      expect(app.account, now);
      await tester.tap(find.text('Make admin'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(app.log.calls, isEmpty, reason: 'sent as $now');
      expect(tester.takeException(), isNull);
    });
  }

  // Control for the stale selection above.
  testWidgets('Make admin in its own session sends as A', (tester) async {
    final app = SessionApp();
    withRiley(app);
    await app.start(tester);
    app.container.read(appRouterProvider).go(settings);
    await tester.pumpAndSettle();
    await tester.tap(memberMenu('Riley'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make admin'));
    await tester.pumpAndSettle();
    expect(app.log.calls, ['role:${testUser.id}']);
  });

  // The rename Save button built for A, tapped after the change and before
  // the next frame, sends nothing; in A's own session it renames as A.
  for (final change in [null, ...SessionChange.values]) {
    final when = change == null ? 'in its own session' : 'after ${change.name}';
    testWidgets('a Save group name tap $when', (tester) async {
      final app = SessionApp();
      await app.start(tester);
      app.container.read(appRouterProvider).go(settings);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Group name'),
        'Renamed',
      );
      if (change != null) {
        await app.session.change(tester, change, frame: false);
      }
      await tester.tap(
        find.widgetWithText(FilledButton, 'Save'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(
        app.log.calls,
        change == null ? ['rename:${testUser.id}'] : isEmpty,
      );
      expect(tester.takeException(), isNull);
    });
  }
}
