import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';

import '../../fakes/account_delete_fakes.dart';

const accountA = '11111111-1111-1111-1111-111111111111';
const accountB = '22222222-2222-2222-2222-222222222222';

Future<DeleteHarness> start(
  DeleteHarness harness,
  void Function(void Function()) addTearDown, {
  bool signIn = true,
  bool expired = false,
}) async {
  addTearDown(harness.client.dispose);
  addTearDown(harness.events.cancel);
  if (signIn) {
    await harness.signIn(
      accountA,
      token: expired ? expiredToken(accountA) : null,
    );
  }
  return harness;
}

final notConfirmed = throwsA(isA<AccountOperationException>());

/// Makes the confirmation callback wait for [release]. The returned future
/// completes when the callback starts.
Future<void> holdConfirmation(DeleteHarness harness, Completer<void> release) {
  final started = Completer<void>();
  harness.whileConfirming = (_) {
    started.complete();
    return release.future;
  };
  return started.future;
}

/// Waits until [deletion] has called its confirmation callback, or has ended
/// without calling it, then lets any work the repository did not wait for
/// run. The functions client encodes and decodes JSON on another isolate, so
/// no number of event-loop turns here bounds the wait.
Future<void> untilConfirming(
  DeleteHarness harness,
  Future<void> started,
  Future<void> deletion,
) async {
  await Future.any([started, deletion]);
  expect(harness.confirmations, hasLength(1));
  await pumpEventQueue();
}

