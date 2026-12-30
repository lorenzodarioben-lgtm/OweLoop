import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import 'package:supabase_flutter/supabase_flutter.dart'
    show AuthException, AuthRetryableFetchException;

import '../../fakes/authentication_fakes.dart';

// Auth stream errors in the auth lifecycle. Split from
// authentication_failure_paths_test.dart.
const _otherUser = AuthenticatedUser(
  id: '22222222-2222-2222-2222-222222222222',
  email: 'other@example.test',
);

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

  group('auth stream errors', () {
    // gotrue 2.26.0 keeps the session on a retryable refresh failure and only
    // adds a stream error (gotrue_client.dart:1533-1551). The controller
    // checks the session the SDK holds (restoredUser) when an error arrives.
    var loads = 0;

    setUp(() {
      loads = 0;
      authRepository.restoredUser = testUser;
      profileRepository.loadHandler = () async {
        loads++;
        return completedTestProfile;
      };
    });

    test('a retryable refresh failure keeps the authenticated state', () async {
      await controller.initialize();

      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, testUser.id);
      expect(controller.state.profile?.displayName, 'Taylor');
    });

    test('a retryable refresh failure keeps the session object, so '
        'session-bound dialogs and forms stay open', () async {
      await controller.initialize();
      final session = controller.authenticatedSession;
      expect(session, isNotNull);

      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();

      expect(controller.isCurrentSession(session), isTrue);
    });

    test('a retryable failure and the later refresh publish no state and '
        'load the profile once', () async {
      await controller.initialize();
      var notified = 0;
      controller.addListener(() => notified++);

      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();
      authRepository.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.tokenRefreshed,
          user: testUser,
        ),
      );
      await pumpEventQueue();

      expect(notified, 0);
      expect(loads, 1);
    });

    test('a non-auth stream error (gotrue catch-all, session kept) keeps the '
        'state', () async {
      await controller.initialize();

      authRepository.emitError(const FormatException('bad refresh body'));
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
    });

    test(
      'a transient error does not cancel a profile load in flight',
      () async {
        await controller.initialize();
        final pending = Completer<AppProfile?>();
        profileRepository.loadHandler = () => pending.future;
        authRepository.emit(
          const AuthSessionEvent(
            type: AuthSessionEventType.signedIn,
            user: testUser,
          ),
        );
        await pumpEventQueue();
        expect(controller.state.status, AuthenticationStatus.loading);

        authRepository.emitError(
          AuthRetryableFetchException(message: 'offline'),
        );
        await pumpEventQueue();
        pending.complete(completedTestProfile);
        await pumpEventQueue();

        expect(controller.state.status, AuthenticationStatus.authenticated);
        expect(controller.state.user?.id, testUser.id);
      },
    );

    test('an error after the SDK lost its session signs out with the mapped '
        'message', () async {
      await controller.initialize();
      final session = controller.authenticatedSession;

      authRepository.restoredUser = null;
      authRepository.emitError(
        const AuthException('Session expired.', code: 'session_expired'),
      );
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.isCurrentSession(session), isFalse);
      expect(
        controller.state.errorMessage,
        'Your session has expired. Please sign in again.',
      );
    });

    test('an error while the SDK holds another account than the one shown '
        'signs out', () async {
      await controller.initialize();
      final session = controller.authenticatedSession;

      authRepository.restoredUser = _otherUser;
      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.isCurrentSession(session), isFalse);
    });

    test('an error with no session held or shown does not cancel a sign-in '
        'in flight', () async {
      authRepository.restoredUser = null;
      await controller.initialize();
      authRepository
        ..signInUser = testUser
        ..signInGate = Completer<void>();
      final signIn = controller.signIn(
        email: testUser.email,
        password: 'long-enough',
      );
      expect(controller.state.isSubmitting, isTrue);

      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();
      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.isSubmitting, isTrue);
      expect(controller.state.errorMessage, isNull);

      authRepository.signInGate!.complete();
      await signIn;
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, testUser.id);
    });

    test('an error with no session held or shown and nothing in flight shows '
        'the mapped message', () async {
      authRepository.restoredUser = null;
      await controller.initialize();

      authRepository.emitError(
        const AuthException('Session expired.', code: 'session_expired'),
      );
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(
        controller.state.errorMessage,
        'Your session has expired. Please sign in again.',
      );
    });

    test('an error replayed to the controller at start-up, with the session '
        'kept, still restores the account', () async {
      // If supabase_flutter's start-up recovery fails offline before the app
      // listens, that error is the latest stream item and is replayed.
      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));

      await controller.initialize();
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, testUser.id);
    });

    test('an error when the SDK session cannot be read signs out', () async {
      await controller.initialize();
      final session = controller.authenticatedSession;
      expect(session, isNotNull);

      authRepository.restoreSessionHandler = () async =>
          throw StateError('secure storage unavailable');
      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.isCurrentSession(session), isFalse);
    });

    test('a failed deep link while signed in, with the session kept, keeps '
        'the state and publishes nothing', () async {
      // supabase_flutter 2.16.0 _handleDeeplink passes the AuthException from
      // getSessionFromUrl to notifyException (supabase_auth.dart:291-296).
      await controller.initialize();
      final session = controller.authenticatedSession;
      var notified = 0;
      controller.addListener(() => notified++);

      authRepository.emitError(
        const AuthException(
          'Email link is invalid or has expired',
          code: 'otp_expired',
        ),
      );
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.isCurrentSession(session), isTrue);
      expect(notified, 0);
    });
  });

  group('auth stream errors with work in flight or nothing shown yet', () {
    setUp(() {
      authRepository.restoredUser = testUser;
      profileRepository.currentProfile = completedTestProfile;
    });

    test('an error after the SDK lost its session signs out during a rename '
        'in flight, and the rename does not restore the account', () async {
      await controller.initialize();
      final pending = Completer<AppProfile>();
      profileRepository.completeHandler = () => pending.future;
      final rename = controller.completeProfile(displayName: 'Taylor');
      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.isSubmitting, isTrue);

      authRepository.restoredUser = null;
      authRepository.emitError(
        const AuthException('Session expired.', code: 'session_expired'),
      );
      await pumpEventQueue();
      pending.complete(completedTestProfile);
      await rename;
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.signedOut);
      expect(controller.state.user, isNull);
      expect(controller.authenticatedSession, isNull);
      expect(
        controller.state.errorMessage,
        'Your session has expired. Please sign in again.',
      );
    });

    test('an error while the SDK holds a new user object for the account '
        'shown keeps the state and the session object', () async {
      // SupabaseAuthRepository builds a new AuthenticatedUser on every read,
      // so the account is compared by id, never by identity.
      await controller.initialize();
      final session = controller.authenticatedSession;
      final sdkUser = AuthenticatedUser(id: testUser.id, email: testUser.email);
      expect(identical(sdkUser, controller.state.user), isFalse);
      authRepository.restoreSessionHandler = () async => sdkUser;

      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.isCurrentSession(session), isTrue);
    });

    test('an error with no session held or shown does not cancel a '
        'verification resend in flight', () async {
      authRepository
        ..restoredUser = null
        ..signUpResult = SignUpResult.verificationRequired(
          email: testUser.email,
        );
      await controller.initialize();
      await controller.signUp(email: testUser.email, password: 'long-enough');
      expect(controller.state.status, AuthenticationStatus.verificationPending);
      authRepository.resendVerificationGate = Completer<void>();
      final resend = controller.resendVerification();
      expect(controller.state.isSubmitting, isTrue);

      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      await pumpEventQueue();
      expect(controller.state.status, AuthenticationStatus.verificationPending);
      expect(controller.state.isSubmitting, isTrue);
      expect(controller.state.errorMessage, isNull);

      authRepository.resendVerificationGate!.complete();
      await resend;

      expect(controller.state.status, AuthenticationStatus.verificationPending);
      expect(controller.state.pendingEmail, testUser.email);
      expect(controller.state.noticeMessage, isNotNull);
    });

    test('an error replayed at start-up and checked before the restore '
        'returns does not cancel the restore', () async {
      // Nothing is shown yet and the SDK holds a session, so the restore in
      // flight decides the state.
      authRepository.emitError(AuthRetryableFetchException(message: 'offline'));
      final firstRead = Completer<void>();
      var reads = 0;
      authRepository.restoreSessionHandler = () async {
        if (reads++ == 0) await firstRead.future;
        return testUser;
      };

      final start = controller.initialize();
      await pumpEventQueue();
      expect(reads, 2);
      expect(controller.state.status, AuthenticationStatus.loading);
      expect(controller.state.errorMessage, isNull);
      firstRead.complete();
      await start;
      await pumpEventQueue();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, testUser.id);
    });
  });
}
