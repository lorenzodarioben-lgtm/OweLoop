import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/data/auth_repository.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import '../../fakes/authentication_fakes.dart';

void main() {
  Future<void> tick() => Future<void>.delayed(Duration.zero);
  test('sign-out invalidates a delayed restoration', () async {
    final pending = Completer<AuthenticatedUser?>();
    final auth = FakeAuthRepository()
      ..restoreSessionHandler = () => pending.future;
    final controller = AuthenticationController(
      authRepository: auth,
      profileRepository: FakeProfileRepository(
        currentProfile: completedTestProfile,
      ),
    );
    final initialization = controller.initialize();
    auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
    await tick();
    pending.complete(testUser);
    await initialization;
    expect(controller.state.status, AuthenticationStatus.signedOut);
    controller.dispose();
    await auth.dispose();
  });
  test('sign-out and disposal invalidate delayed profile completion', () async {
    for (final dispose in [false, true]) {
      final pending = Completer<AppProfile?>();
      final auth = FakeAuthRepository();
      final profiles = FakeProfileRepository()
        ..loadHandler = () => pending.future;
      final controller = AuthenticationController(
        authRepository: auth,
        profileRepository: profiles,
      );
      await controller.initialize();
      auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: testUser,
        ),
      );
      await tick();
      auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      await tick();
      if (dispose) controller.dispose();
      pending.complete(completedTestProfile);
      await tick();
      expect(controller.state.status, AuthenticationStatus.signedOut);
      if (!dispose) controller.dispose();
      await auth.dispose();
    }
  });
  test('account B wins even when account A profile arrives last', () async {
    final first = Completer<AppProfile?>();
    const other = AuthenticatedUser(
      id: 'other-user',
      email: 'other@example.test',
    );
    final otherProfile = AppProfile(
      id: other.id,
      displayName: 'Other',
      onboardingCompletedAt: DateTime.utc(2026),
    );
    var loads = 0;
    final profiles = FakeProfileRepository()
      ..loadHandler = () =>
          ++loads == 1 ? first.future : Future.value(otherProfile);
    final auth = FakeAuthRepository();
    final controller = AuthenticationController(
      authRepository: auth,
      profileRepository: profiles,
    );
    await controller.initialize();
    auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.signedIn,
        user: testUser,
      ),
    );
    await tick();
    auth.emit(
      const AuthSessionEvent(type: AuthSessionEventType.signedIn, user: other),
    );
    await tick();
    first.complete(completedTestProfile);
    await tick();
    expect(controller.state.user?.id, other.id);
    expect(controller.state.profile?.id, other.id);
    controller.dispose();
    await auth.dispose();
  });
  group('profile load failures and stream errors', () {
    const other = AuthenticatedUser(
      id: 'other-user',
      email: 'other@example.test',
    );
    final otherProfile = AppProfile(
      id: other.id,
      displayName: 'Other',
      onboardingCompletedAt: DateTime.utc(2026),
    );

    test(
      'account B wins when account A profile failure arrives last',
      () async {
        final first = Completer<AppProfile?>();
        var loads = 0;
        final profiles = FakeProfileRepository()
          ..loadHandler = () =>
              ++loads == 1 ? first.future : Future.value(otherProfile);
        final auth = FakeAuthRepository();
        final controller = AuthenticationController(
          authRepository: auth,
          profileRepository: profiles,
        );
        await controller.initialize();
        auth.emit(
          const AuthSessionEvent(
            type: AuthSessionEventType.signedIn,
            user: testUser,
          ),
        );
        await tick();
        auth.emit(
          const AuthSessionEvent(
            type: AuthSessionEventType.signedIn,
            user: other,
          ),
        );
        await tick();
        first.completeError(Exception('SocketException: Failed host lookup'));
        await tick();
        expect(controller.state.status, AuthenticationStatus.authenticated);
        expect(controller.state.user?.id, other.id);
        controller.dispose();
        await auth.dispose();
      },
    );

    test(
      'a sign-out during a retry session check discards the retry',
      () async {
        final auth = FakeAuthRepository(restoredUser: testUser);
        var loads = 0;
        final profiles = FakeProfileRepository()
          ..loadHandler = () async {
            loads++;
            if (loads == 1) throw Exception('SocketException: offline');
            return completedTestProfile;
          };
        final controller = AuthenticationController(
          authRepository: auth,
          profileRepository: profiles,
        );
        await controller.initialize();
        expect(
          controller.state.status,
          AuthenticationStatus.profileUnavailable,
        );
        final check = Completer<AuthenticatedUser?>();
        auth.restoreSessionHandler = () => check.future;

        final retry = controller.retryProfileLoad();
        auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
        await tick();
        check.complete(testUser);
        await retry;
        await tick();

        expect(controller.state.status, AuthenticationStatus.signedOut);
        expect(loads, 1);
        controller.dispose();
        await auth.dispose();
      },
    );

    test('a stale session check for a stream error does not sign out the '
        'account that signed in meanwhile', () async {
      final auth = FakeAuthRepository(restoredUser: testUser);
      final profiles = FakeProfileRepository()
        ..loadHandler = () async => auth.restoredUser?.id == other.id
            ? otherProfile
            : completedTestProfile;
      final controller = AuthenticationController(
        authRepository: auth,
        profileRepository: profiles,
      );
      await controller.initialize();
      final check = Completer<AuthenticatedUser?>();
      auth.restoreSessionHandler = () => check.future;

      auth.emitError(Exception('refresh failed'));
      await tick();
      auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: other,
        ),
      );
      await tick();
      expect(controller.state.user?.id, other.id);
      check.complete(null);
      await tick();

      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, other.id);
      controller.dispose();
      await auth.dispose();
    });
  });

  test(
    'refresh and user events preserve password recovery until explicit update',
    () async {
      final auth = FakeAuthRepository();
      final controller = AuthenticationController(
        authRepository: auth,
        profileRepository: FakeProfileRepository(
          currentProfile: completedTestProfile,
        ),
      );
      await controller.initialize();
      auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.passwordRecovery,
          user: testUser,
        ),
      );
      await tick();
      for (final event in [
        AuthSessionEventType.tokenRefreshed,
        AuthSessionEventType.userUpdated,
      ]) {
        auth.emit(AuthSessionEvent(type: event, user: testUser));
        await tick();
        expect(controller.state.status, AuthenticationStatus.passwordRecovery);
      }
      await controller.updatePassword(password: 'long-new-password');
      expect(controller.state.status, AuthenticationStatus.authenticated);
      controller.dispose();
      await auth.dispose();
    },
  );

  group('attempts to remove the saved session that overlap', () {
    // The first attempt is a retry after a failed one; the second comes from
    // a signedOut event. The device answers the second first.
    for (final firstFails in [false, true]) {
      test('the later one decides when the earlier one '
          '${firstFails ? 'fails' : 'succeeds'} afterwards', () async {
        const failure = SavedSessionNotClearedException();
        final auth = FakeAuthRepository()..savedSessionError = failure;
        final controller = AuthenticationController(
          authRepository: auth,
          profileRepository: FakeProfileRepository(),
        );
        await controller.initialize();
        await controller.clearSavedSession();
        expect(controller.savedSessionRemains, isTrue);

        final first = auth.clearSavedSessionGate = Completer<void>();
        final retry = controller.clearSavedSession();
        await tick();
        auth.savedSessionError = firstFails ? null : failure;
        auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
        await tick();
        auth.savedSessionError = firstFails ? failure : null;
        first.complete();
        await retry;
        await tick();

        expect(controller.savedSessionRemains, !firstFails);
        expect(controller.isClearingSavedSession, isFalse);
        controller.dispose();
        await auth.dispose();
      });
    }

    test('an earlier one that ends first leaves the later one shown as '
        'running', () async {
      final auth = FakeAuthRepository();
      final controller = AuthenticationController(
        authRepository: auth,
        profileRepository: FakeProfileRepository(),
      );
      await controller.initialize();
      final first = auth.clearSavedSessionGate = Completer<void>();
      final retry = controller.clearSavedSession();
      await tick();
      final second = auth.clearSavedSessionGate = Completer<void>();
      auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      await tick();

      first.complete();
      await retry;
      await tick();
      expect(controller.isClearingSavedSession, isTrue);

      second.complete();
      await tick();
      expect(controller.isClearingSavedSession, isFalse);
      controller.dispose();
      await auth.dispose();
    });

    test('a deleted account gets its own attempt while a retry is '
        'running', () async {
      final auth = FakeAuthRepository();
      final controller = AuthenticationController(
        authRepository: auth,
        profileRepository: FakeProfileRepository(),
      );
      await controller.initialize();
      final first = auth.clearSavedSessionGate = Completer<void>();
      final retry = controller.clearSavedSession();
      await tick();
      expect(auth.savedSessionClears, 1);

      controller.accountDeleted();
      await tick();

      expect(auth.savedSessionClears, 2);
      first.complete();
      await retry;
      controller.dispose();
      await auth.dispose();
    });
  });

  group('late signed-out event', () {
    // GoTrue's local sign-out clears its session, awaits storage, then emits
    // signedOut with whatever session is current by then. A sign-in that
    // completes during that await makes the repository deliver signedOut
    // carrying the new account's user, after that account's signedIn.
    const other = AuthenticatedUser(
      id: 'other-user',
      email: 'other@example.test',
    );
    final otherProfile = AppProfile(
      id: other.id,
      displayName: 'Other',
      onboardingCompletedAt: DateTime.utc(2026),
    );

    Future<
      ({
        AuthenticationController controller,
        FakeAuthRepository auth,
        FakeProfileRepository profiles,
      })
    >
    startAs(AuthenticatedUser user, AppProfile profile) async {
      final auth = FakeAuthRepository(restoredUser: user);
      final profiles = FakeProfileRepository(currentProfile: profile);
      final controller = AuthenticationController(
        authRepository: auth,
        profileRepository: profiles,
      );
      await controller.initialize();
      expect(controller.state.status, AuthenticationStatus.authenticated);
      expect(controller.state.user?.id, user.id);
      return (controller: controller, auth: auth, profiles: profiles);
    }

    test('does not sign out the account that signed in meanwhile', () async {
      final s = await startAs(testUser, completedTestProfile);
      s.profiles.currentProfile = otherProfile;
      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: other,
        ),
      );
      await tick();
      expect(s.controller.state.user?.id, other.id);
      final session = s.controller.authenticatedSession;

      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedOut,
          user: other,
        ),
      );
      await tick();

      expect(s.controller.state.status, AuthenticationStatus.authenticated);
      expect(s.controller.state.user?.id, other.id);
      expect(s.controller.state.profile?.id, other.id);
      expect(s.controller.isCurrentSession(session), isTrue);
      s.controller.dispose();
      await s.auth.dispose();
    });

    test('does not cancel the new account profile load', () async {
      final s = await startAs(testUser, completedTestProfile);
      final pending = Completer<AppProfile?>();
      s.profiles.loadHandler = () => pending.future;
      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: other,
        ),
      );
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.loading);

      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedOut,
          user: other,
        ),
      );
      await tick();
      pending.complete(otherProfile);
      await tick();

      expect(s.controller.state.status, AuthenticationStatus.authenticated);
      expect(s.controller.state.user?.id, other.id);
      s.controller.dispose();
      await s.auth.dispose();
    });

    test('a signed-out event without a current user still signs out', () async {
      final s = await startAs(testUser, completedTestProfile);
      final pending = Completer<AppProfile?>();
      s.profiles.loadHandler = () => pending.future;
      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: other,
        ),
      );
      await tick();

      s.auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.signedOut);
      expect(s.controller.state.user, isNull);
      expect(s.controller.authenticatedSession, isNull);

      pending.complete(otherProfile);
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.signedOut);
      s.controller.dispose();
      await s.auth.dispose();
    });

    test('sign-out then sign-in as the same account stays signed in', () async {
      final s = await startAs(testUser, completedTestProfile);
      s.auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.signedOut);

      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: testUser,
        ),
      );
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.authenticated);

      s.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedOut,
          user: testUser,
        ),
      );
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.authenticated);
      expect(s.controller.state.user?.id, testUser.id);

      s.auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      await tick();
      expect(s.controller.state.status, AuthenticationStatus.signedOut);
      s.controller.dispose();
      await s.auth.dispose();
    });
  });
}
