import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/expenses/presentation/expense_detail_screen.dart';
import 'package:oweloop/features/notifications/notifications.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const sameAccountReload = AuthSessionEvent(
  type: AuthSessionEventType.userUpdated,
  user: testUser,
);

/// Every account sees the same unread expense notification, so a stale tap
/// finds a matching item in the next session's reloaded list.
class RecordingNotifications implements NotificationsRepository {
  RecordingNotifications(this.log);

  final CallLog log;

  /// `filter:account` for each page load, with `older` for a further page.
  final loads = <String>[];

  /// Whether each page reports another one after it.
  bool hasMore = false;

  /// The next mark-read request waits for this completer.
  Completer<void>? holdMarkRead;

  @override
  Future<NotificationPage> load({
    DateTime? beforeAt,
    String? beforeKey,
    bool unreadOnly = false,
  }) async {
    final what = [
      if (beforeKey != null) 'older',
      unreadOnly ? 'unread' : 'all',
    ];
    loads.add('${what.join(' ')}:${log.account?.call()}');
    return NotificationPage(
      [
        AppNotification(
          key: 'expense_posted:e-1',
          groupId: testGroup.id,
          groupName: testGroup.name,
          kind: 'expense_posted',
          at: DateTime.utc(2026, 12, 1),
          isRead: false,
          expenseId: 'e-1',
        ),
      ],
      nextAt: hasMore ? DateTime.utc(2026, 12, 1) : null,
      nextKey: hasMore ? 'expense_posted:e-1' : null,
    );
  }

  @override
  Future<void> markRead(String key) async {
    log.record('read');
    final hold = holdMarkRead;
    holdMarkRead = null;
    await hold?.future;
  }
}

String location(SessionApp app) => app.container
    .read(appRouterProvider)
    .routerDelegate
    .currentConfiguration
    .uri
    .path;

final expenseDetail = find.byType(ExpenseDetailScreen, skipOffstage: false);

final markRead = find.widgetWithText(TextButton, 'Mark read');
final open = find.widgetWithText(TextButton, 'Open');

/// The controls that load notifications, with the load each one sends.
enum LoadControl {
  refresh('all'),
  unreadOnly('unread'),
  pullToRefresh('all'),
  loadOlder('older all');

  const LoadControl(this.sends);

  final String sends;

  /// Brings the control to the point where [fire] runs its handler. A pull is
  /// released here: its handler runs when the indicator's 150ms snap ends.
  Future<void> prepare(WidgetTester tester) async {
    if (this != pullToRefresh) return;
    await tester.drag(find.byType(ListView), const Offset(0, 300));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 140));
  }

  /// Runs the handler built before this call. The pull's runs at the start of
  /// the frame that ends the snap, before that frame rebuilds the page.
  Future<void> fire(WidgetTester tester) => switch (this) {
    refresh => tester.tap(find.byTooltip('Refresh notifications')),
    unreadOnly => tester.tap(find.byType(SwitchListTile)),
    pullToRefresh => tester.pump(const Duration(milliseconds: 20)),
    loadOlder => tester.tap(find.text('Load older activity')),
  };
}

