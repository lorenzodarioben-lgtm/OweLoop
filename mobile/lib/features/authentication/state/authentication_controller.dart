import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/auth_repository.dart';
import '../data/profile_repository.dart';
import '../domain/auth_models.dart';
import '../errors/auth_error_mapper.dart';
import 'authentication_state.dart';

class AuthenticationController extends ChangeNotifier {
  AuthenticationController({
    required this.authRepository,
    required this.profileRepository,
  });

  final AuthRepository authRepository;
  final ProfileRepository profileRepository;

  AuthenticationState _state = const AuthenticationState.loading();
  StreamSubscription<AuthSessionEvent>? _authSubscription;
  bool _hasStarted = false;
  bool _isDisposed = false;
  int _generation = 0;
  Object? _authenticatedSession;
  bool _savedSessionRemains = false;
  bool _isClearingSavedSession = false;
  int _savedSessionClears = 0;

  bool _current(int generation) => !_isDisposed && generation == _generation;

  AuthenticationState get state => _state;
  Object? get authenticatedSession => _authenticatedSession;

  /// Whether the latest attempt to remove the session saved on this device
  /// failed, so the next launch may sign that account in again. An attempt
  /// made while a session is held removes nothing and does not count as
  /// failed. Kept apart from [state], which signed-out screens replace.
  bool get savedSessionRemains => _savedSessionRemains;
  bool get isClearingSavedSession => _isClearingSavedSession;

  bool isCurrentSession(Object? session) =>
      !_isDisposed &&
      session != null &&
      identical(session, _authenticatedSession);

  Future<void> initialize() async {
    if (_hasStarted) {
      return;
    }

    _hasStarted = true;
    final generation = _generation;
    _authSubscription = authRepository.authEvents.listen(
      (event) => unawaited(_handleAuthEvent(event)),
      onError: (Object error, StackTrace stackTrace) =>
          unawaited(_handleAuthStreamError(error)),
    );

    try {
      final user = await authRepository.restoreSession();
      if (!_current(generation)) return;
      if (user == null) {
        _setState(const AuthenticationState.signedOut());
        return;
      }
      if (_state.status == AuthenticationStatus.passwordRecovery) {
        return;
      }

      await _loadProfileFor(user);
    } catch (error) {
      if (!_current(generation)) return;
      _setState(
        AuthenticationState.signedOut(
          errorMessage: AuthErrorMapper.messageFor(error),
        ),
      );
    }
  }

  Future<void> signIn({required String email, required String password}) async {
    if (_state.isSubmitting) {
      return;
    }

    final generation = ++_generation;
    _setState(
      const AuthenticationState.signedOut().copyWith(isSubmitting: true),
    );

    try {
      final user = await authRepository.signIn(
        email: email,
        password: password,
      );
      if (!_current(generation)) return;
      await _loadProfileFor(user);
    } catch (error) {
      if (!_current(generation)) return;
      _setState(
        AuthenticationState.signedOut(
          errorMessage: AuthErrorMapper.messageFor(error),
        ),
      );
    }
  }

  Future<void> signUp({required String email, required String password}) async {
    if (_state.isSubmitting) {
      return;
    }

    final generation = ++_generation;
    _setState(
      const AuthenticationState.signedOut().copyWith(isSubmitting: true),
    );

    try {
      final result = await authRepository.signUp(
        email: email,
        password: password,
      );
      if (!_current(generation)) return;

      if (result.disposition == SignUpDisposition.verificationRequired) {
        _setState(AuthenticationState.verificationPending(email: result.email));
        return;
      }

      final user = result.user;
      if (user == null) {
        throw StateError('The authenticated sign-up result has no user.');
      }

      await _loadProfileFor(user);
    } catch (error) {
      if (!_current(generation)) return;
      _setState(
        AuthenticationState.signedOut(
          errorMessage: AuthErrorMapper.messageFor(error),
        ),
      );
    }
  }

