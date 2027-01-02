import '../domain/auth_models.dart';

abstract interface class AuthRepository {
  Future<AuthenticatedUser?> restoreSession();

  Stream<AuthSessionEvent> get authEvents;

  Future<AuthenticatedUser> signIn({
    required String email,
    required String password,
  });

  Future<SignUpResult> signUp({
    required String email,
    required String password,
  });

  Future<void> resendVerification({required String email});

  Future<void> requestPasswordRecovery({required String email});

  Future<void> updatePassword({required String password});

  /// Ends the local session, then the server's. The session saved on the
  /// device may remain, whether this returns or throws, so follow it with
  /// [clearSavedSession].
  Future<void> signOut();

  /// Removes the session saved on the device, which the next launch would
  /// restore. Does nothing while a session is held: the saved session is then
  /// that session's. Throws [SavedSessionNotClearedException] if the device
  /// storage throws, reports a failed write or does not answer in time.
  Future<void> clearSavedSession();
}

class SavedSessionNotClearedException implements Exception {
  const SavedSessionNotClearedException();
}
