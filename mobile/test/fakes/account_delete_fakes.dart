import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide Session;

import 'authentication_fakes.dart';
import 'deleted_account_cleanup_fakes.dart';

import 'device_preferences_fakes.dart';
import 'dialog_session_fakes.dart';
import 'session_app.dart';

/// Records `delete-account:<signed-in account>` for each deletion. A
/// confirmed deletion ends as the real repository's does: with a local
/// sign-out, whose signedOut event is delivered before it returns, only while
/// the account signed in when the deletion started is still signed in.
class RecordingAccountRepository implements AccountRepository {
  RecordingAccountRepository(this.log, this.auth);

  final CallLog log;
  final FakeAuthRepository auth;
  List<String> blockers = [];

  /// The signedOut event of the local sign-out never arrives. gotrue 2.26
  /// does this when device storage fails during the sign-out: it removes the
  /// session, then throws before it emits signedOut, and the repository
  /// swallows the error. Also proves that the screen's accountDeleted() call
  /// does not itself end another account's session.
  bool localSignOutFails = false;

  /// Deletions are passed to this repository after they are recorded, in
  /// place of the behaviour above.
  AccountRepository? real;

  /// The next deletion waits for this completer after it is recorded, and
  /// throws its error if it completed with one.
  Completer<void>? holdDelete;

  /// The next deletion returns normally without calling the confirmation
  /// callback, which the real repository never does. Ignored, and not reset,
  /// when [real] is set or [holdDelete] fails.
  bool returnsUnconfirmed = false;

  /// The next deletion calls the confirmation callback and then throws this,
  /// with no sign-out, which the real repository never does. Ignored, and
  /// not reset, when [real] or [returnsUnconfirmed] is set or [holdDelete]
  /// fails.
  Object? throwsAfterConfirming;

  @override
  Future<List<String>> deletionBlockers() async => blockers;

  /// The account the screen asked to delete, for each deletion.
  final List<String> expectedAccounts = [];

  @override
  Future<void> deleteAccount(
    String password, {
    required String accountId,
    required Future<void> Function() onDeletionConfirmed,
  }) async {
    log.record('delete-account');
    expectedAccounts.add(accountId);
    final deleted = log.account?.call();
    final hold = holdDelete;
    holdDelete = null;
    if (hold != null) await hold.future;
    final real = this.real;
    if (real != null) {
      return real.deleteAccount(
        password,
        accountId: accountId,
        onDeletionConfirmed: onDeletionConfirmed,
      );
    }
    if (returnsUnconfirmed) {
      returnsUnconfirmed = false;
      return;
    }
    final thrown = throwsAfterConfirming;
    if (thrown != null) {
      throwsAfterConfirming = null;
      await onDeletionConfirmed();
      throw thrown;
    }
    // Confirmed: as the real repository does, before any sign-out.
    try {
      await onDeletionConfirmed();
    } catch (_) {}
    if (localSignOutFails || deleted == null) return;
    if (log.account?.call() != deleted) return;
    auth.emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut));
    await Future<void>.delayed(Duration.zero);
    final after = holdAfterSignOut;
    holdAfterSignOut = null;
    if (after != null) await after.future;
  }

  /// After the local sign-out, deletion waits for this completer before it
  /// returns, so frames can run (and remove the signed-out page) first.
  Completer<void>? holdAfterSignOut;

  @override
  Future<Map<String, dynamic>> exportPersonalData() async => {};
}

/// Records `ops-clear:<cleared account>` for each write of an empty list.
class RecordingOperationStore implements FinancialOperationStore {
  RecordingOperationStore(this.log);

  final CallLog log;

  /// The next write waits for this completer after it is recorded.
  Completer<void>? holdWrite;

  /// Each write throws this after it is recorded.
  Object? writeError;

  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async => [];

  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {
    log.calls.add('ops-clear:$accountId');
    final hold = holdWrite;
    holdWrite = null;
    if (hold != null) await hold.future;
    final error = writeError;
    if (error != null) throw error;
  }
}

