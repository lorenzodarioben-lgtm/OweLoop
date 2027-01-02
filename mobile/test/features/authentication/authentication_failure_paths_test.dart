import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthRetryableFetchException;

import '../../fakes/authentication_fakes.dart';

// Failure paths of the auth lifecycle: sign-out failures and profile load
// failures. Split from authentication_controller_test.dart; auth stream
// errors are in authentication_stream_errors_test.dart.
const _otherUser = AuthenticatedUser(
  id: '22222222-2222-2222-2222-222222222222',
  email: 'other@example.test',
);

// What PostgREST over package:http raises for an offline select.
final _offline = Exception(
  'ClientException with SocketException: Failed host lookup',
);

const _networkMessage =
    'We could not reach OweLoop. Check your connection and try again.';

void main() {
  late FakeAuthRepository authRepository;
  late FakeProfileRepository profileRepository;
  late AuthenticationController controller;

  setUp(() {
    authRepository = FakeAuthRepository();
    profileRepository = FakeProfileRepository();
    controller = AuthenticationController(
      authRepository: authRepository,
      profileRepository: profileRepository,
    );
  });

  tearDown(() async {
    controller.dispose();
    await authRepository.dispose();
  });

  group('sign-out failures', () {
    setUp(() {
      authRepository.restoredUser = testUser;
      profileRepository.currentProfile = completedTestProfile;
    });

    test('a network sign-out failure still ends the session the SDK '
        'removed', () async {
      await controller.initialize();
      authRepository.signOutError = AuthRetryableFetchException(
        message: 'offline',
      );

      await controller.signOut();
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.authenticatedSession, isNull);
    });

    test('a sign-out that fails after removing the session without an event '
        'signs out', () async {
      await controller.initialize();
      authRepository.signOutStorageError = StateError('storage unavailable');

      await controller.signOut();
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.authenticatedSession, isNull);
    });

    test('a sign-out that fails while the SDK still holds the account keeps '
        'it with the error', () async {
      // Not produced by gotrue 2.26.0's local sign-out, which always removes
      // the session first; this is the branch for an SDK that does not.
      await controller.initialize();
      final session = controller.authenticatedSession;
      authRepository
        ..signOutStorageError = StateError('network failure')
        ..restoreSessionHandler = () async => testUser;

      await controller.signOut();
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.isCurrentSession(session), isTrue);
      expect(controller.state.errorMessage, _networkMessage);
      expect(controller.state.isSubmitting, isFalse);
    });

    test('a sign-out that fails when the SDK session cannot be read signs '
        'out', () async {
      await controller.initialize();
      authRepository
        ..signOutStorageError = StateError('storage unavailable')
        ..restoreSessionHandler = () async =>
            throw StateError('secure storage unavailable');

      await controller.signOut();
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.authenticatedSession, isNull);
    });

    test('a sign-out that fails while the SDK holds another account signs '
        'out', () async {
      await controller.initialize();
      authRepository
        ..signOutStorageError = StateError('storage unavailable')
        ..restoreSessionHandler = () async => _otherUser;

      await controller.signOut();
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.authenticatedSession, isNull);
    });
  });

  group('a sign-out that fails after a sign-in replaced the session', () {
    // As above, for an SDK that still holds a session during the sign-out.
    for (final (name, user) in [
      ('the same account', testUser),
      ('another account', _otherUser),
    ]) {
      test('leaves $name, signed in since, as it is', () async {
        authRepository.restoredUser = testUser;
        profileRepository.loadHandler = () async => AppProfile(
          id: authRepository.restoredUser!.id,
          displayName: 'Member',
          onboardingCompletedAt: DateTime.utc(2026),
        );
        await controller.initialize();
        final gate = authRepository.signOutGate = Completer<void>();
        authRepository
          ..signOutStorageError = StateError('storage unavailable')
          ..restoreSessionHandler = () async => user;
        final signOut = controller.signOut();
        await pumpEventQueue();
        authRepository.emit(
          AuthSessionEvent(type: AuthSessionEventType.signedIn, user: user),
        );
        await pumpEventQueue();
        final session = controller.authenticatedSession;
        expect(session, isNotNull);

        gate.complete();
        await signOut;
        await pumpEventQueue();

        expect(controller.state.user?.id, user.id);
        expect(controller.state.errorMessage, isNull);
        expect(controller.isCurrentSession(session), isTrue);
      });
    }
  });

  test('a session check that answers late does not sign out an account that '
      'signed in since the sign-out started', () async {
    authRepository.restoredUser = testUser;
    profileRepository.loadHandler = () async => AppProfile(
      id: authRepository.restoredUser!.id,
      displayName: 'Member',
      onboardingCompletedAt: DateTime.utc(2026),
    );
    await controller.initialize();
    final check = Completer<AuthenticatedUser?>();
    authRepository.restoreSessionHandler = () => check.future;
    final signOut = controller.signOut();
    await pumpEventQueue();
    authRepository.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.signedIn,
        user: _otherUser,
      ),
    );
    await pumpEventQueue();

    check.complete(null);
    await signOut;
    await pumpEventQueue();

    expect(controller.state.status, AuthenticationStatus.authenticated);
    expect(controller.state.user?.id, _otherUser.id);
  });

  group('profile load failures', () {
    // Setup is a loaded profile with no completion time (ADR 0004), or a
    // confirmed missing row. A failed load is profileUnavailable.
    var loads = 0;

    setUp(() {
      loads = 0;
      authRepository.restoredUser = testUser;
      profileRepository.loadHandler = () async {
        loads++;
        final error = profileRepository.loadError;
        if (error != null) throw error;
        return profileRepository.currentProfile;
      };
    });

    test('an offline load is profileUnavailable with the user and the '
        'network message', () async {
      profileRepository.loadError = _offline;

      await controller.initialize();

      expect(controller.state.status, AuthenticationStatus.profileUnavailable);
      expect(controller.state.user?.id, testUser.id);
      expect(controller.state.profile, isNull);
      expect(controller.state.errorMessage, _networkMessage);
      expect(controller.authenticatedSession, isNull);
    });

    test(
      'a retryable auth failure during the load is profileUnavailable',
      () async {
        profileRepository.loadError = AuthRetryableFetchException(
          message: 'offline',
        );

        await controller.initialize();

        expect(
          controller.state.status,
          AuthenticationStatus.profileUnavailable,
        );
      },
    );

    test('a profile for another identity is profileUnavailable', () async {
      profileRepository.currentProfile = AppProfile(
        id: _otherUser.id,
        displayName: 'Other',
        onboardingCompletedAt: DateTime.utc(2026),
      );

      await controller.initialize();

      expect(controller.state.status, AuthenticationStatus.profileUnavailable);
      expect(controller.state.user?.id, testUser.id);
      expect(controller.state.profile, isNull);
    });

    test('CONTROL: a confirmed missing profile row is profileSetup', () async {
      profileRepository.currentProfile = null;

      await controller.initialize();

      expect(controller.state.status, AuthenticationStatus.profileSetup);
    });

    test(
      'completeProfile after a failed load never reaches the repository',
      () async {
        profileRepository
          ..loadError = _offline
          ..completedProfile = completedTestProfile;
        await controller.initialize();

        await controller.completeProfile(displayName: 'Overwritten');

        expect(profileRepository.completedDisplayName, isNull);
        expect(
          controller.state.status,
          AuthenticationStatus.profileUnavailable,
        );
      },
    );

    test('CONTROL: completeProfile from the authenticated state (rename) '
        'still reaches the repository', () async {
      profileRepository
        ..currentProfile = completedTestProfile
        ..completedProfile = completedTestProfile;
      await controller.initialize();

      await controller.completeProfile(displayName: 'Taylor');

      expect(profileRepository.completedDisplayName, 'Taylor');
      expect(controller.state.status, AuthenticationStatus.authenticated);
    });

    test(
      'retryProfileLoad loads the profile again for the same account',
      () async {
        profileRepository.loadError = _offline;
        await controller.initialize();
        profileRepository
          ..loadError = null
          ..currentProfile = completedTestProfile;

        await controller.retryProfileLoad();

        expect(controller.state.status, AuthenticationStatus.authenticated);
        expect(controller.state.profile?.displayName, 'Taylor');
        expect(loads, 2);
      },
    );

    test('retryProfileLoad signs out without loading when the SDK no longer '
        'holds a session', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();
      profileRepository
        ..loadError = null
        ..currentProfile = completedTestProfile;
      authRepository.restoredUser = null;

      await controller.retryProfileLoad();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(loads, 1);
    });

    test('retryProfileLoad signs out without loading when the SDK holds '
        'another account', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();
      profileRepository.loadError = null;
      authRepository.restoredUser = _otherUser;

      await controller.retryProfileLoad();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(loads, 1);
    });

    test('retryProfileLoad does nothing outside profileUnavailable', () async {
      profileRepository.currentProfile = completedTestProfile;
      await controller.initialize();

      await controller.retryProfileLoad();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(loads, 1);
    });

    test('a refresh for the same account retries a failed load', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();
      profileRepository
        ..loadError = null
        ..currentProfile = completedTestProfile;

      authRepository.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.tokenRefreshed,
          user: testUser,
        ),
      );
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(loads, 2);
    });

    test('CONTROL: sign-out from profileUnavailable signs out', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();

      await controller.signOut();
      await pumpEventQueue();

      expect(authRepository.didSignOut, isTrue);
      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
    });

    test('retryProfileLoad signs out without loading when the SDK session '
        'cannot be read', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();
      profileRepository
        ..loadError = null
        ..currentProfile = completedTestProfile;
      authRepository.restoreSessionHandler = () async =>
          throw StateError('secure storage unavailable');

      await controller.retryProfileLoad();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(loads, 1);
    });

    test('a second retryProfileLoad while one is in flight starts no second '
        'retry', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();
      profileRepository
        ..loadError = null
        ..currentProfile = completedTestProfile;
      final gate = Completer<void>();
      var reads = 0;
      authRepository.restoreSessionHandler = () async {
        reads++;
        await gate.future;
        return testUser;
      };

      final first = controller.retryProfileLoad();
      final second = controller.retryProfileLoad();
      gate.complete();
      await Future.wait([first, second]);
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(loads, 2);
      expect(reads, 1);
    });

    test('a refresh for another account while profileUnavailable loads that '
        'account, not the one shown', () async {
      profileRepository.loadError = _offline;
      await controller.initialize();
      profileRepository
        ..loadError = null
        ..currentProfile = AppProfile(
          id: _otherUser.id,
          displayName: 'Other',
          onboardingCompletedAt: DateTime.utc(2026),
        );

      authRepository.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.tokenRefreshed,
          user: _otherUser,
        ),
      );
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, _otherUser.id);
      expect(controller.state.profile?.displayName, 'Other');
      expect(loads, 2);
    });
  });
}