Future<(SessionApp, RecordingNotifications)> openInbox(
  WidgetTester tester, {
  bool hasMore = false,
}) async {
  final app = SessionApp();
  final notifications = RecordingNotifications(app.log)..hasMore = hasMore;
  app.overrides.add(
    notificationsRepositoryProvider.overrideWithValue(notifications),
  );
  await app.start(tester);
  app.container.read(appRouterProvider).go(AppRoutes.notifications);
  await tester.pumpAndSettle();
  expect(markRead, findsOneWidget);
  return (app, notifications);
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

  testWidgets('Mark read in its own session marks the item read', (
    tester,
  ) async {
    final (app, _) = await openInbox(tester);
    await tester.tap(markRead);
    await tester.pumpAndSettle();
    expect(app.log.calls, ['read:${testUser.id}']);
    expect(find.text('Expense posted · Read'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Open in its own session opens the expense', (tester) async {
    await openInbox(tester);
    await tester.tap(open);
    await tester.pumpAndSettle();
    expect(expenseDetail, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final control in LoadControl.values) {
    testWidgets('${control.name} in its own session loads', (tester) async {
      final (_, notifications) = await openInbox(tester, hasMore: true);
      notifications.loads.clear();
      await control.prepare(tester);
      expect(notifications.loads, isEmpty);
      await control.fire(tester);
      expect(notifications.loads, ['${control.sends}:${testUser.id}']);
      await tester.pumpAndSettle();
      expect(notifications.loads, hasLength(1));
      expect(tester.takeException(), isNull);
    });
  }

  for (final change in [...SessionChange.values, null]) {
    final name = changeName(change);

    // The control was built for A and its handler runs after the change,
    // before the page is rebuilt. The next session's own reload is already
    // done, so any further load is the stale control's.
    for (final control in LoadControl.values) {
      testWidgets('a stale ${control.name} after $name loads nothing', (
        tester,
      ) async {
        final (app, notifications) = await openInbox(tester, hasMore: true);
        await control.prepare(tester);
        final now = await changeSession(tester, app, change);
        expect(app.account, now);
        notifications.loads.clear();
        await control.fire(tester);
        await tester.pumpAndSettle();
        expect(notifications.loads, isEmpty);
        expect(tester.takeException(), isNull);
        if (now != null) {
          expect(
            tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value,
            isFalse,
          );
          await control.prepare(tester);
          await control.fire(tester);
          await tester.pumpAndSettle();
          expect(notifications.loads, ['${control.sends}:$now']);
        }
      });
    }

    // The buttons were built for A and are tapped after the change, before
    // the next frame. The next session's reload has already finished, so
    // the item the tap names is in its list too.
    testWidgets('a Mark read tap before the next frame after $name sends '
        'nothing', (tester) async {
      final (app, _) = await openInbox(tester);
      final now = await changeSession(tester, app, change);
      expect(app.account, now);
      await tester.tap(markRead);
      await tester.pumpAndSettle();
      expect(app.log.calls, isEmpty);
      expect(tester.takeException(), isNull);
      if (now != null) {
        await tester.tap(markRead);
        await tester.pumpAndSettle();
        expect(app.log.calls, ['read:$now']);
      }
    });

    testWidgets('an Open tap before the next frame after $name opens '
        'nothing', (tester) async {
      final (app, _) = await openInbox(tester);
      final now = await changeSession(tester, app, change);
      await tester.tap(open);
      await tester.pumpAndSettle();
      expect(expenseDetail, findsNothing);
      expect(tester.takeException(), isNull);
      if (now != null) {
        expect(location(app), AppRoutes.notifications);
        await tester.tap(open);
        await tester.pumpAndSettle();
        expect(expenseDetail, findsOneWidget);
      }
    });

    // A's mark-read is in flight when the session changes. It must not
    // leave the next session's button busy or send anything further. After a
    // same-account replacement the completed read is that account's own, so
    // the item shows it.
    testWidgets('a Mark read held across $name leaves the next session '
        'usable', (tester) async {
      final (app, notifications) = await openInbox(tester);
      final hold = notifications.holdMarkRead = Completer<void>();
      await tester.tap(markRead);
      await tester.pump();
      final now = await changeSession(tester, app, change);
      await tester.pumpAndSettle();
      hold.complete();
      await tester.pumpAndSettle();
      expect(app.log.calls, ['read:${testUser.id}']);
      expect(tester.takeException(), isNull);
      if (change == null) {
        expect(find.text('Expense posted · Read'), findsOneWidget);
      } else if (now != null) {
        app.log.calls.clear();
        expect(markRead, findsOneWidget);
        await tester.tap(markRead);
        await tester.pumpAndSettle();
        expect(app.log.calls, ['read:$now']);
      }
    });
  }
}
