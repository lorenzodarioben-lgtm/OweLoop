import 'dart:async';

import 'package:oweloop/features/authentication/data/auth_repository.dart';
import 'package:oweloop/features/authentication/data/profile_repository.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';

/// An [AuthRepository] that follows what `SupabaseAuthRepository` over
/// gotrue 2.26.0 does, in the same order (pinned by
/// `test/features/authentication/auth_sdk_contract_test.dart`):
///
/// * [restoredUser] is the session the SDK holds; [restoreSession] reads it.
/// * [signIn] and an immediate-session [signUp] store the user, then emit
///   `signedIn` before returning.
/// * [updatePassword] emits `userUpdated` for [restoredUser] on success.
/// * [signOut] removes the session first. It then emits `signedOut` and
///   throws [signOutError] if set (the network sign-out failed), or throws
///   [signOutStorageError] without emitting (PKCE storage removal failed),
///   or emits `signedOut` and records [didSignOut].
/// * [clearSavedSession] does nothing while a session is held, and otherwise
///   throws [savedSessionError] if set.
/// * [emit] stores the event's user as the session the SDK holds, as the
///   real event's user is that session's user when it is delivered.
/// * Events reach listeners asynchronously, and a new listener first gets
///   the latest event or error, also asynchronously, as `onAuthStateChange`
///   (a BehaviorSubject) replays it.
/// * [emitError] adds a stream error as gotrue's `notifyException` does. It
///   leaves [restoredUser] unchanged: a retryable refresh failure keeps the
///   session. To model a path that removed the session before notifying, set
///   [restoredUser] to null first, and emit `signedOut` when that path does.
///
/// A failed sign-in or sign-up stores nothing and emits nothing, as gotrue
/// stores a session only after the request succeeds.
///
/// Not modelled: the `initialSession` event a real client replays to the
/// first listener (tests emit what they need), automatic token refresh and
/// its retry timing, the PKCE and deep-link flows, an [updatePassword] with
/// no session (gotrue throws AuthSessionMissingException), a [signOutError]
/// that is a 401/403/404 (gotrue ignores it and the sign-out succeeds), and
/// the late `signedOut` that carries a newer session's user (tests emit it
/// explicitly).
class FakeAuthRepository implements AuthRepository {
  FakeAuthRepository({this.restoredUser, this.signInUser, this.signUpResult});

  AuthenticatedUser? restoredUser;
  AuthenticatedUser? signInUser;
  SignUpResult? signUpResult;
  Object? restoreError;
  Object? signInError;
  Object? signUpError;
  Object? resendVerificationError;
  Object? passwordRecoveryError;
  Object? updatePasswordError;
  Object? signOutError;
  Object? signOutStorageError;
  Object? savedSessionError;

  /// Calls of [clearSavedSession].
  int savedSessionClears = 0;

  /// Holds [clearSavedSession] at the device storage until completed.
  Completer<void>? clearSavedSessionGate;

  /// Holds [signOut] after it removed the session, at the PKCE storage, until
  /// completed.
  Completer<void>? signOutGate;
  Future<AuthenticatedUser?> Function()? restoreSessionHandler;

  /// Holds [signIn] at its network request until completed. The SDK stores
  /// nothing before the request succeeds.
  Completer<void>? signInGate;

  /// Holds [resendVerification] at its network request until completed.
  Completer<void>? resendVerificationGate;
  bool didSignOut = false;
  String? resentVerificationEmail;
  String? passwordRecoveryEmail;
  String? updatedPassword;

  final StreamController<AuthSessionEvent> _events =
      StreamController<AuthSessionEvent>.broadcast();

  /// The latest event or error, replayed to each new listener.
  ({AuthSessionEvent? event, Object? error})? _latest;

  @override
  Stream<AuthSessionEvent> get authEvents => Stream<AuthSessionEvent>.multi((
    listener,
  ) {
    final latest = _latest;
    if (latest != null) {
      final error = latest.error;
      // As rxdart's BehaviorSubject replay (forwarding_stream.dart:135-139),
      // addSync. Called inside onListen, the subscription is in a guarded
      // callback, so the replay is still queued and delivered after listen
      // returns, as with add.
      error == null
          ? listener.addSync(latest.event!)
          : listener.addErrorSync(error);
    }
    final subscription = _events.stream.listen(
      listener.addSync,
      onError: listener.addErrorSync,
      onDone: listener.closeSync,
    );
    listener
      ..onPause = subscription.pause
      ..onResume = subscription.resume
      ..onCancel = subscription.cancel;
  }, isBroadcast: true);