  Future<void> completeProfile({required String displayName}) async {
    if (_state.isSubmitting) {
      return;
    }

    final user = _state.user;
    if (user == null) {
      _setState(const AuthenticationState.signedOut());
      return;
    }
    // complete_profile overwrites the display name and the onboarding time,
    // so it runs only from a loaded profile: setup, or the account rename.
    // A profile that failed to load must never reach it.
    if (_state.status != AuthenticationStatus.profileSetup &&
        _state.status != AuthenticationStatus.authenticated) {
      return;
    }

    final generation = _generation;
    final previousStatus = _state.status;
    _setState(
      AuthenticationState(
        status: previousStatus,
        user: user,
        profile: _state.profile,
        isSubmitting: true,
      ),
    );

    try {
      final profile = await profileRepository.completeProfile(
        displayName: displayName,
      );
      if (!_current(generation)) return;
      _setState(
        AuthenticationState(
          status: AuthenticationStatus.authenticated,
          user: user,
          profile: profile,
        ),
      );
    } catch (error) {
      if (!_current(generation)) return;
      _setState(
        AuthenticationState(
          status: previousStatus,
          user: user,
          profile: _state.profile,
          errorMessage: AuthErrorMapper.messageFor(error),
        ),
      );
    }
  }

  Future<void> resendVerification() async {
    if (_state.isSubmitting ||
        _state.status != AuthenticationStatus.verificationPending) {
      return;
    }
    final email = _state.pendingEmail;
    if (email == null || email.isEmpty) {
      _setState(const AuthenticationState.signedOut());
      return;
    }

    final generation = _generation;
    _setState(_state.copyWith(isSubmitting: true, clearErrorMessage: true));
    try {
      await authRepository.resendVerification(email: email);
      if (!_current(generation)) return;
      _setState(
        _state.copyWith(
          isSubmitting: false,
          noticeMessage:
              'If confirmation is still needed, a new verification email will arrive shortly.',
          clearErrorMessage: true,
        ),
      );
    } catch (error) {
      if (!_current(generation)) return;
      _setState(
        _state.copyWith(
          isSubmitting: false,
          errorMessage: AuthErrorMapper.messageFor(error),
          clearNoticeMessage: true,
        ),
      );
    }
  }

  Future<void> requestPasswordRecovery({required String email}) async {
    if (_state.isSubmitting) {
      return;
    }

    final generation = ++_generation;
    _setState(
      const AuthenticationState.signedOut().copyWith(isSubmitting: true),
    );
    try {
      await authRepository.requestPasswordRecovery(email: email);
      if (!_current(generation)) return;
      _setState(_passwordRecoveryRequestSentState);
    } catch (error) {
      if (!_current(generation)) return;
      final message = AuthErrorMapper.messageFor(error);
      if (message == _networkErrorMessage) {
        _setState(AuthenticationState.signedOut(errorMessage: message));
        return;
      }
      _setState(_passwordRecoveryRequestSentState);
    }
  }

  Future<void> updatePassword({required String password}) async {
    if (_state.isSubmitting ||
        _state.status != AuthenticationStatus.passwordRecovery) {
      return;
    }
    final user = _state.user;
    if (user == null) {
      _setState(const AuthenticationState.signedOut());
      return;
    }

    final generation = _generation;
    _setState(_state.copyWith(isSubmitting: true, clearErrorMessage: true));
    try {
      await authRepository.updatePassword(password: password);
      if (!_current(generation)) return;
      await _loadProfileFor(user);
    } catch (error) {
      if (!_current(generation)) return;
      _setState(
        _state.copyWith(
          isSubmitting: false,
          errorMessage: AuthErrorMapper.messageFor(error),
        ),
      );
    }
  }

  Future<void> signOut() async {
    final previousState = _state;
    final generation = ++_generation;
    _setState(previousState.copyWith(isSubmitting: true));

    final signOut = authRepository.signOut()..ignore();
    // gotrue removes its session before its first await, and only then waits
    // for the device storage and the network (gotrue 2.26.0
    // gotrue_client.dart:979-1011). What they answer cannot bring the account
    // back, so wait for them only while the session is still held.
    if (await _sdkUser() != null) {
      try {
        await signOut;
      } catch (error) {
        final remaining = await _sdkUser();
        if (!_current(generation)) return;
        if (remaining != null && remaining.id == previousState.user?.id) {
          _setState(
            previousState.copyWith(
              errorMessage: AuthErrorMapper.messageFor(error),
              isSubmitting: false,
            ),
          );
          return;
        }
      }
    }
    unawaited(_clearSavedSession());
    if (_current(generation)) _setState(const AuthenticationState.signedOut());
  }

