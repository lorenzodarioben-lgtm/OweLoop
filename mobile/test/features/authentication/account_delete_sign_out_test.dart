// The local sign-out that follows a confirmed account deletion, with the
// app's own repositories over the real SDK and the device's storage.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_notice.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/core/operations/secure_storage_durability.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../fakes/account_delete_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/expense_drafts_fakes.dart';
import '../../fakes/saved_session_device.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SavedSessionDevice device;
  late int confirmations;

  setUp(() async {
    device = await startSavedSessionDevice();
    confirmations = 0;
  });

  /// Deletes the account and waits for the server's confirmation and the work
  /// that needs nothing more from the device or the network. Returns whether
  /// the deletion has completed by then.
  Future<bool> delete() async {
    final confirmed = Completer<void>();
    var completed = false;
    final deletion = device.container
        .read(accountRepositoryProvider)
        .deleteAccount(
          'long-enough',
          accountId: accountA,
          onDeletionConfirmed: () async {
            confirmations++;
            confirmed.complete();
          },
        )
        .then((_) => completed = true);
    await Future.any([confirmed.future, deletion]);
    await pumpEventQueue();
    return completed;
  }

  test('completes and leaves the protected pages while the PKCE storage '
      'never answers, and reports the saved session until a retry '
      'works', () async {
    device.timeLimit = const Duration(milliseconds: 1);
    await device.launch();
    final verifier = device.hold[verifierKey] = Completer<void>();

    expect(await delete(), isTrue);

    expect(confirmations, 1);
    device.expectSignedOut();
    // The device answers in order, so the saved session waits as well.
    await device.until(() => device.controller.savedSessionRemains);
    expect(device.savedAccount, accountA);

    verifier.complete();
    await pumpEventQueue();
    await device.controller.clearSavedSession();
    expect(device.controller.savedSessionRemains, isFalse);
    await device.launch();
    device.expectSignedOut();
  });

  for (final (email, account) in [
    ('b@example.test', accountB),
    ('a@example.test', accountA),
  ]) {
    test('a PKCE storage that answers after $email signed in leaves that '
        'session alone', () async {
      final verifier = device.hold[verifierKey] = Completer<void>();
      expect(await delete(), isTrue);
      await device.signIn(email);
      final session = device.controller.authenticatedSession;
      expect(session, isNotNull);

      verifier.complete();
      await pumpEventQueue();

      expect(device.auth.currentUser?.id, account);
      expect(device.controller.isCurrentSession(session), isTrue);
      expect(device.savedAccount, account);
      expect(device.controller.savedSessionRemains, isFalse);
      await device.launch();
      expect(device.controller.state.user?.id, account);
    });
  }

  test('a PKCE storage that throws leaves nothing for the next launch to '
      'restore', () async {
    device.failing.add(verifierKey);

    expect(await delete(), isTrue);

    device.expectSignedOut();
    expect(device.savedAccount, isNull);
    expect(device.controller.savedSessionRemains, isFalse);
    await device.launch();
    device.expectSignedOut();
  });

  test('a saved session whose removal the device answers with false is '
      'reported, and a retry works', () async {
    device.refusing.add(sessionKey);

    expect(await delete(), isTrue);

    device.expectSignedOut();
    expect(device.savedAccount, accountA);
    expect(device.controller.savedSessionRemains, isTrue);
    device.refusing.clear();
    await device.controller.clearSavedSession();
    expect(device.controller.savedSessionRemains, isFalse);
    await device.launch();
    device.expectSignedOut();
  });

  test('CONTROL: an unconfirmed deletion changes nothing', () async {
    device.confirmsDeletion = false;
    final session = device.controller.authenticatedSession;

    await expectLater(delete(), throwsA(isA<AccountOperationException>()));
    await pumpEventQueue();

    expect(confirmations, 0);
    expect(device.auth.currentUser?.id, accountA);
    expect(device.controller.isCurrentSession(session), isTrue);
    expect(device.savedAccount, accountA);
    await device.launch();
    expect(device.controller.state.status, AuthenticationStatus.authenticated);
  });

  test('completes and signs out when the confirmation callback never '
      'answers, and its late answer leaves a later account alone', () async {
    final answer = Completer<void>();
    await SupabaseAccountRepository(
      Supabase.instance.client,
      confirmationLimit: const Duration(milliseconds: 1),
    ).deleteAccount(
      'long-enough',
      accountId: accountA,
      onDeletionConfirmed: () => answer.future,
    );
    await pumpEventQueue();
    device.expectSignedOut();

    await device.signIn('b@example.test');
    answer.completeError(StateError('disk failure'));
    await pumpEventQueue();

    expect(device.controller.state.user?.id, accountB);
    expect(device.savedAccount, accountB);
  });

  test('reports the deleted account only once its session is gone', () async {
    final reported = <(String, String?)>[];
    await SupabaseAccountRepository(
      Supabase.instance.client,
      onSignedOut: (id) => reported.add((id, device.auth.currentUser?.id)),
    ).deleteAccount(
      'long-enough',
      accountId: accountA,
      onDeletionConfirmed: () async {},
    );

    expect(reported, [(accountA, null)]);
  });

  test('leaves the protected pages when the session is already gone at the '
      'confirmation', () async {
    // Holds back the signedOut event, which would tell the app by itself.
    device.hold[verifierKey] = Completer<void>();

    await device.container
        .read(accountRepositoryProvider)
        .deleteAccount(
          'long-enough',
          accountId: accountA,
          onDeletionConfirmed: () async => device.auth.signOut().ignore(),
        );

    device.expectSignedOut();
  });

  test('reports nothing when another account is current', () async {
    final reported = <String>[];
    await SupabaseAccountRepository(
      Supabase.instance.client,
      onSignedOut: reported.add,
    ).deleteAccount(
      'long-enough',
      accountId: accountA,
      onDeletionConfirmed: () => device.signIn('b@example.test'),
    );

    expect(reported, isEmpty);
    expect(device.auth.currentUser?.id, accountB);
  });

  test('signs out this device only', () async {
    await delete();
    expect(device.logoutScopes, ['local']);
  });

  for (final emails in [
    ['b@example.test'],
    ['a@example.test'],
    ['b@example.test', 'a@example.test'],
  ]) {
    test('a recording that lands after ${emails.join(' then ')} signed in '
        'finishes the cleanup of the deleted account only', () async {
      final log = CallLog();
      final preferences = RecordingDevicePreferences(log);
      preferences.values.addAll({accountA: 'AUD', accountB: 'EUR'});
      final landed = Completer<void>();
      FlutterSecureStorage.setMockInitialValues({});
      final records = SecureDeletedAccountCleanupStore(
        const FlutterSecureStorage(),
        flush: () => landed.future,
      );
      final cleanup = DeletedAccountCleanup(
        records: records,
        operations: RecordingOperationStore(log),
        drafts: MemoryExpenseDraftStore(),
        exports: RecordingExportSharing(log),
        preferences: preferences,
      );
      const limit = Duration(milliseconds: 1);
      final notice = DeletedAccountCleanupNotice(cleanup, limit: limit);
      await SupabaseAccountRepository(
        Supabase.instance.client,
        confirmationLimit: limit,
        onSignedOut: device.controller.deletedAccountSignedOut,
      ).deleteAccount(
        'long-enough',
        accountId: accountA,
        onDeletionConfirmed: () => cleanup.record(accountA),
      );
      device.expectSignedOut();
      // As the account page does; it returns although nothing has landed.
      await notice.cleanUp(accountA, recorded: false);
      expect(notice.accounts, {accountA});
      for (final email in emails) {
        await device.signIn(email);
      }
      final session = device.controller.authenticatedSession;
      expect(session, isNotNull);

      landed.complete();
      await pumpEventQueue();

      expect(device.controller.isCurrentSession(session), isTrue);
      expect(notice.accounts, isEmpty);
      expect(await records.pending(), isEmpty);
      expect(preferences.values, {accountB: 'EUR'});
      expect(log.calls, [
        'ops-clear:$accountA',
        'exports-clear:$accountA',
        'prefs-clear:$accountA',
      ]);
    });
  }

  // The callback waits for the disk fence, whose limit is only a default
  // argument, so it is measured here on the test's clock.
  testWidgets('the confirmation limit is longer than the limit of the disk '
      'fence', (tester) async {
    const channel = MethodChannel('oweloop/secure_storage');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) => Completer().future);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    Object? error;
    unawaited(
      flushSecureStorage(
        android: true,
      ).then<void>((_) {}, onError: (Object e) => error = e),
    );
    var fence = Duration.zero;
    while (error == null && fence < const Duration(minutes: 1)) {
      await tester.pump(const Duration(seconds: 1));
      fence += const Duration(seconds: 1);
    }

    expect(error, isA<TimeoutException>());
    expect(
      SupabaseAccountRepository(Supabase.instance.client).confirmationLimit,
      greaterThan(fence),
    );
  });

  test('a report for an account that is no longer shown changes '
      'nothing', () async {
    await device.signIn('b@example.test');
    final session = device.controller.authenticatedSession;

    device.controller.deletedAccountSignedOut(accountA);

    expect(device.controller.isCurrentSession(session), isTrue);
    expect(device.controller.state.user?.id, accountB);
  });
}