class RecordingExportSharing extends ExportSharing {
  RecordingExportSharing(this.log) : super(currentAccountId: () => null);

  final CallLog log;

  /// Each clear throws this after it is recorded.
  Object? clearError;

  @override
  Future<void> clearAccount(String account) async {
    log.calls.add('exports-clear:$account');
    final error = clearError;
    if (error != null) throw error;
  }
}

class RecordingDevicePreferences extends MemoryDevicePreferences {
  RecordingDevicePreferences(this.log);

  final CallLog log;

  /// The next clear waits for this completer after it is recorded.
  Completer<void>? holdDelete;

  /// Each clear throws this after it is recorded, keeping the values.
  Object? deleteError;

  @override
  Future<void> deleteAccount(String accountId) async {
    log.calls.add('prefs-clear:$accountId');
    final hold = holdDelete;
    holdDelete = null;
    if (hold != null) await hold.future;
    final error = deleteError;
    if (error != null) throw error;
    return super.deleteAccount(accountId);
  }
}

/// The account-deletion fakes, wired into [app] before it starts.
class AccountDeleteFakes {
  AccountDeleteFakes(SessionApp app, {DeletedAccountCleanupStore? store})
    : account = RecordingAccountRepository(app.log, app.session.auth),
      operations = RecordingOperationStore(app.log),
      exports = RecordingExportSharing(app.log),
      preferences = RecordingDevicePreferences(app.log) {
    app.overrides.addAll([
      deletedAccountCleanupStoreProvider.overrideWithValue(store ?? records),
      accountRepositoryProvider.overrideWithValue(account),
      financialOperationStoreProvider.overrideWithValue(operations),
      exportSharingProvider.overrideWithValue(exports),
      devicePreferencesProvider.overrideWithValue(preferences),
    ]);
  }

  final RecordingAccountRepository account;
  final RecordingOperationStore operations;
  final RecordingExportSharing exports;
  final RecordingDevicePreferences preferences;

  /// Cleanup records, unless a store was given; they write nothing to the
  /// call log.
  final records = MemoryDeletedAccountCleanupStore();
}

/// A stored session for [account]; its access token is `token-<account>`,
/// or [token] if given.
String sessionJson(String account, {String? token}) => jsonEncode({
  'access_token': token ?? 'token-$account',
  'refresh_token': 'refresh-$account',
  'token_type': 'bearer',
  'user': {
    'id': account,
    'aud': 'authenticated',
    'email': '$account@example.test',
    'created_at': '2026-01-01T00:00:00Z',
    'app_metadata': <String, Object>{},
    'user_metadata': <String, Object>{},
  },
});

/// An access token that expired an hour ago, as Auth's JWT would say.
String expiredToken(String account) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  final exp =
      DateTime.now()
          .subtract(const Duration(hours: 1))
          .millisecondsSinceEpoch ~/
      1000;
  return '${part({'alg': 'none'})}.${part({'sub': account, 'exp': exp})}.sig';
}

/// PKCE storage whose removal throws, as device storage can. gotrue's local
/// sign-out awaits it after removing the session and before it emits
/// signedOut, so the sign-out throws an error that is not an AuthException.
class FailingPkceStorage extends GotrueAsyncStorage {
  @override
  Future<String?> getItem({required String key}) async => null;
  @override
  Future<void> setItem({required String key, required String value}) async {}
  @override
  Future<void> removeItem({required String key}) async =>
      throw StateError('storage unavailable');
}

/// PKCE storage whose removal never answers.
class StalledPkceStorage extends FailingPkceStorage {
  @override
  Future<void> removeItem({required String key}) => Completer<void>().future;
}

