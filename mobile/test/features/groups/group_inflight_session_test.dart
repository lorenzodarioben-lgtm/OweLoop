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

/// A group action confirmed as A that is still in flight when the session
/// changes. [page] is the page's app bar title.
typedef Flight = ({
  String action,
  String path,
  String page,
  Finder opener,
  String confirm,
  GroupRole role,
  bool archived,
});

final flights = <Flight>[
  (
    action: 'archive',
    path: AppRoutes.groupSettingsPath(testGroup.id),
    page: 'Group settings',
    opener: find.widgetWithText(FilledButton, 'Archive group'),
    confirm: 'Archive group',
    role: GroupRole.owner,
    archived: false,
  ),
  (
    action: 'reopen',
    path: AppRoutes.groupSettingsPath(testGroup.id),
    page: 'Group settings',
    opener: find.widgetWithText(FilledButton, 'Reopen group'),
    confirm: 'Reopen group',
    role: GroupRole.owner,
    archived: true,
  ),
  (
    action: 'leave',
    path: AppRoutes.groupDetailPath(testGroup.id),
    page: 'Group details',
    opener: find.widgetWithText(TextButton, 'Leave group'),
    confirm: 'Leave group',
    role: GroupRole.admin,
    archived: false,
  ),
];

/// Where the change lands: while the group reloads inside the action, or
/// while the group list refreshes after it.
enum Stage { groupReload, listRefresh }

void main() {
  for (final flight in flights) {
    for (final stage in Stage.values) {
      // Leave clears the group without reloading it.
      if (flight.action == 'leave' && stage == Stage.groupReload) continue;
      for (final change in SessionChange.values) {
        testWidgets('${flight.action} in flight during ${stage.name} neither '
            'refreshes nor navigates after ${change.name}', (tester) async {
          final app = SessionApp();
          final group = AppGroup(
            id: testGroup.id,
            name: testGroup.name,
            currencyCode: testGroup.currencyCode,
            currentUserRole: flight.role,
            archivedAt: flight.archived ? DateTime.utc(2026, 8) : null,
          );
          app.groups.groupsById[testGroup.id] = group;
          await app.start(tester);
          app.container.read(appRouterProvider).go(flight.path);
          await tester.pumpAndSettle();
          await tester.scrollUntilVisible(
            flight.opener,
            200,
            scrollable: find.byType(Scrollable).first,
          );
          await tester.pumpAndSettle();
          await tester.tap(flight.opener);
          await tester.pumpAndSettle();
          final hold = Completer<void>();
          if (stage == Stage.groupReload) {
            app.groups.holdGroupLoad = hold;
          } else {
            app.groups.holdGroupsLoad = hold;
          }
          // No frame runs from the confirm until A's work ends, so the page
          // A confirmed on is still mounted and only the session checks
          // decide what A's late completion may do.
          await tester.tap(dialogButton(flight.confirm));
          await tester.idle();
          expect(app.log.calls, ['${flight.action}:${testUser.id}']);
          // A left; the later session is still a member and sees the group.
          app.groups.groupsById[testGroup.id] = group;
          final now = await app.session.change(tester, change, frame: false);
          final loads = app.groups.loadGroupsCalls;
          hold.complete();
          await tester.idle();
          await tester.pumpAndSettle();
          expect(app.account, now);
          expect(
            app.groups.loadGroupsCalls,
            loads + (stage == Stage.listRefresh ? 1 : 0),
            reason: 'refreshed the group list in the later session',
          );
          expect(tester.takeException(), isNull);
          if (now == null) {
            expect(find.text('Sign in'), findsWidgets);
          } else {
            expect(
              find.widgetWithText(AppBar, flight.page),
              findsOneWidget,
              reason: 'navigated in the later session',
            );
          }
        });
      }
    }

    // Control: in A's own session the action refreshes the list, and archive
    // and leave go home.
    testWidgets('${flight.action} in its own session completes', (
      tester,
    ) async {
      final app = SessionApp();
      app.groups.groupsById[testGroup.id] = AppGroup(
        id: testGroup.id,
        name: testGroup.name,
        currencyCode: testGroup.currencyCode,
        currentUserRole: flight.role,
        archivedAt: flight.archived ? DateTime.utc(2026, 8) : null,
      );
      await app.start(tester);
      app.container.read(appRouterProvider).go(flight.path);
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        flight.opener,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(flight.opener);
      await tester.pumpAndSettle();
      final loads = app.groups.loadGroupsCalls;
      await tester.tap(dialogButton(flight.confirm));
      await tester.pumpAndSettle();
      expect(app.log.calls, ['${flight.action}:${testUser.id}']);
      expect(app.groups.loadGroupsCalls, loads + 1);
      expect(
        find.widgetWithText(AppBar, flight.page),
        flight.action == 'reopen' ? findsOneWidget : findsNothing,
      );
    });
  }
}
