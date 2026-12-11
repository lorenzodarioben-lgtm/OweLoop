import 'dart:async';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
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