  @override
  Future<AuthenticatedUser?> restoreSession() async {
    if (restoreSessionHandler != null) {
      return restoreSessionHandler!();
    }
    if (restoreError != null) {
      throw restoreError!;
    }
    return restoredUser;
  }

  @override
  Future<AuthenticatedUser> signIn({
    required String email,
    required String password,
  }) async {
    await signInGate?.future;
    if (signInError != null) {
      throw signInError!;
    }
    final user =
        signInUser ??
        (throw StateError('No sign-in user was configured for this test.'));
    emit(AuthSessionEvent(type: AuthSessionEventType.signedIn, user: user));
    return user;
  }

  @override
  Future<SignUpResult> signUp({
    required String email,
    required String password,
  }) async {
    if (signUpError != null) {
      throw signUpError!;
    }
    final result =
        signUpResult ??
        (throw StateError('No sign-up result was configured for this test.'));
    if (result.user case final user?) {
      emit(AuthSessionEvent(type: AuthSessionEventType.signedIn, user: user));
    }
    return result;
  }

  @override
  Future<void> resendVerification({required String email}) async {
    resentVerificationEmail = email;
    await resendVerificationGate?.future;
    if (resendVerificationError != null) throw resendVerificationError!;
  }

  @override
  Future<void> requestPasswordRecovery({required String email}) async {
    passwordRecoveryEmail = email;
    if (passwordRecoveryError != null) throw passwordRecoveryError!;
  }

  @override
  Future<void> updatePassword({required String password}) async {
    updatedPassword = password;
    if (updatePasswordError != null) throw updatePasswordError!;
    emit(
      AuthSessionEvent(
        type: AuthSessionEventType.userUpdated,
        user: restoredUser,
      ),
    );
  }

  @override
  Future<void> signOut() async {
    restoredUser = null;
    await signOutGate?.future;
    if (signOutStorageError != null) {
      throw signOutStorageError!;
    }
    emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
    if (signOutError != null) {
      throw signOutError!;
    }
    didSignOut = true;
  }

  @override
  Future<void> clearSavedSession() async {
    savedSessionClears++;
    final gate = clearSavedSessionGate;
    clearSavedSessionGate = null;
    await gate?.future;
    if (restoredUser == null && savedSessionError != null) {
      throw savedSessionError!;
    }
  }

  void emit(AuthSessionEvent event) {
    restoredUser = event.user;
    _latest = (event: event, error: null);
    _events.add(event);
  }

  void emitError(Object error) {
    _latest = (event: null, error: error);
    _events.addError(error);
  }

  Future<void> dispose() => _events.close();
}

class FakeProfileRepository implements ProfileRepository {
  FakeProfileRepository({this.currentProfile, this.completedProfile});

  AppProfile? currentProfile;
  AppProfile? completedProfile;
  Object? loadError;
  Object? completeError;
  Future<AppProfile?> Function()? loadHandler;
  Future<AppProfile> Function()? completeHandler;
  String? completedDisplayName;

  @override
  Future<AppProfile?> loadCurrentProfile() async {
    if (loadHandler != null) return loadHandler!();
    if (loadError != null) {
      throw loadError!;
    }
    return currentProfile;
  }

  @override
  Future<AppProfile> completeProfile({required String displayName}) async {
    if (completeHandler != null) return completeHandler!();
    completedDisplayName = displayName;
    if (completeError != null) {
      throw completeError!;
    }
    return completedProfile ??
        (throw StateError(
          'No completed profile was configured for this test.',
        ));
  }
}

const testUser = AuthenticatedUser(
  id: '11111111-1111-1111-1111-111111111111',
  email: 'member@example.test',
);

final incompleteTestProfile = AppProfile(
  id: testUser.id,
  displayName: 'Member',
  onboardingCompletedAt: null,
);

final completedTestProfile = AppProfile(
  id: testUser.id,
  displayName: 'Taylor',
  onboardingCompletedAt: DateTime.utc(2026, 7, 28),
);