  /// Tries again to remove the session a failed sign-out left on the device.
  Future<void> clearSavedSession() async {
    if (!_isClearingSavedSession) await _clearSavedSession();
  }

  /// Attempts can overlap; only the latest one reports, because an earlier
  /// one can finish later with an answer that is out of date.
  Future<void> _clearSavedSession() async {
    final attempt = ++_savedSessionClears;
    _isClearingSavedSession = true;
    if (_savedSessionRemains) _notify();
    var remains = false;
    try {
      await authRepository.clearSavedSession();
    } catch (_) {
      remains = true;
    }
    if (attempt != _savedSessionClears) return;
    _isClearingSavedSession = false;
    final wasShown = _savedSessionRemains;
    _savedSessionRemains = remains;
    if (wasShown || remains) _notify();
  }

  /// Loads the profile again after [AuthenticationStatus.profileUnavailable],
  /// but only for the account the SDK still holds; otherwise signs out.
  Future<void> retryProfileLoad() async {
    if (_state.isSubmitting ||
        _state.status != AuthenticationStatus.profileUnavailable) {
      return;
    }
    final shown = _state.user;
    final generation = _generation;
    _setState(_state.copyWith(isSubmitting: true));

    final current = await _sdkUser();
    if (!_current(generation)) return;
    if (current == null || shown == null || current.id != shown.id) {
      _generation += 1;
      _setState(const AuthenticationState.signedOut());
      return;
    }
    await _loadProfileFor(current);
  }

  void dismissVerificationMessage() {
    _generation += 1;
    _setState(const AuthenticationState.signedOut());
  }

  /// Shows the deleted account as signed out. The local sign-out that
  /// followed the deletion may have failed, so its saved session is removed.
  void accountDeleted() {
    _generation += 1;
    _setState(const AuthenticationState.signedOut());
    unawaited(_clearSavedSession());
  }

  /// [accountDeleted], but only while [accountId] is the account shown.
  void deletedAccountSignedOut(String accountId) {
    if (_state.user?.id == accountId) accountDeleted();
  }

  Future<void> _handleAuthEvent(AuthSessionEvent event) async {
    switch (event.type) {
      case AuthSessionEventType.signedOut:
        // A signedOut event that carries a user was delivered while the auth
        // source held a session again (a sign-in finished before the late
        // event). That session's own event sets the state, so this one
        // must neither sign out nor bump the generation and cancel its load.
        if (event.user != null) return;
        // supabase_flutter only logs a failed removal of its own.
        unawaited(_clearSavedSession());
        // Already signed out: a late event, as when the device storage held
        // up the sign-out, must not cancel a sign-in that has begun since.
        if (_state.user == null &&
            _state.status != AuthenticationStatus.loading) {
          return;
        }
        _generation += 1;
        _setState(const AuthenticationState.signedOut());
      case AuthSessionEventType.passwordRecovery:
        _generation += 1;
        final user = event.user;
        if (user == null) {
          _setState(
            const AuthenticationState.signedOut(
              errorMessage:
                  'This password reset link is invalid or expired. Request a new one.',
            ),
          );
          return;
        }
        _setState(AuthenticationState.passwordRecovery(user: user));
      case AuthSessionEventType.signedIn:
      case AuthSessionEventType.tokenRefreshed:
      case AuthSessionEventType.userUpdated:
        final user = event.user;
        if (_state.status == AuthenticationStatus.passwordRecovery &&
            user?.id == _state.user?.id) {
          return;
        }
        // A refresh for the account shown changes nothing, unless its profile
        // could not be loaded: a refresh means the network is back, so retry.
        if (event.type == AuthSessionEventType.tokenRefreshed &&
            user?.id == _state.user?.id &&
            _state.status != AuthenticationStatus.signedOut &&
            _state.status != AuthenticationStatus.profileUnavailable) {
          return;
        }
        if (user != null) {
          await _loadProfileFor(user);
        }
    }
  }

