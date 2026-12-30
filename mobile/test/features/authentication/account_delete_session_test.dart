import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_notice.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/account_delete_fakes.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const deleteFailure =
    'Deletion is not confirmed. Check ownership, balances, your current password, and the deployed delete-account function before retrying.';

final deleteButton = find.widgetWithText(OutlinedButton, 'Delete account');

/// Starts as A on Account, with a saved draft and a device preference for
/// each of A and B.
Future<(SessionApp, AccountDeleteFakes)> openAccount(
  WidgetTester tester, {
  DeletedAccountCleanupStore? store,
}) async {
  final app = SessionApp();
  final fakes = AccountDeleteFakes(app, store: store);
  app.drafts.records[(testUser.id, testGroup.id)] = '{}';
  app.drafts.records[(otherUser.id, testGroup.id)] = '{}';
  fakes.preferences.values[testUser.id] = 'AUD';
  fakes.preferences.values[otherUser.id] = 'EUR';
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

/// A's deletion was sent as A, then every cleanup step ran for A only.
/// [failed] names the step that threw, whose store keeps A's data. B's draft
/// and preference are kept.
void expectACleared(
  SessionApp app,
  AccountDeleteFakes fakes, {
  CleanupStep? failed,
}) {
  final a = testUser.id;
  final b = otherUser.id;
  expect(app.log.calls, [
    'delete-account:$a',
    'ops-clear:$a',
    'exports-clear:$a',
    'prefs-clear:$a',
  ]);
  expect(app.drafts.records.keys.toSet(), {
    if (failed == CleanupStep.drafts) (a, testGroup.id),
    (b, testGroup.id),
  });
  expect(fakes.preferences.values, {
    if (failed == CleanupStep.preferences) a: 'AUD',
    b: 'EUR',
  });
}

enum CleanupStep { operations, drafts, exports, preferences }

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
      expect(fakes.account.expectedAccounts, [testUser.id]);
      expect(app.account, isNull);
      expect(find.text('Sign in'), findsWidgets);
      expect(tester.takeException(), isNull);
    });
  }

  // The real repository over a client whose local sign-out throws an error
  // that is not an AuthException, after the server confirmed the deletion.
  // gotrue removes the session first and never emits signedOut, so only the
  // screen's accountDeleted() signs out.
  testWidgets('a deletion whose local sign-out throws still clears A and '
      'signs out', (tester) async {
    final (app, fakes) = await openAccount(tester);
    final harness = DeleteHarness(pkceFails: true);
    await harness.signIn(testUser.id);
    fakes.account.real = SupabaseAccountRepository(harness.client);
    await confirmDeletion(tester);
    // The functions client encodes the body on an isolate: real time.
    for (var i = 0; i < 20 && app.log.calls.length < 4; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(harness.sends, ['Bearer token-${testUser.id}']);
    expect(harness.current, isNull);
    expectACleared(app, fakes);
    expect(app.account, isNull);
    expect(find.text(deleteFailure), findsNothing);
    expect(find.text('Sign in'), findsWidgets);
    expect(tester.takeException(), isNull);
    // Not disposed: under the widget-test binding the client's dispose never
    // completes, even in real time. It holds no timers (no auto refresh).
    await tester.runAsync(harness.events.cancel);
  });

  // Neither the PKCE storage nor the first cleanup step answers, so neither a
  // signedOut event nor the screen's accountDeleted() call can sign out.
  testWidgets('a confirmed deletion leaves the Account page while the device '
      'storage does not answer', (tester) async {
    final (app, fakes) = await openAccount(tester);
    final harness = DeleteHarness(pkceStorage: StalledPkceStorage());
    await harness.signIn(testUser.id);
    final auth = app.container.read(authenticationControllerProvider);
    fakes.account.real = SupabaseAccountRepository(
      harness.client,
      onSignedOut: auth.deletedAccountSignedOut,
    );
    final cleanup = fakes.operations.holdWrite = Completer<void>();
    await confirmDeletion(tester);
    for (var i = 0; i < 20 && app.log.calls.length < 2; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.pumpAndSettle();
    expect(app.log.calls, [
      'delete-account:${testUser.id}',
      'ops-clear:${testUser.id}',
      'exports-clear:${testUser.id}',
      'prefs-clear:${testUser.id}',
    ]);
    expect(fakes.records.accounts, {testUser.id}, reason: 'still in flight');
    expect(app.account, isNull);
    expect(find.text('Delete account'), findsNothing);
    expect(find.text('Sign in'), findsWidgets);

    cleanup.complete();
    await tester.pumpAndSettle();
    expectACleared(app, fakes);
    expect(tester.takeException(), isNull);
    await tester.runAsync(harness.events.cancel);
  });

  testWidgets('a deletion whose record never lands leaves the Account page, '
      'clears A and reports what may remain', (tester) async {
    final landed = Completer<void>();
    FlutterSecureStorage.setMockInitialValues({});
    final (app, fakes) = await openAccount(
      tester,
      store: SecureDeletedAccountCleanupStore(
        const FlutterSecureStorage(),
        flush: () => landed.future,
      ),
    );
    final harness = DeleteHarness();
    await harness.signIn(testUser.id);
    final auth = app.container.read(authenticationControllerProvider);
    fakes.account.real = SupabaseAccountRepository(
      harness.client,
      onSignedOut: auth.deletedAccountSignedOut,
    );
    await confirmDeletion(tester);
    for (var i = 0; i < 20 && harness.sends.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 20));
    await tester.pumpAndSettle();
    expect(app.account, isNull);
    expect(find.text('Delete account'), findsNothing);
    expectACleared(app, fakes);
    final notice = app.container.read(deletedAccountCleanupNoticeProvider);
    expect(notice.accounts, isEmpty);

    await tester.pump(const Duration(seconds: 20));
    expect(notice.accounts, {testUser.id});
    landed.complete();
    await tester.pumpAndSettle();
    expect(notice.accounts, isEmpty);
    expectACleared(app, fakes);
    expect(tester.takeException(), isNull);
    await tester.runAsync(harness.events.cancel);
  });

  // The device's session became B before the send, but the app has not yet
  // processed B's event and still shows A. Sending the device's token would
  // delete B while the cleanup below clears A.
  testWidgets('a deletion confirmed for A while the device session is '
      'already B sends nothing and clears nothing', (tester) async {
    final (app, fakes) = await openAccount(tester);
    final harness = DeleteHarness();
    await harness.signIn(otherUser.id);
    fakes.account.real = SupabaseAccountRepository(harness.client);
    await confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(harness.sends, isEmpty);
    expect(harness.current, otherUser.id);
    expectAKept(app, fakes);
    expect(fakes.account.expectedAccounts, [testUser.id]);
    expect(fakes.preferences.values[otherUser.id], 'EUR');
    expect(app.account, testUser.id);
    expect(find.text(deleteFailure), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.runAsync(harness.events.cancel);
  });

  // B's sign-in reaches the app only after A's deletion is confirmed, so the
  // app still shows A and signs out. B's event then loads B: the sign-out
  // must not strand it.
  testWidgets('a sign-in to B delivered after the deletion confirms loads '
      'B', (tester) async {
    final (app, fakes) = await openAccount(tester);
    fakes.account.localSignOutFails = true;
    final hold = fakes.account.holdDelete = Completer<void>();
    await confirmDeletion(tester);
    final auth = app.container.read(authenticationControllerProvider);
    final seen = <String>[];
    void record() =>
        seen.add('${auth.state.status.name}:${auth.state.user?.id}');
    auth.addListener(record);
    addTearDown(() => auth.removeListener(record));
    hold.complete();
    Timer.run(() => app.session.emitNow(SessionChange.switchAccount));
    await tester.pumpAndSettle();
    expectACleared(app, fakes);
    expect(seen, [
      'signedOut:null',
      'loading:${otherUser.id}',
      'authenticated:${otherUser.id}',
    ], reason: 'A was signed out while shown, then B loaded');
    expect(app.account, otherUser.id);
    expect(tester.takeException(), isNull);
  });

  // A's deletion is confirmed while a later session of A is still loading
  // its profile: the app shows A but is not yet authenticated. With the
  // local sign-out failing no event arrives, so the screen must sign out
  // this session too, and the profile load that finishes afterwards must
  // not bring A back.
  testWidgets('a deletion confirmed while a later session of A is loading '
      'signs it out', (tester) async {
    final (app, fakes) = await openAccount(tester);
    fakes.account.localSignOutFails = true;
    final hold = fakes.account.holdDelete = Completer<void>();
    await confirmDeletion(tester);
    // Hold the second profile load from here: A's, after B's.
    final profiles = app.session.profiles;
    final load = profiles.loadHandler!;
    final profileHold = Completer<void>();
    var loads = 0;
    profiles.loadHandler = () async {
      final profile = await load();
      if (++loads == 2) await profileHold.future;
      return profile;
    };
    await app.session.change(
      tester,
      SessionChange.switchAndReturn,
      frame: false,
    );
    final auth = app.container.read(authenticationControllerProvider);
    expect(
      '${auth.state.status.name}:${auth.state.user?.id}',
      'loading:${testUser.id}',
      reason: 'the later session of A is still loading its profile',
    );
    expect(auth.authenticatedSession, isNull);
    hold.complete();
    await tester.pumpAndSettle();
    expectACleared(app, fakes);
    expect(app.account, isNull, reason: 'the loading session of A ended');
    profileHold.complete();
    await tester.pumpAndSettle();
    expect(app.account, isNull, reason: 'the stale profile load is dropped');
    expect(find.text('Sign in'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  // Each cleanup step runs whether or not another one failed, and the
  // deletion still ends signed out. With the repository's sign-out failing,
  // only the screen's accountDeleted() call can sign out, so a failed step
  // that escaped the loop would leave A signed in.
  for (final signOutFails in [false, true]) {
    final how = signOutFails ? 'failed' : 'emitted';
    for (final step in CleanupStep.values) {
      testWidgets('a failing ${step.name} cleanup step still runs the other '
          'steps for A (local sign-out $how)', (tester) async {
        final (app, fakes) = await openAccount(tester);
        fakes.account.localSignOutFails = signOutFails;
        final error = StateError('storage unavailable');
        switch (step) {
          case CleanupStep.operations:
            fakes.operations.writeError = error;
          case CleanupStep.drafts:
            app.drafts.deleteAccountError = error;
          case CleanupStep.exports:
            fakes.exports.clearError = error;
          case CleanupStep.preferences:
            fakes.preferences.deleteError = error;
        }
        await confirmDeletion(tester);
        await tester.pumpAndSettle();
        expectACleared(app, fakes, failed: step);
        expect(app.account, isNull);
        expect(find.text('Sign in'), findsWidgets);
        expect(tester.takeException(), isNull);
      });
    }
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
    // current. Neither the repository's local sign-out nor this screen may
    // end B's session. A later session of A must end: with the local
    // sign-out failing after gotrue removed the session, no event arrives,
    // so only this screen can sign it out.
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
        expect(
          app.account,
          change == SessionChange.switchAndReturn ? null : now,
          reason: 'the deleted account, and only it, is signed out',
        );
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
      expect(
        app.account,
        now,
        reason: 'a failed deletion leaves the current session signed in',
      );
      expect(find.text(deleteFailure), findsNothing);
      expect(tester.takeException(), isNull);
    });

    // The change lands while the first or the last cleanup step is in
    // flight: every step still runs, B stays signed in, and a later session
    // of A is signed out.
    for (final last in [false, true]) {
      final step = last ? 'last' : 'first';
      testWidgets('a $step cleanup step in flight across ${change.name} '
          'finishes and signs out only the deleted account', (tester) async {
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
        expect(app.log.calls, [
          'delete-account:${testUser.id}',
          'ops-clear:${testUser.id}',
          'exports-clear:${testUser.id}',
          'prefs-clear:${testUser.id}',
        ]);
        expect(fakes.records.accounts, {testUser.id}, reason: 'in flight');
        final now = await app.session.change(tester, change, frame: false);
        await tester.pump(const Duration(seconds: 1));
        hold.complete();
        await tester.pumpAndSettle();
        expectACleared(app, fakes);
        expect(
          app.account,
          change == SessionChange.switchAndReturn ? null : now,
          reason: 'the deleted account, and only it, is signed out',
        );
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
