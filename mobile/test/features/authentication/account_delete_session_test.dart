import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';

import '../../fakes/account_delete_fakes.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const deleteFailure =
    'Deletion is not confirmed. Check ownership, balances, your current password, and the deployed delete-account function before retrying.';

final deleteButton = find.widgetWithText(OutlinedButton, 'Delete account');

/// Starts as A with a saved draft and a device preference for A, on Account.
Future<(SessionApp, AccountDeleteFakes)> openAccount(
  WidgetTester tester,
) async {
  final app = SessionApp();
  final fakes = AccountDeleteFakes(app);
  app.drafts.records[(testUser.id, testGroup.id)] = '{}';
  fakes.preferences.values[testUser.id] = 'AUD';
  await app.start(tester);
  app.container.read(appRouterProvider).go(AppRoutes.account);
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    deleteButton,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  return (app, fakes);
}

/// Opens the password dialog, enters a password and confirms it.
Future<void> confirmDeletion(WidgetTester tester) async {
  await tester.tap(deleteButton);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.enterText(dialogField('Current password'), 'secret');
  await tester.tap(dialogButton('Delete account'));
  await tester.pump();
}

/// A's deletion was sent and failed: A's local data is untouched.
void expectAKept(SessionApp app, AccountDeleteFakes fakes) {
  expect(app.log.calls, ['delete-account:${testUser.id}']);
  expect(app.drafts.records.keys, contains((testUser.id, testGroup.id)));
  expect(fakes.preferences.values[testUser.id], 'AUD');
}

/// A's deletion was sent as A, then all four of A's stores were cleared.
void expectACleared(SessionApp app, AccountDeleteFakes fakes) {
  final a = testUser.id;
  expect(app.log.calls, [
    'delete-account:$a',
    'ops-clear:$a',
    'exports-clear:$a',
    'prefs-clear:$a',
  ]);
  expect(app.drafts.records, isEmpty);
  expect(fakes.preferences.values, isEmpty);
}

void main() {
  dialogSessionTests([
    DialogCase(
      name: 'Delete account',
      action: 'delete-account',
      path: AppRoutes.account,
      opener: deleteButton,
      title: 'Delete account permanently?',
      confirm: 'Delete account',
      field: 'Current password',
      input: 'secret',
      scroll: true,
      spinsWhileOpen: true,
      followedBy: (account) => [
        'ops-clear:$account',
        'exports-clear:$account',
        'prefs-clear:$account',
      ],
      arrange: AccountDeleteFakes.new,
    ),
  ]);

  // A confirmed deletion clears A's stores and signs out, whether the
  // repository's local sign-out reaches auth first or fails silently.
  for (final signOutFails in [false, true]) {
    final how = signOutFails ? 'failed' : 'emitted';
    testWidgets('a deletion in its own session clears A and signs out '
        '(local sign-out $how)', (tester) async {
      final (app, fakes) = await openAccount(tester);
      fakes.account.localSignOutFails = signOutFails;
      await confirmDeletion(tester);
      await tester.pumpAndSettle();
      expectACleared(app, fakes);
      expect(app.account, isNull);
      expect(find.text('Sign in'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  // The local sign-out removes the Account page before deletion returns, as
  // slow storage can on a device. The cleanup still runs for A.
  testWidgets('a deletion whose sign-out closes the page first still clears '
      'A', (tester) async {
    final (app, fakes) = await openAccount(tester);
    final after = fakes.account.holdAfterSignOut = Completer<void>();
    await confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(find.text('Sign in'), findsWidgets);
    expect(find.text('Delete account'), findsNothing);
    after.complete();
    await tester.pumpAndSettle();
    expectACleared(app, fakes);
    expect(tester.takeException(), isNull);
  });

  for (final change in SessionChange.values) {
    // A's deletion is confirmed after the session changed. A's stores are
    // still cleared: they belong to the deleted account whatever session is
    // current. With the local sign-out failing, only this screen could end
    // the later session, and it must not.
    for (final signOutFails in [false, true]) {
      final how = signOutFails ? 'failed' : 'emitted';
      testWidgets('a succeeding deletion in flight across ${change.name} '
          'clears A (local sign-out $how)', (tester) async {
        final (app, fakes) = await openAccount(tester);
        fakes.account.localSignOutFails = signOutFails;
        final hold = fakes.account.holdDelete = Completer<void>();
        await confirmDeletion(tester);
        final now = await app.session.change(tester, change, frame: false);
        await tester.pump(const Duration(seconds: 1));
        hold.complete();
        await tester.pumpAndSettle();
        expectACleared(app, fakes);
        if (signOutFails) {
          expect(app.account, now, reason: 'the later session was signed out');
        }
        expect(tester.takeException(), isNull);
      });
    }

    // A failed deletion clears nothing and its error stays with A.
    testWidgets('a failing deletion in flight across ${change.name} clears '
        'nothing', (tester) async {
      final (app, fakes) = await openAccount(tester);
      final hold = fakes.account.holdDelete = Completer<void>();
      await confirmDeletion(tester);
      final now = await app.session.change(tester, change, frame: false);
      await tester.pump(const Duration(seconds: 1));
      hold.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expectAKept(app, fakes);
      expect(app.account, now, reason: 'the later session was signed out');
      expect(find.text(deleteFailure), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The change lands while the first or the last cleanup step is in
    // flight: every step still runs, and the later session stays signed in.
    for (final last in [false, true]) {
      final step = last ? 'last' : 'first';
      testWidgets('a $step cleanup step in flight across ${change.name} '
          'finishes and leaves the later session signed in', (tester) async {
        final (app, fakes) = await openAccount(tester);
        fakes.account.localSignOutFails = true;
        final hold = Completer<void>();
        if (last) {
          fakes.preferences.holdDelete = hold;
        } else {
          fakes.operations.holdWrite = hold;
        }
        await confirmDeletion(tester);
        await tester.pump();
        expect(
          app.log.calls.last,
          last ? 'prefs-clear:${testUser.id}' : 'ops-clear:${testUser.id}',
        );
        final now = await app.session.change(tester, change, frame: false);
        await tester.pump(const Duration(seconds: 1));
        hold.complete();
        await tester.pumpAndSettle();
        expectACleared(app, fakes);
        expect(app.account, now, reason: 'the later session was signed out');
        expect(tester.takeException(), isNull);
      });
    }

    // Read-only, but it lists A's groups: it closes with A's session.
    testWidgets('the blockers dialog closes after ${change.name}', (
      tester,
    ) async {
      final (app, fakes) = await openAccount(tester);
      fakes.account.blockers = ['Weekend trip: settle this balance'];
      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.text('Resolve account blockers'), findsOneWidget);
      await app.session.change(tester, change);
      expect(find.text('Resolve account blockers'), findsNothing);
      expect(app.log.calls, isEmpty);
      expect(tester.takeException(), isNull);
    });
  }
}