  static const _networkErrorMessage =
      'We could not reach OweLoop. Check your connection and try again.';
  static const _passwordRecoveryRequestSentState = AuthenticationState.signedOut(
    hasRequestedPasswordRecovery: true,
    noticeMessage:
        'If an account uses that email address, we sent password reset instructions.',
  );

  Future<void> _loadProfileFor(AuthenticatedUser user) async {
    final generation = ++_generation;
    _setState(
      AuthenticationState(status: AuthenticationStatus.loading, user: user),
    );

    try {
      final profile = await profileRepository.loadCurrentProfile();
      if (!_current(generation)) return;
      if (profile != null && profile.id != user.id) {
        throw const FormatException(
          'Profile identity did not match the session.',
        );
      }
      final status = profile?.hasCompletedOnboarding ?? false
          ? AuthenticationStatus.authenticated
          : AuthenticationStatus.profileSetup;

      _setState(
        AuthenticationState(status: status, user: user, profile: profile),
      );
    } catch (error) {
      if (!_current(generation)) return;
      // A failed load says nothing about onboarding. Setup is a loaded
      // profile with no completion time (ADR 0004), or a confirmed missing
      // row, so a failed load must not route to setup, whose Continue would
      // overwrite the name.
      _setState(
        AuthenticationState.profileUnavailable(
          user: user,
          errorMessage: AuthErrorMapper.messageFor(error),
        ),
      );
    }
  }

  /// An auth stream error does not by itself mean the SDK lost the session:
  /// a retryable refresh failure keeps it and only adds the error (gotrue
  /// 2.26.0 gotrue_client.dart:1533-1551), and so does a failed deep link
  /// (supabase_flutter 2.16.0 supabase_auth.dart:290-296, `_handleDeeplink`
  /// passes the AuthException to `notifyException`). So the error is checked
  /// against the session the SDK holds now. No session, or another account
  /// than the one shown, signs out. The account shown keeps its state,
  /// session object and generation, so session-bound work and in-flight
  /// loads survive; a stale link while signed in therefore shows nothing.
  Future<void> _handleAuthStreamError(Object error) async {
    final generation = _generation;
    final current = await _sdkUser();
    if (!_current(generation)) return;
    final shown = _state.user;
    if (current == null) {
      // With no session shown and none held, a sign-in, sign-up, recovery
      // request or verification resend in flight has nothing to lose and
      // decides the outcome itself.
      if (shown == null && _state.isSubmitting) return;
      _signOutAfterStreamError(error);
      return;
    }
    if (shown != null && current.id != shown.id) {
      _signOutAfterStreamError(error);
    }
  }

  void _signOutAfterStreamError(Object error) {
    _generation += 1;
    _setState(
      AuthenticationState.signedOut(
        errorMessage: AuthErrorMapper.messageFor(error),
      ),
    );
  }

  /// The user of the session the SDK holds now. A failure to read it counts
  /// as no session, so a caller that checks it fails closed.
  Future<AuthenticatedUser?> _sdkUser() async {
    try {
      return await authRepository.restoreSession();
    } catch (_) {
      return null;
    }
  }

  void _notify() {
    if (!_isDisposed) notifyListeners();
  }

  void _setState(AuthenticationState state) {
    if (_isDisposed) {
      return;
    }

    if (state.status != AuthenticationStatus.authenticated ||
        state.user == null) {
      _authenticatedSession = null;
    } else if (_authenticatedSession == null ||
        _state.user?.id != state.user?.id) {
      _authenticatedSession = Object();
    }
    _state = state;
    notifyListeners();
  }

  @override
  void dispose() {
    _generation += 1;
    _isDisposed = true;
    unawaited(_authSubscription?.cancel());
    super.dispose();
  }
}
