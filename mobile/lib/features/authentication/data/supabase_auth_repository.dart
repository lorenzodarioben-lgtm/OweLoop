import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../../core/authentication/auth_redirects.dart';
import '../domain/auth_models.dart';
import 'auth_repository.dart';

class SupabaseAuthRepository implements AuthRepository {
  /// `savedSession` opens the storage the SDK saves the client's session in;
  /// omit it for a client that saves none. `timeLimit` bounds its removal.
  SupabaseAuthRepository(
    this._client, {
    this._savedSession,
    this._timeLimit = const Duration(seconds: 10),
  });

  /// For the client of [Supabase.initialize] with its default local storage,
  /// whose key supabase_flutter 2.16.0 builds this way (supabase.dart).
  SupabaseAuthRepository.withDefaultStorage(
    SupabaseClient client, {
    Duration timeLimit = const Duration(seconds: 10),
  }) : this(
         client,
         savedSession: () => _CheckedSessionStorage(
           persistSessionKey:
               'sb-${Uri.parse(client.rest.url).host.split('.').first}'
               '-auth-token',
         ),
         timeLimit: timeLimit,
       );

  final SupabaseClient _client;
  final LocalStorage Function()? _savedSession;
  final Duration _timeLimit;

  @override
  Stream<AuthSessionEvent> get authEvents {
    // An event is delivered after it is emitted. One that carries a session
    // although none is held by then, such as a refresh queued when a sign-out
    // starts, would bring the signed-out account's state back.
    final events = _client.auth.onAuthStateChange.where(
      (state) => state.session == null || _client.auth.currentSession != null,
    );
    return events.map((state) {
      final user = state.session?.user ?? _client.auth.currentUser;

      return AuthSessionEvent(
        type: _eventTypeFor(state.event.name),
        user: user == null ? null : _toAuthenticatedUser(user),
      );
    });
  }

  @override
  Future<AuthenticatedUser?> restoreSession() async {
    final user = _client.auth.currentUser;
    return user == null ? null : _toAuthenticatedUser(user);
  }

  @override
  Future<AuthenticatedUser> signIn({
    required String email,
    required String password,
  }) async {
    final response = await _client.auth.signInWithPassword(
      email: email,
      password: password,
    );
    final user = response.user;

    if (user == null) {
      throw const AuthenticationServiceException(
        'Authentication did not return a user.',
      );
    }

    return _toAuthenticatedUser(user);
  }

  @override
  Future<SignUpResult> signUp({
    required String email,
    required String password,
  }) async {
    final response = await _client.auth.signUp(
      email: email,
      password: password,
      emailRedirectTo: AuthRedirects.callback.toString(),
    );
    final user = response.user;

    if (user == null) {
      throw const AuthenticationServiceException(
        'Account creation did not return a user.',
      );
    }

    if (response.session == null) {
      return SignUpResult.verificationRequired(email: email);
    }

    return SignUpResult.authenticated(user: _toAuthenticatedUser(user));
  }

  @override
  Future<void> resendVerification({required String email}) async {
    await _client.auth.resend(
      email: email,
      type: OtpType.signup,
      emailRedirectTo: AuthRedirects.callback.toString(),
    );
  }

  @override
  Future<void> requestPasswordRecovery({required String email}) {
    return _client.auth.resetPasswordForEmail(
      email,
      redirectTo: AuthRedirects.callback.toString(),
    );
  }

  @override
  Future<void> updatePassword({required String password}) async {
    await _client.auth.updateUser(UserAttributes(password: password));
  }

  @override
  Future<void> signOut() => _client.auth.signOut();

  /// supabase_flutter removes the saved session only on a signedOut event,
  /// which gotrue does not emit if removing the PKCE verifier throws (gotrue
  /// 2.26.0 gotrue_client.dart:979-1011), and it only logs a failed removal
  /// (supabase_flutter 2.16.0 supabase_auth.dart, `_onAuthStateChange`).
  @override
  Future<void> clearSavedSession() async {
    final savedSession = _savedSession;
    if (savedSession == null) return;
    // Lets the SDK start saving for events already queued, so that the
    // removal below comes after it.
    await Future<void>.delayed(Duration.zero);
    try {
      await _removeSavedSession(savedSession()).timeout(_timeLimit);
    } catch (_) {
      if (_client.auth.currentSession != null) return;
      throw const SavedSessionNotClearedException();
    }
  }

  /// Can finish after the time limit. No await separates the check from the
  /// removal, so a later sign-in saves its session after the removal was sent,
  /// and the device answers the two in that order.
  Future<void> _removeSavedSession(LocalStorage storage) async {
    await storage.initialize();
    if (_client.auth.currentSession != null) return;
    await storage.removePersistedSession();
  }

  AuthSessionEventType _eventTypeFor(String eventName) {
    return switch (eventName) {
      'signedOut' => AuthSessionEventType.signedOut,
      'passwordRecovery' => AuthSessionEventType.passwordRecovery,
      'tokenRefreshed' => AuthSessionEventType.tokenRefreshed,
      'userUpdated' => AuthSessionEventType.userUpdated,
      _ => AuthSessionEventType.signedIn,
    };
  }

  AuthenticatedUser _toAuthenticatedUser(User user) {
    return AuthenticatedUser(id: user.id, email: user.email ?? '');
  }
}

/// The SDK's default storage, with a removal that throws when the device did
/// not write it. [SharedPreferencesLocalStorage] ignores that answer. Reading
/// the key back would not show it: the plugin drops the key from its own cache
/// before it asks the device.
class _CheckedSessionStorage extends SharedPreferencesLocalStorage {
  _CheckedSessionStorage({required super.persistSessionKey});

  /// The process-wide instance the SDK's storage uses too.
  late final SharedPreferences _preferences;

  @override
  Future<void> initialize() async {
    await super.initialize();
    // On the web the SDK's storage does not use the plugin.
    if (!kIsWeb) _preferences = await SharedPreferences.getInstance();
  }

  @override
  Future<void> removePersistedSession() async {
    if (kIsWeb) return super.removePersistedSession();
    if (!await _preferences.remove(persistSessionKey)) {
      throw StateError('The saved session was not removed.');
    }
  }
}

class AuthenticationServiceException implements Exception {
  const AuthenticationServiceException(this.message);

  final String message;

  @override
  String toString() => message;
}
