import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_notice.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';

import '../../fakes/account_delete_fakes.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const _deleteFailure =
    'Deletion is not confirmed. Check ownership, balances, your current password, and the deployed delete-account function before retrying.';

final _deleteButton = find.widgetWithText(OutlinedButton, 'Delete account');

/// Starts as A on Account, with a draft and a device preference for each of
/// A and B.
Future<(SessionApp, AccountDeleteFakes)> _openAccount(
  WidgetTester tester,
) async {
  final app = SessionApp();
  final fakes = AccountDeleteFakes(app);
  app.drafts.records[(testUser.id, testGroup.id)] = '{}';
  app.drafts.records[(otherUser.id, testGroup.id)] = '{}';
  fakes.preferences.values[testUser.id] = 'AUD';
  fakes.preferences.values[otherUser.id] = 'EUR';
  await app.start(tester);
  app.container.read(appRouterProvider).go(AppRoutes.account);
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    _deleteButton,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
  return (app, fakes);
}

DeletedAccountCleanupNotice _notice(SessionApp app) =>
    app.container.read(deletedAccountCleanupNoticeProvider);

Future<void> _confirmDeletion(WidgetTester tester) async {
  await tester.tap(_deleteButton);
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.enterText(dialogField('Current password'), 'secret');
  await tester.tap(dialogButton('Delete account'));
  await tester.pump();
}