/// The real repository over a real client whose HTTP is faked. The
/// delete-account function runs [during] before it answers, so a test can
/// change the local session while the deletion is in flight. A refresh runs
/// [duringRefresh] before it answers, so a test can change the local session
/// while the refresh is in flight, and then returns a session of
/// [refreshTo], or else of the account whose refresh token was sent, with
/// the access token `refreshed-<account>`.
class DeleteHarness {
  DeleteHarness({
    this.deleted = true,
    this.logoutStatus = 204,
    this.refreshTo,
    bool pkceFails = false,
    GotrueAsyncStorage? pkceStorage,
    Future<void> Function(DeleteHarness)? during,
    Future<void> Function(DeleteHarness)? duringRefresh,
  }) {
    client = SupabaseClient(
      'http://localhost:60421',
      'public-test-key',
      authOptions: AuthClientOptions(
        autoRefreshToken: false,
        pkceAsyncStorage: pkceFails ? FailingPkceStorage() : pkceStorage,
      ),
      httpClient: MockClient((request) async {
        if (request.url.path == '/functions/v1/delete-account') {
          sends.add(request.headers['Authorization'] ?? '');
          await during?.call(this);
          return http.Response(
            jsonEncode({'deleted': deleted}),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/auth/v1/token') {
          refreshes += 1;
          await duringRefresh?.call(this);
          final account =
              refreshTo ??
              (jsonDecode(request.body)['refresh_token'] as String).substring(
                'refresh-'.length,
              );
          return http.Response(
            sessionJson(account, token: 'refreshed-$account'),
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }
        if (request.url.path == '/auth/v1/logout') {
          logouts.add(request.headers['Authorization'] ?? '');
          return http.Response('', logoutStatus, request: request);
        }
        // Recorded rather than thrown: the repository catches every error
        // around its sign-out, so a thrown test failure would be swallowed.
        unexpected.add('${request.method} ${request.url}');
        return http.Response('', 500, request: request);
      }),
    );
    addTearDown(
      () => expect(unexpected, isEmpty, reason: 'requests nothing answers'),
    );
    events = client.auth.onAuthStateChange.listen(
      (state) => _signedOut += state.event == AuthChangeEvent.signedOut ? 1 : 0,
      onError: (Object _) {},
    );
  }

  final bool deleted;
  final int logoutStatus;
  final String? refreshTo;
  late final SupabaseClient client;

  /// Each request the harness does not model. The test that built the
  /// harness fails at its tear-down unless this is empty.
  final List<String> unexpected = [];

  /// The Authorization header of each delete-account request.
  final List<String> sends = [];

  /// The number of session refreshes sent to Auth.
  int refreshes = 0;

  /// For each run of [confirmed]: the account signed in, and the number of
  /// sign-outs sent to Auth, when it started.
  final List<(String?, int)> confirmations = [];

  /// For each run of [confirmed]: the account signed in, and the number of
  /// sign-outs sent to Auth, when it finished, including by throwing.
  final List<(String?, int)> confirmationsFinished = [];

  /// Runs inside [confirmed], after its start is recorded and before its
  /// finish is.
  Future<void> Function(DeleteHarness)? whileConfirming;

  /// The repository's confirmation callback.
  Future<void> confirmed() async {
    confirmations.add((current, logouts.length));
    try {
      await whileConfirming?.call(this);
    } finally {
      confirmationsFinished.add((current, logouts.length));
    }
  }

  /// The Authorization header of each local sign-out sent to Auth.
  final List<String> logouts = [];

  /// The signedOut events the client has delivered, once pending events have
  /// arrived. A local sign-out emits one even when there is no session and so
  /// no request to Auth.
  Future<int> signedOut() async {
    await pumpEventQueue();
    return _signedOut;
  }

  int _signedOut = 0;
  late final StreamSubscription<AuthState> events;

  Future<void> signIn(String account, {String? token}) =>
      client.auth.setInitialSession(sessionJson(account, token: token));

  String? get current => client.auth.currentUser?.id;
}