void main() {
  test('a confirmed deletion signs the deleted account out locally', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await pumpEventQueue();
    expect(harness.sends, ['Bearer token-$accountA']);
    expect(harness.current, isNull);
    expect(harness.logouts, ['Bearer token-$accountA']);
    expect(await harness.signedOut(), 1);
  });

  // The callback persists the cleanup record. If it ran after the sign-out,
  // an app exit during the sign-out would leave a confirmed deletion with
  // nothing to retry its cleanup.
  test('the confirmation callback runs once, after the server confirms and '
      'before any sign-out', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    final sendsSeen = <List<String>>[];
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: () {
        sendsSeen.add(List.of(harness.sends));
        return harness.confirmed();
      },
    );
    await pumpEventQueue();
    expect(sendsSeen, [
      ['Bearer token-$accountA'],
    ]);
    expect(harness.confirmations, [(accountA, 0)]);
    expect(harness.current, isNull);
    expect(harness.logouts, ['Bearer token-$accountA']);
  });

  // The callback persists the cleanup record across an await. A sign-out
  // that started before it finished would race that write.
  test('the sign-out waits for the confirmation callback to finish', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    final release = Completer<void>();
    final started = holdConfirmation(harness, release);
    final deletion = SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await untilConfirming(harness, started, deletion);
    final logoutsWhileHeld = List.of(harness.logouts);
    final currentWhileHeld = harness.current;
    release.complete();
    await deletion;
    await pumpEventQueue();
    expect(harness.confirmations, [(accountA, 0)]);
    expect(logoutsWhileHeld, isEmpty);
    expect(currentWhileHeld, accountA);
    expect(harness.confirmationsFinished, [(accountA, 0)]);
    expect(harness.logouts, ['Bearer token-$accountA']);
    expect(harness.current, isNull);
  });

  test('another account signed in while the confirmation callback is '
      'pending stays signed in', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    final release = Completer<void>();
    final started = holdConfirmation(harness, release);
    final deletion = SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await untilConfirming(harness, started, deletion);
    final logoutsWhileHeld = List.of(harness.logouts);
    await harness.signIn(accountB);
    release.complete();
    await deletion;
    expect(logoutsWhileHeld, isEmpty);
    expect(harness.confirmationsFinished, [(accountB, 0)]);
    expect(harness.current, accountB);
    expect(harness.logouts, isEmpty);
  });

  test('another account signed in while the callback runs stays signed '
      'in', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    harness.whileConfirming = (h) => h.signIn(accountB);
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    expect(harness.confirmations, [(accountA, 0)]);
    expect(harness.current, accountB);
    expect(harness.logouts, isEmpty);
  });

  test('a callback that throws does not undo the confirmed deletion, and the '
      'deleted account is still signed out', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    harness.whileConfirming = (_) async => throw StateError('disk failure');
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await pumpEventQueue();
    expect(harness.confirmations, [(accountA, 0)]);
    expect(harness.current, isNull);
    expect(harness.logouts, ['Bearer token-$accountA']);
  });

  // gotrue rethrows these from the local sign-out after it has removed the
  // session (401, 403 and 404 it ignores itself).
  for (final status in [400, 500]) {
    test('a confirmed deletion tolerates Auth rejecting the deleted user\'s '
        'sign-out with $status', () async {
      final harness = await start(
        DeleteHarness(logoutStatus: status),
        addTearDown,
      );
      await SupabaseAccountRepository(harness.client).deleteAccount(
        'secret',
        accountId: accountA,
        onDeletionConfirmed: harness.confirmed,
      );
      await pumpEventQueue();
      expect(harness.current, isNull);
      expect(harness.logouts, ['Bearer token-$accountA']);
    });
  }

  test('a confirmed deletion completes when the local sign-out throws a '
      'non-Auth error', () async {
    final harness = await start(DeleteHarness(pkceFails: true), addTearDown);
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    expect(harness.sends, ['Bearer token-$accountA']);
    expect(harness.current, isNull);
  });

  test('a switch to another account between the read and the send still '
      'sends the deleted account\'s token', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    final deletion = SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await harness.signIn(accountB);
    await deletion;
    expect(harness.sends, ['Bearer token-$accountA']);
    expect(harness.current, accountB);
    expect(harness.logouts, isEmpty);
  });

  test('an expired session refreshed for the same account sends the '
      'refreshed token', () async {
    final harness = await start(DeleteHarness(), addTearDown, expired: true);
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    expect(harness.refreshes, 1);
    expect(harness.sends, ['Bearer refreshed-$accountA']);
    expect(harness.current, isNull);
  });

  test(
    'an expired session refreshed as another account sends nothing',
    () async {
      final harness = await start(
        DeleteHarness(refreshTo: accountB),
        addTearDown,
        expired: true,
      );
      await expectLater(
        SupabaseAccountRepository(harness.client).deleteAccount(
          'secret',
          accountId: accountA,
          onDeletionConfirmed: harness.confirmed,
        ),
        notConfirmed,
      );
      expect(harness.sends, isEmpty);
      expect(harness.logouts, isEmpty);
    },
  );

  test('a switch to another account while the expired session refreshes '
      'still sends the deleted account\'s refreshed token', () async {
    final harness = await start(
      DeleteHarness(duringRefresh: (h) => h.signIn(accountB)),
      addTearDown,
      expired: true,
    );
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    expect(harness.refreshes, 1);
    expect(harness.sends, ['Bearer refreshed-$accountA']);
    expect(harness.logouts, isEmpty);
    expect(harness.current, accountB);
  });

  test('a switch to another account while the deletion is in flight leaves '
      'that account signed in', () async {
    final harness = await start(
      DeleteHarness(during: (h) => h.signIn(accountB)),
      addTearDown,
    );
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    expect(harness.current, accountB);
    expect(harness.logouts, isEmpty);
  });

  test('a return to the deleted account while the deletion is in flight '
      'still signs it out', () async {
    final harness = await start(
      DeleteHarness(
        during: (h) async {
          await h.signIn(accountB);
          await h.signIn(accountA);
        },
      ),
      addTearDown,
    );
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await pumpEventQueue();
    expect(harness.current, isNull);
    expect(harness.logouts, ['Bearer token-$accountA']);
  });

  test('a sign-out while the deletion is in flight sends no second '
      'sign-out', () async {
    final harness = await start(
      DeleteHarness(during: (h) => h.client.auth.signOut()),
      addTearDown,
    );
    await SupabaseAccountRepository(harness.client).deleteAccount(
      'secret',
      accountId: accountA,
      onDeletionConfirmed: harness.confirmed,
    );
    await pumpEventQueue();
    expect(harness.current, isNull);
    expect(harness.logouts, ['Bearer token-$accountA']);
    expect(await harness.signedOut(), 1, reason: 'only the in-flight sign-out');
  });

  // The screen confirmed A, but the device's session became B before the
  // app state caught up. The token sent would be B's, deleting B.
  test('a current session of another account sends nothing', () async {
    final harness = await start(DeleteHarness(), addTearDown);
    await harness.signIn(accountB);
    await expectLater(
      SupabaseAccountRepository(harness.client).deleteAccount(
        'secret',
        accountId: accountA,
        onDeletionConfirmed: harness.confirmed,
      ),
      notConfirmed,
    );
    expect(harness.sends, isEmpty);
    expect(harness.refreshes, 0);
    expect(harness.current, accountB);
    expect(harness.logouts, isEmpty);
  });

  test('an expired session of another account sends nothing and is not '
      'refreshed', () async {
    final harness = await start(DeleteHarness(), addTearDown, signIn: false);
    await harness.signIn(accountB, token: expiredToken(accountB));
    await expectLater(
      SupabaseAccountRepository(harness.client).deleteAccount(
        'secret',
        accountId: accountA,
        onDeletionConfirmed: harness.confirmed,
      ),
      notConfirmed,
    );
    expect(harness.refreshes, 0);
    expect(harness.sends, isEmpty);
    expect(harness.current, accountB);
  });

  test('no local session sends nothing', () async {
    final harness = await start(DeleteHarness(), addTearDown, signIn: false);
    await expectLater(
      SupabaseAccountRepository(harness.client).deleteAccount(
        'secret',
        accountId: accountA,
        onDeletionConfirmed: harness.confirmed,
      ),
      notConfirmed,
    );
    expect(harness.sends, isEmpty);
    expect(harness.logouts, isEmpty);
    expect(await harness.signedOut(), 0);
  });

  test('an unconfirmed deletion keeps the session and throws', () async {
    final harness = await start(DeleteHarness(deleted: false), addTearDown);
    await expectLater(
      SupabaseAccountRepository(harness.client).deleteAccount(
        'secret',
        accountId: accountA,
        onDeletionConfirmed: harness.confirmed,
      ),
      notConfirmed,
    );
    expect(harness.confirmations, isEmpty);
    expect(harness.current, accountA);
    expect(harness.logouts, isEmpty);
  });
}