void main() {
  testWidgets('a confirmed deletion records A after the server confirms, '
      'while A is still signed in and before the first cleanup step, then '
      'removes the record', (tester) async {
    final (app, fakes) = await _openAccount(tester);
    final seenAtAdd = <List<String?>>[];
    fakes.records.onAdd = (account) =>
        seenAtAdd.add([account, app.account, ...app.log.calls]);
    await _confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(seenAtAdd, [
      [testUser.id, testUser.id, 'delete-account:${testUser.id}'],
    ]);
    expect(fakes.records.accounts, isEmpty);
    expect(app.account, isNull);
    expect(_notice(app).accounts, isEmpty);
  });

  testWidgets('a record that cannot be written and a cleanup that fails '
      'publish a notice that outlives the sign-out and retries only A', (
    tester,
  ) async {
    final (app, fakes) = await _openAccount(tester);
    fakes.records.addError = StateError('storage unavailable');
    fakes.preferences.deleteError = StateError('storage unavailable');
    await _confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(app.account, isNull);
    expect(find.text(_deleteFailure), findsNothing);
    expect(_notice(app).accounts, {testUser.id});

    fakes.records.addError = null;
    fakes.preferences.deleteError = null;
    app.log.calls.clear();
    await tester.runAsync(_notice(app).retry);
    expect(app.log.calls, [
      'ops-clear:${testUser.id}',
      'exports-clear:${testUser.id}',
      'prefs-clear:${testUser.id}',
    ]);
    expect(fakes.preferences.values, {otherUser.id: 'EUR'});
    expect(fakes.records.accounts, isEmpty);
    expect(_notice(app).accounts, isEmpty);
  });

  testWidgets('a failing cleanup step keeps A\'s record, and the next '
      'start-up run finishes the cleanup', (tester) async {
    final (app, fakes) = await _openAccount(tester);
    fakes.preferences.deleteError = StateError('storage unavailable');
    await _confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(fakes.records.accounts, {testUser.id});
    expect(fakes.preferences.values, {testUser.id: 'AUD', otherUser.id: 'EUR'});
    expect(app.account, isNull);
    expect(tester.takeException(), isNull);
    // The record was written, so the next start-up retries; the app-wide
    // notice is only for a failed cleanup with no record.
    expect(_notice(app).accounts, isEmpty);

    fakes.preferences.deleteError = null;
    app.log.calls.clear();
    await tester.runAsync(
      () => app.container.read(deletedAccountCleanupProvider).resumePending(),
    );
    expect(app.log.calls, [
      'ops-clear:${testUser.id}',
      'exports-clear:${testUser.id}',
      'prefs-clear:${testUser.id}',
    ]);
    expect(fakes.preferences.values, {otherUser.id: 'EUR'});
    expect(fakes.records.accounts, isEmpty);
  });

  testWidgets('a record that cannot be written still clears A once', (
    tester,
  ) async {
    final (app, fakes) = await _openAccount(tester);
    fakes.records.addError = StateError('storage unavailable');
    await _confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(app.log.calls, [
      'delete-account:${testUser.id}',
      'ops-clear:${testUser.id}',
      'exports-clear:${testUser.id}',
      'prefs-clear:${testUser.id}',
    ]);
    expect(fakes.preferences.values, {otherUser.id: 'EUR'});
    expect(app.account, isNull);
    expect(tester.takeException(), isNull);
    expect(_notice(app).accounts, isEmpty);
  });

  testWidgets('a deletion that throws writes no record and clears nothing', (
    tester,
  ) async {
    final (app, fakes) = await _openAccount(tester);
    final added = <String>[];
    fakes.records.onAdd = added.add;
    final hold = fakes.account.holdDelete = Completer<void>();
    await _confirmDeletion(tester);
    hold.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(added, isEmpty);
    expect(app.log.calls, ['delete-account:${testUser.id}']);
    expect(fakes.preferences.values[testUser.id], 'AUD');
    expect(app.account, testUser.id);
    expect(find.text(_deleteFailure), findsOneWidget);
    expect(_notice(app).accounts, isEmpty);
  });

  // The server answered without confirming the deletion: the account may
  // still exist, so its saved requests must stay.
  testWidgets('an unconfirmed deletion response writes no record and clears '
      'nothing', (tester) async {
    final (app, fakes) = await _openAccount(tester);
    final added = <String>[];
    fakes.records.onAdd = added.add;
    final harness = DeleteHarness(deleted: false);
    await harness.signIn(testUser.id);
    fakes.account.real = SupabaseAccountRepository(harness.client);
    await _confirmDeletion(tester);
    for (var i = 0; i < 20 && harness.sends.isEmpty; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pump();
    }
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 100)),
    );
    await tester.pumpAndSettle();
    expect(harness.sends, ['Bearer token-${testUser.id}']);
    expect(added, isEmpty);
    expect(app.log.calls, ['delete-account:${testUser.id}']);
    expect(fakes.preferences.values[testUser.id], 'AUD');
    expect(app.account, testUser.id);
    expect(find.text(_deleteFailure), findsOneWidget);
    expect(_notice(app).accounts, isEmpty);
    await tester.runAsync(harness.events.cancel);
  });

  testWidgets('a deletion that returns without confirming writes no record, '
      'clears nothing and keeps A signed in', (tester) async {
    final (app, fakes) = await _openAccount(tester);
    final added = <String>[];
    fakes.records.onAdd = added.add;
    app.drafts.onDeleteAccount = (account) =>
        app.log.calls.add('drafts-clear:$account');
    fakes.account.returnsUnconfirmed = true;
    await _confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(added, isEmpty);
    expect(app.log.calls, ['delete-account:${testUser.id}']);
    expect(app.drafts.records.keys.toSet(), {
      (testUser.id, testGroup.id),
      (otherUser.id, testGroup.id),
    });
    expect(fakes.preferences.values, {testUser.id: 'AUD', otherUser.id: 'EUR'});
    expect(app.account, testUser.id);
    // Catches a direct auth-repository sign-out: FakeAuthRepository.signOut()
    // emits no signedOut event, so app.account alone would not change.
    expect(app.session.auth.didSignOut, isFalse);
    expect(find.text(_deleteFailure), findsOneWidget);
    expect(_notice(app).accounts, isEmpty);
  });

  testWidgets('a deletion that confirms and then throws still records and '
      'clears only A, and signs A out without a failure message', (
    tester,
  ) async {
    final (app, fakes) = await _openAccount(tester);
    final added = <String>[];
    fakes.records.onAdd = added.add;
    app.drafts.onDeleteAccount = (account) =>
        app.log.calls.add('drafts-clear:$account');
    fakes.account.throwsAfterConfirming = StateError('offline');
    await _confirmDeletion(tester);
    await tester.pumpAndSettle();
    expect(added, [testUser.id]);
    expect(app.log.calls, [
      'delete-account:${testUser.id}',
      'ops-clear:${testUser.id}',
      'drafts-clear:${testUser.id}',
      'exports-clear:${testUser.id}',
      'prefs-clear:${testUser.id}',
    ]);
    expect(app.drafts.records.keys.toSet(), {(otherUser.id, testGroup.id)});
    expect(fakes.preferences.values, {otherUser.id: 'EUR'});
    expect(fakes.records.accounts, isEmpty);
    // The fake sent no signedOut event, so this is the screen's own
    // accountDeleted() call.
    expect(app.account, isNull);
    expect(find.text(_deleteFailure), findsNothing);
    expect(tester.takeException(), isNull);
    expect(_notice(app).accounts, isEmpty);
  });
}
