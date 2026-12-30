// Sign-out against the session supabase_flutter saves on the device: the real
// Supabase.initialize with its default storage, as main.dart runs it, over a
// faked shared_preferences platform channel and faked HTTP. A launch keeps
// the device's data and drops everything held in memory.
import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';
import 'package:oweloop/features/authentication/data/supabase_auth_repository.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../fakes/account_delete_fakes.dart' show sessionJson;
import '../../fakes/saved_session_device.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late SavedSessionDevice device;

  setUp(() async => device = await startSavedSessionDevice());

  test('CONTROL: without a sign-out the next launch restores the '
      'account', () async {
    await device.launch();

    expect(device.controller.state.status, AuthenticationStatus.authenticated);
    expect(device.controller.state.user?.id, accountA);
  });

  test('a sign-out whose PKCE verifier removal fails is not undone by the '
      'next launch', () async {
    device.failing.add(verifierKey);

    await device.controller.signOut();
    await pumpEventQueue();

    device.expectSignedOut();
    expect(device.controller.savedSessionRemains, isFalse);
    expect(device.savedAccount, isNull);
    await device.launch();
    device.expectSignedOut();
  });

  test('an offline sign-out is not undone by the next launch', () async {
    device.offline = true;

    await device.controller.signOut();
    await pumpEventQueue();

    device.expectSignedOut();
    expect(device.controller.savedSessionRemains, isFalse);
    await device.launch();
    device.expectSignedOut();
  });

  test('events queued when a sign-out starts restore neither the '
      'state nor the saved session', () async {
    device.failing.add(verifierKey);

    // Enough that the SDK is still saving the session for the last ones when
    // the sign-out has already failed.
    for (var i = 0; i < 20; i++) {
      // ignore: invalid_use_of_internal_member
      device.auth.notifyAllSubscribers(AuthChangeEvent.userUpdated);
    }
    await device.controller.signOut();
    await pumpEventQueue();

    device.expectSignedOut();
    expect(device.savedAccount, isNull);
    await device.launch();
    device.expectSignedOut();
  });

  group('the saved session cannot be removed', () {
    setUp(() => device.failing.add(sessionKey));

    test('the sign-out reports it, and a retry that works stops the next '
        'launch restoring the account', () async {
      await device.controller.signOut();
      await pumpEventQueue();

      device.expectSignedOut();
      expect(device.controller.savedSessionRemains, isTrue);
      expect(device.savedAccount, accountA);

      await device.controller.clearSavedSession();
      expect(device.controller.savedSessionRemains, isTrue);

      device.failing.clear();
      await device.controller.clearSavedSession();
      expect(device.controller.savedSessionRemains, isFalse);
      expect(device.savedAccount, isNull);
      await device.launch();
      device.expectSignedOut();
    });

    test('it is reported when the PKCE verifier cannot be removed '
        'either', () async {
      device.failing.add(verifierKey);

      await device.controller.signOut();
      await pumpEventQueue();

      device.expectSignedOut();
      expect(device.controller.savedSessionRemains, isTrue);
    });

    test('it is reported while the network request is still pending', () async {
      final logout = device.holdLogout = Completer<void>();
      device.offline = true;

      final signOut = device.controller.signOut();
      await pumpEventQueue();

      device.expectSignedOut();
      expect(device.controller.savedSessionRemains, isTrue);
      logout.complete();
      await signOut;
      await pumpEventQueue();
      expect(device.controller.savedSessionRemains, isTrue);
    });

    for (final (email, account) in [
      ('b@example.test', accountB),
      ('a@example.test', accountA),
    ]) {
      test('a retry leaves the session of $email, who signed in since, '
          'alone', () async {
        await device.controller.signOut();
        await pumpEventQueue();
        device.failing.clear();
        await device.signIn(email);

        await device.controller.clearSavedSession();

        expect(device.savedAccount, account);
        expect(device.controller.savedSessionRemains, isFalse);
        await device.launch();
        expect(
          device.controller.state.status,
          AuthenticationStatus.authenticated,
        );
        expect(device.controller.state.user?.id, account);
      });
    }

    test('a later sign-out that works withdraws the report', () async {
      await device.controller.signOut();
      await pumpEventQueue();
      device.failing.clear();
      await device.signIn('b@example.test');
      expect(device.controller.savedSessionRemains, isTrue);

      await device.controller.signOut();
      await pumpEventQueue();

      device.expectSignedOut();
      expect(device.controller.savedSessionRemains, isFalse);
      expect(device.savedAccount, isNull);
    });

    test('a removal that fails after another account signed in is not '
        'reported', () async {
      final removal = device.hold[verifierKey] = Completer<void>();
      final signOut = device.controller.signOut();
      await pumpEventQueue();
      final signIn = device.auth.signInWithPassword(
        email: 'b@example.test',
        password: 'long-enough',
      );
      await signIn;
      removal.complete();
      await signOut;
      await pumpEventQueue();

      expect(device.controller.state.user?.id, accountB);
      expect(device.controller.savedSessionRemains, isFalse);
      expect(device.savedAccount, accountB);
    });
  });

  test('a removal the device answers with false is reported, and a retry '
      'that works stops the next launch restoring the account', () async {
    device.refusing.add(sessionKey);

    await device.controller.signOut();
    await pumpEventQueue();
    device.expectSignedOut();
    expect(device.savedAccount, accountA);
    expect(device.controller.savedSessionRemains, isTrue);

    // The plugin's own cache no longer has the key; the device still does.
    await device.controller.clearSavedSession();
    expect(device.controller.savedSessionRemains, isTrue);

    device.refusing.clear();
    await device.controller.clearSavedSession();
    expect(device.controller.savedSessionRemains, isFalse);
    await device.launch();
    device.expectSignedOut();
  });

  test('nothing can sign in between the session check and the removal it '
      'allows', () async {
    await device.controller.signOut();
    await pumpEventQueue();
    final auth = device.auth;
    final storage = _SignInAfterInitialize(auth);

    await SupabaseAuthRepository(
      Supabase.instance.client,
      savedSession: () => storage,
    ).clearSavedSession();

    expect(storage.heldAtRemoval, [null]);
    await pumpEventQueue();
    expect(auth.currentUser?.id, accountB);
  });

  test('removing a saved session that is already gone is not '
      'reported', () async {
    await device.controller.signOut();
    await pumpEventQueue();
    expect(device.savedAccount, isNull);

    await device.controller.clearSavedSession();

    expect(device.controller.savedSessionRemains, isFalse);
  });

  for (final verifierFails in [false, true]) {
    test(
      'an account that signs in while a sign-out is removing the saved '
      'session is kept${verifierFails ? ' when the sign-out fails' : ''}',
      () async {
        if (verifierFails) device.failing.add(verifierKey);
        final removal = device.hold[sessionKey] = Completer<void>();
        final signOut = device.controller.signOut();
        await pumpEventQueue();
        await device.auth.signInWithPassword(
          email: 'b@example.test',
          password: 'long-enough',
        );
        removal.complete();
        await signOut;
        await pumpEventQueue();

        expect(
          device.controller.state.status,
          AuthenticationStatus.authenticated,
        );
        expect(device.controller.state.user?.id, accountB);
        expect(device.savedAccount, accountB);
        await device.launch();
        expect(device.controller.state.user?.id, accountB);
      },
    );
  }

  test('a deleted account whose local sign-out failed is not restored by the '
      'next launch', () async {
    device.failing.add(verifierKey);
    // What the account repository does after a confirmed deletion.
    await expectLater(
      device.auth.signOut(scope: SignOutScope.local),
      throwsA(isA<PlatformException>()),
    );

    device.controller.accountDeleted();
    await pumpEventQueue();

    device.expectSignedOut();
    expect(device.savedAccount, isNull);
  });

  group('a sign-out the device storage holds up', () {
    const steps = {
      'removing the verifier': (verifierKey, false),
      'removing the saved session': (sessionKey, true),
      'opening the saved session': ('getAll', true),
    };
    for (final MapEntry(key: step, value: (held, verifierFails))
        in steps.entries) {
      test('closes protected routes while $step', () async {
        if (verifierFails) device.failing.add(verifierKey);
        // Without its in-process cache the storage is read again.
        if (held == 'getAll') SharedPreferences.resetStatic();
        final gate = device.hold[held] = Completer<void>();

        final signOut = device.controller.signOut();
        await pumpEventQueue();

        expect(device.auth.currentUser, isNull);
        device.expectSignedOut();
        gate.complete();
        await signOut;
        await pumpEventQueue();
        device.expectSignedOut();
        expect(device.savedAccount, isNull);
      });
    }

    for (final refused in [false, true]) {
      test('does not disturb a sign-in that is '
          '${refused ? 'refused' : 'accepted'} afterwards', () async {
        final verifier = device.hold[verifierKey] = Completer<void>();
        final signOut = device.controller.signOut();
        await pumpEventQueue();
        final answer = device.holdSignIn = Completer<void>();
        device.refuseSignIn = refused;
        final signIn = device.controller.signIn(
          email: 'b@example.test',
          password: 'long-enough',
        );
        await pumpEventQueue();

        // The late signedOut event of the first account.
        verifier.complete();
        await signOut;
        await pumpEventQueue();
        expect(device.controller.state.isSubmitting, isTrue);
        answer.complete();
        await signIn;
        await pumpEventQueue();

        final state = device.controller.state;
        expect(
          (state.status, state.user?.id, state.errorMessage),
          refused
              ? (
                  AuthenticationStatus.signedOut,
                  null,
                  'Check your email address and password, then try again.',
                )
              : (AuthenticationStatus.authenticated, accountB, null),
        );
        expect(device.savedAccount, refused ? isNull : accountB);
      });
    }
  });

  group('device storage that does not answer', () {
    setUp(() async {
      device.timeLimit = const Duration(milliseconds: 50);
      await device.launch();
      expect(device.controller.state.user?.id, accountA);
    });

    for (final (step, held) in [
      ('opening', 'getAll'),
      ('removing', sessionKey),
    ]) {
      test('while $step the saved session is reported, and a retry works '
          'once it answers', () async {
        device.failing.add(verifierKey);
        if (held == 'getAll') SharedPreferences.resetStatic();
        final gate = device.hold[held] = Completer<void>();

        unawaited(device.controller.signOut());
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(device.savedAccount, accountA);
        expect(device.controller.savedSessionRemains, isTrue);
        expect(device.controller.isClearingSavedSession, isFalse);

        gate.complete();
        await device.controller.clearSavedSession();
        expect(device.controller.savedSessionRemains, isFalse);
        expect(device.savedAccount, isNull);
      });

      test('while $step, an answer after the time limit leaves an account '
          'that signed in since alone', () async {
        device.failing.add(verifierKey);
        if (held == 'getAll') SharedPreferences.resetStatic();
        final gate = device.hold[held] = Completer<void>();
        unawaited(device.controller.signOut());
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(device.controller.savedSessionRemains, isTrue);

        await device.signIn('b@example.test');
        gate.complete();
        await Future<void>.delayed(const Duration(milliseconds: 100));

        expect(device.savedAccount, accountB);
        await device.launch();
        expect(device.controller.state.user?.id, accountB);
      });
    }
  });

  test('an account that signs in while the saved session is being opened for '
      'removal is kept', () async {
    device.failing.add(verifierKey);
    SharedPreferences.resetStatic();
    final opening = device.hold['getAll'] = Completer<void>();
    final signOut = device.controller.signOut();
    await pumpEventQueue();
    await device.auth.signInWithPassword(
      email: 'b@example.test',
      password: 'long-enough',
    );
    await pumpEventQueue();

    opening.complete();
    await signOut;
    await pumpEventQueue();

    expect(device.savedAccount, accountB);
    await device.launch();
    expect(device.controller.state.user?.id, accountB);
  });

  test('a first sign-out that finishes late does not withdraw the report of '
      'a second one', () async {
    final logout = device.holdLogout = Completer<void>();
    final first = device.controller.signOut();
    await pumpEventQueue();
    await device.signIn('b@example.test');
    device.failing.add(sessionKey);
    await device.controller.signOut();
    await pumpEventQueue();
    expect(device.controller.savedSessionRemains, isTrue);

    logout.complete();
    await first;
    await pumpEventQueue();

    expect(device.savedAccount, accountB);
    expect(device.controller.savedSessionRemains, isTrue);
  });

  group('a sign-out the controller did not start', () {
    test('after a confirmed deletion, a saved session that cannot be removed '
        'is reported', () async {
      device.failing.add(sessionKey);

      await SupabaseAccountRepository(Supabase.instance.client).deleteAccount(
        'long-enough',
        accountId: accountA,
        onDeletionConfirmed: () async {},
      );
      await pumpEventQueue();

      device.expectSignedOut();
      expect(device.savedAccount, accountA);
      expect(device.controller.savedSessionRemains, isTrue);
      device.failing.clear();
      await device.controller.clearSavedSession();
      await device.launch();
      device.expectSignedOut();
    });

    test('a report about an earlier account is withdrawn once nothing is '
        'saved', () async {
      device.failing.add(sessionKey);
      await device.controller.signOut();
      await pumpEventQueue();
      device.failing.clear();
      await device.signIn('b@example.test');
      expect(device.controller.savedSessionRemains, isTrue);

      await device.auth.signOut();
      await pumpEventQueue();

      device.expectSignedOut();
      expect(device.savedAccount, isNull);
      expect(device.controller.savedSessionRemains, isFalse);
    });
  });
}

/// Restores a session of [accountB] in the first event after [initialize].
class _SignInAfterInitialize extends EmptyLocalStorage {
  _SignInAfterInitialize(this.auth);
  final GoTrueClient auth;

  /// The account the SDK held at each removal.
  final heldAtRemoval = <String?>[];

  @override
  Future<void> initialize() async {
    Timer.run(() => auth.setInitialSession(sessionJson(accountB)));
  }

  @override
  Future<void> removePersistedSession() async =>
      heldAtRemoval.add(auth.currentUser?.id);
}
