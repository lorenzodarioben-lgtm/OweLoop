import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/domain/expense_models.dart';
import 'package:oweloop/features/expenses/presentation/add_expense_screen.dart';
import 'package:oweloop/features/expenses/presentation/expense_detail_screen.dart';
import 'package:oweloop/features/expenses/state/expenses_providers.dart';

import '../../fakes/add_expense_form_fakes.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/expenses_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// The two account changes after which A's work must not act: a plain
/// switch, and a switch back to A, which an account-id compare cannot see.
const changes = [SessionChange.switchAccount, SessionChange.switchAndReturn];

/// A route argument chosen by A on an opener page: how A reaches the page,
/// its button, the values A's form would show, and the title of the page
/// beneath the form once it closes.
class Opener {
  const Opener(this.name, this.reach, this.button, this.values, this.beneath);

  final String name;
  final Future<SessionApp> Function(WidgetTester tester) reach;
  final Finder button;
  final List<String> values;
  final String beneath;
}

/// Starts the app as A on the group screen behind [tooltip].
Future<SessionApp> Function(WidgetTester) groupScreen(String tooltip) =>
    (tester) async {
      final app = SessionApp();
      await app.start(tester);
      await app.openGroupScreen(tester, tooltip);
      return app;
    };

/// A copy of [testExpense] no earlier test can have bound to a session.
ExpenseRecord freshExpense() => ExpenseRecord(
  id: testExpense.id,
  groupId: testExpense.groupId,
  description: testExpense.description,
  total: testExpense.total,
  occurredAt: testExpense.occurredAt,
  status: testExpense.status,
  payers: testExpense.payers,
  splits: testExpense.splits,
);

