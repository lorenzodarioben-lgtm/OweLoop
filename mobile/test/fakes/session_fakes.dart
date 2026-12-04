import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';

import 'authentication_fakes.dart';

/// Account B in session-change regressions; [testUser] is account A.
const otherUser = AuthenticatedUser(
  id: '22222222-2222-2222-2222-222222222222',
  email: 'other@example.test',
);

enum SessionChange { signOut, switchAccount, switchAndReturn }

/// Drives the auth event stream with a profile matching whoever signs in.
class Session {
  AuthenticatedUser user = testUser;
  final auth = FakeAuthRepository(restoredUser: testUser);

  /// Sign-ins whose profile load has not started, oldest first, so queued
  /// events each load the profile of the account they sign in.
  final _signIns = <AuthenticatedUser>[];
  late final profiles = FakeProfileRepository()
    ..loadHandler = () async {
      if (_signIns.isNotEmpty) user = _signIns.removeAt(0);
      return AppProfile(
        id: user.id,
        displayName: user.id == testUser.id ? 'Taylor' : 'Other',
        onboardingCompletedAt: DateTime.utc(2026, 7, 28),
      );
    };

  void _emitSignIn(AuthenticatedUser next) {
    _signIns.add(next);
    auth.emit(
      AuthSessionEvent(type: AuthSessionEventType.signedIn, user: next),
    );
  }

  Future<void> _settle(WidgetTester tester, bool frame) =>
      frame ? tester.pumpAndSettle() : tester.idle();

  Future<void> _signIn(
    WidgetTester tester,
    AuthenticatedUser next,
    bool frame,
  ) async {
    _emitSignIn(next);
    await _settle(tester, frame);
  }

  /// Queues the auth event(s) for [change] without running microtasks or
  /// pumping, so the caller decides exactly where in its turn they land.
  void emitNow(SessionChange change) {
    if (change == SessionChange.signOut) {
      auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      return;
    }
    _emitSignIn(otherUser);
    if (change == SessionChange.switchAndReturn) _emitSignIn(testUser);
  }

  /// Returns the account signed in afterwards, or null when signed out.
  ///
  /// With [frame] false the auth controller reaches its new state (microtasks
  /// and zero timers run) but no frame is pumped, so widgets on screen before
  /// the change are still mounted. A tap in that window models a pointer
  /// event delivered before the next frame.
  Future<String?> change(
    WidgetTester tester,
    SessionChange change, {
    bool frame = true,
  }) async {
    if (change == SessionChange.signOut) {
      auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
      await _settle(tester, frame);
      return null;
    }
    await _signIn(tester, otherUser, frame);
    if (change == SessionChange.switchAndReturn) {
      await _signIn(tester, testUser, frame);
    }
    return change == SessionChange.switchAccount ? otherUser.id : testUser.id;
  }
}