/// Starts the app as A on the details of a posted expense, with Void and
/// duplicate scrolled into view.
Future<SessionApp> expenseDetail(WidgetTester tester) async {
  final app = SessionApp();
  final expense = freshExpense();
  app.expenses
    ..expenses = [expense]
    ..expensesById[expense.id] = expense;
  await app.start(tester);
  await tester.tap(find.text('Weekend trip'));
  await tester.pumpAndSettle();
  for (final target in [find.text('Dinner'), duplicateButton]) {
    await tester.scrollUntilVisible(
      target,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    if (target != duplicateButton) await tester.tap(target);
    await tester.pumpAndSettle();
  }
  return app;
}

final duplicateButton = find.text('Void and duplicate');

final openers = [
  Opener(
    'Expense templates',
    groupScreen('Expense templates'),
    find.text('Review / use'),
    const ['Monthly rent', '25.00'],
    'Expense templates',
  ),
  Opener(
    'Recurring drafts',
    groupScreen('Recurring drafts'),
    find.widgetWithText(TextButton, 'Review expense'),
    const ['Reviewed rent', '10.00', 'Oct 24'],
    'Recurring drafts',
  ),
  Opener('Void and duplicate', expenseDetail, duplicateButton, const [
    'Dinner',
    '10.00',
  ], 'Group details'),
];

/// Pumps the frames that build a pending Add expense, first offstage then
/// on stage, failing if any shows one of [values], a field, Post or the
/// draft menu. Returns whether the form was built at all.
Future<bool> expectNoFormFrames(
  WidgetTester tester,
  List<String> values,
) async {
  var built = false;
  for (var frame = 0; frame < 20; frame++) {
    await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
    built |= find
        .byType(AddExpenseScreen, skipOffstage: false)
        .evaluate()
        .isNotEmpty;
    final strings = formStrings(tester);
    for (final value in values) {
      expect(strings, isNot(anyElement(contains(value))));
    }
    expect(find.byType(TextFormField, skipOffstage: false), findsNothing);
    expect(
      find.widgetWithText(FilledButton, 'Post expense', skipOffstage: false),
      findsNothing,
    );
    expect(draftMenu, findsNothing);
  }
  return built;
}

/// Expense details whose load waits for the test to release each request.
class GatedExpenses extends FakeExpensesRepository {
  final loads = <Completer<ExpenseRecord?>>[];

  @override
  Future<ExpenseRecord?> loadAccessibleExpense(String expenseId) =>
      (loads..add(Completer<ExpenseRecord?>())).last.future;
}

class GatedApp extends SessionApp {
  final _gated = GatedExpenses();

  @override
  GatedExpenses get expenses => _gated;
}

/// Renames A to the same display name (the account screen's
/// completeProfile path), then runs microtasks without a frame. The auth
/// controller publishes a new state twice for the same session, as the real
/// SDK allows. (A failed sign-out was the trigger here until the fake learned
/// that gotrue removes the session before a sign-out can fail.) Fails unless
/// the controller notified at least twice and kept A's session object.
Future<void> notifyKeepingSession(WidgetTester tester, SessionApp app) async {
  final auth = app.container.read(authenticationControllerProvider);
  final session = auth.authenticatedSession;
  var notified = 0;
  void count() => notified++;
  auth.addListener(count);
  app.session.profiles.completeHandler = () async => AppProfile(
    id: testUser.id,
    displayName: 'Taylor',
    onboardingCompletedAt: DateTime.utc(2026, 7, 28),
  );
  await auth.completeProfile(displayName: 'Taylor');
  await tester.idle();
  auth.removeListener(count);
  expect(notified, greaterThanOrEqualTo(2));
  expect(auth.isCurrentSession(session), isTrue);
  expect(app.account, testUser.id);
}

Future<void> tapDraftItem(WidgetTester tester, String item) async {
  await tester.tap(draftMenu);
  await tester.pumpAndSettle();
  await tester.tap(find.text(item));
  await tester.idle();
}

void main() {
  for (final opener in openers) {
    // Control: with no change the push opens A's form prefilled, so the
    // empty frames asserted below are not a broken harness.
    testWidgets('${opener.name} opens A form when no session changes', (
      tester,
    ) async {
      await opener.reach(tester);
      await tester.tap(opener.button);
      await tester.pumpAndSettle();
      expect(find.byType(AddExpenseScreen), findsOneWidget);
      final strings = formStrings(tester);
      for (final value in opener.values) {
        expect(strings, anyElement(contains(value)));
      }
      expect(draftMenu, findsOneWidget);
    });

    // Control: a same-session notification in the same pending-push window
    // notifies the auth controller but keeps A's session, so it must not
    // count as a session change.
    testWidgets('${opener.name} push pending across a same-session '
        'notification opens A form', (tester) async {
      final app = await opener.reach(tester);
      await tester.tap(opener.button);
      await notifyKeepingSession(tester, app);
      expect(find.byType(AddExpenseScreen), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(AddExpenseScreen), findsOneWidget);
      final strings = formStrings(tester);
      for (final value in opener.values) {
        expect(strings, anyElement(contains(value)));
      }
      expect(draftMenu, findsOneWidget);
    });

    // The opener's tap is checked against its session, then GoRouter builds
    // the pushed page on a later frame. The change lands in that window, so
    // the form's first build already runs under the new session.
    for (final change in changes) {
      testWidgets('${opener.name} push pending across ${change.name} '
          'shows none of A values', (tester) async {
        final app = await opener.reach(tester);
        final drafts = Map.of(app.drafts.records);
        await tester.tap(opener.button);
        final now = await app.session.change(tester, change, frame: false);
        expect(app.account, now);
        expect(find.byType(AddExpenseScreen), findsNothing);
        final built = await expectNoFormFrames(tester, opener.values);
        expect(built, isTrue, reason: 'the pending push was never built');
        await tester.pumpAndSettle();
        expect(find.byType(AddExpenseScreen), findsNothing);
        expect(find.widgetWithText(AppBar, opener.beneath), findsOneWidget);
        expect(app.expenseCalls, isEmpty);
        expect(app.drafts.records, drafts);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // A's detail load is in flight across the change. Its late response must
  // not render A's record, so Void and duplicate is never bound to it. The
  // run with no change is the control: the same release shows the button.
  for (final change in [null, ...changes]) {
    testWidgets('a detail load released after ${change?.name ?? 'no change'} '
        '${change == null ? 'shows' : 'never shows'} Void and duplicate', (
      tester,
    ) async {
      final app = GatedApp();
      final expense = freshExpense();
      app.expenses.expenses = [expense];
      await app.start(tester);
      await tester.tap(find.text('Weekend trip'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Dinner'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Dinner'));
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseDetailScreen), findsOneWidget);
      expect(app.expenses.loads, hasLength(1));
      if (change != null) {
        expect(await app.session.change(tester, change), app.account);
      }
      // Only A's response is released; the new session's reload stays
      // pending, so nothing later can overwrite what A's response rendered.
      app.expenses.loads.first.complete(expense);
      final shown = change == null ? findsOneWidget : findsNothing;
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
      }
      expect(find.text('Void and duplicate', skipOffstage: false), shown);
      expect(
        find.descendant(
          of: find.byType(ExpenseDetailScreen, skipOffstage: false),
          matching: find.text('Dinner', skipOffstage: false),
          skipOffstage: false,
        ),
        shown,
      );
      // Each sign-in reloads; those reloads are still pending here.
      expect(app.expenses.loads.length > 1, change != null);
      for (final later in app.expenses.loads.skip(1)) {
        later.complete(null);
      }
      await tester.pumpAndSettle();
      expect(find.text('Void and duplicate', skipOffstage: false), shown);
      expect(tester.takeException(), isNull);
    });
  }

  // The expense details still on screen after a change, before the next
  // frame, hold A's record; a tap there must not open a form at all. For
  // signOut the router redirect and the tap check each block the push on
  // their own; for the two account switches only the tap check does.
  for (final change in SessionChange.values) {
    testWidgets('a stale Void and duplicate tap after ${change.name} opens '
        'nothing', (tester) async {
      final app = await expenseDetail(tester);
      final now = await app.session.change(tester, change, frame: false);
      expect(app.account, now);
      expect(duplicateButton, findsOneWidget);
      await tester.tap(duplicateButton);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
        expect(
          find.byType(AddExpenseScreen, skipOffstage: false),
          findsNothing,
        );
      }
      await tester.pumpAndSettle();
      expect(find.byType(AddExpenseScreen, skipOffstage: false), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  // An expense record pushed without being bound to a session is refused,
  // so an opener that forgets to bind fails closed rather than filling.
  testWidgets('a form pushed with an unbound record closes without its '
      'values', (tester) async {
    final app = SessionApp();
    await app.start(tester);
    await tester.tap(find.text('Weekend trip'));
    await tester.pumpAndSettle();
    final drafts = Map.of(app.drafts.records);
    GoRouter.of(
      tester.element(find.widgetWithText(AppBar, 'Group details')),
    ).go(AppRoutes.newExpensePath(testGroup.id), extra: freshExpense());
    final built = await expectNoFormFrames(tester, const ['Dinner', '10.00']);
    expect(built, isTrue, reason: 'the unbound push was never built');
    await tester.pumpAndSettle();
    expect(find.byType(AddExpenseScreen), findsNothing);
    expect(find.widgetWithText(AppBar, 'Group details'), findsOneWidget);
    expect(app.drafts.records, drafts);
    expect(tester.takeException(), isNull);
  });

  // Post's create returned for A and the session ends before the form
  // resumes. Auth events reach the controller asynchronously, so the
  // controller's synchronous sign-out is what lands the change in this
  // window; the creation controller has already accepted the result.
  testWidgets('Post whose create returns as the session ends neither '
      'refreshes nor navigates', (tester) async {
    final refreshes = Refreshes();
    final app = await openBlankForm(tester, refreshes);
    final creation = app.container.read(expenseCreationControllerProvider);
    var ended = false;
    creation.addListener(() {
      if (ended || creation.state.isSubmitting) return;
      ended = true;
      app.container.read(authenticationControllerProvider).accountDeleted();
    });
    await tester.ensureVisible(postButton);
    await tester.tap(postButton);
    await tester.idle();
    expect(ended, isTrue);
    expect(app.expenseCalls, ['$unsentDescription:${testUser.id}']);
    expect(refreshes.count, 0);
    await tester.pumpAndSettle();
    expect(find.byType(ExpenseDetailScreen), findsNothing);
    expect(find.byType(AddExpenseScreen), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final change in changes) {
    // The refresh after a successful create is in flight across the change;
    // completing it must not navigate the new session to A's expense.
    testWidgets('a post-create refresh in flight across ${change.name} '
        'does not navigate', (tester) async {
      final refreshes = Refreshes()..gate = Completer<void>();
      final app = await openBlankForm(tester, refreshes);
      await tester.ensureVisible(postButton);
      await tester.tap(postButton);
      await tester.idle();
      expect(app.expenseCalls, ['$unsentDescription:${testUser.id}']);
      expect(refreshes.count, 1);
      await app.session.change(tester, change, frame: false);
      refreshes.gate!.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseDetailScreen), findsNothing);
      expect(find.byType(AddExpenseScreen), findsNothing);
      expect(find.widgetWithText(AppBar, 'Group details'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // A save or discard A chose is writing when the session changes; its
    // completion, success or failure, must say nothing to the new session.
    for (final item in ['Save unsent draft', 'Discard saved draft']) {
      for (final fails in [false, true]) {
        testWidgets('$item ${fails ? 'failing' : 'completing'} after '
            '${change.name} shows no message', (tester) async {
          final app = await openBlankForm(tester);
          final write = app.drafts.delayedWrite = Completer<void>();
          await tapDraftItem(tester, item);
          await app.session.change(tester, change, frame: false);
          fails ? write.completeError(StateError('disk')) : write.complete();
          await tester.idle();
          await tester.pumpAndSettle();
          expect(find.byType(SnackBar), findsNothing);
          expect(find.byType(AddExpenseScreen), findsNothing);
          expect(tester.takeException(), isNull);
        });
      }
    }
  }

  // Control for the message cases: in A's own session each completion is
  // reported, so an absent message above is not a broken harness.
  for (final fails in [false, true]) {
    testWidgets('a draft save ${fails ? 'failing' : 'completing'} in its own '
        'session is reported', (tester) async {
      final app = await openBlankForm(tester);
      final write = app.drafts.delayedWrite = Completer<void>();
      await tapDraftItem(tester, 'Save unsent draft');
      fails ? write.completeError(StateError('disk')) : write.complete();
      await tester.pumpAndSettle();
      expect(
        find.text(
          fails
              ? 'The draft could not be saved or restored. No financial '
                    'request was sent.'
              : 'Unsent draft saved on this device.',
        ),
        findsOneWidget,
      );
    });
  }

  // Control for the session-change cases on an open form: a same-session
  // notification keeps A's session, so the form stays with A's typed text.
  testWidgets('an open form keeps its text across a same-session '
      'notification', (tester) async {
    final app = await openBlankForm(tester);
    await notifyKeepingSession(tester, app);
    await tester.pumpAndSettle();
    expect(find.byType(AddExpenseScreen), findsOneWidget);
    expect(formStrings(tester), contains(unsentDescription));
    expect(draftMenu, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Control for the Post cases: in its own session Post refreshes the group
  // and opens the created expense.
  testWidgets('Post in its own session refreshes and navigates', (
    tester,
  ) async {
    final refreshes = Refreshes();
    await openBlankForm(tester, refreshes);
    await tester.ensureVisible(postButton);
    await tester.tap(postButton);
    await tester.pumpAndSettle();
    expect(refreshes.count, 1);
    expect(find.byType(ExpenseDetailScreen), findsOneWidget);
  });
}
