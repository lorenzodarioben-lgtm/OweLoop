import 'dart:async';

import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';

import 'authentication_fakes.dart';

import 'device_preferences_fakes.dart';
import 'dialog_session_fakes.dart';
import 'session_app.dart';

/// Records `delete-account:<signed-in account>` for each deletion. A
/// confirmed deletion ends as the real repository's does: with a local
/// sign-out, whose signedOut event is delivered before it returns.
class RecordingAccountRepository implements AccountRepository {
  RecordingAccountRepository(this.log, this.auth);

  final CallLog log;
  final FakeAuthRepository auth;
  List<String> blockers = [];

  /// The signedOut event of the local sign-out never arrives. gotrue 2.26
  /// does not produce this (it emits signedOut before the call whose
  /// AuthException the repository swallows); kept to prove that the screen's
  /// accountDeleted() call does not itself end a later session. The real
  /// local sign-out ends whichever session is current when it runs.
  bool localSignOutFails = false;

  /// The next deletion waits for this completer after it is recorded, and
  /// throws its error if it completed with one.
  Completer<void>? holdDelete;

  @override
  Future<List<String>> deletionBlockers() async => blockers;

  @override
  Future<void> deleteAccount(String password) async {
    log.record('delete-account');
    final hold = holdDelete;
    holdDelete = null;
    if (hold != null) await hold.future;
    if (localSignOutFails) return;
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
  }
}

class RecordingExportSharing extends ExportSharing {
  RecordingExportSharing(this.log) : super(currentAccountId: () => null);

  final CallLog log;

  @override
  Future<void> clearAccount(String account) async =>
      log.calls.add('exports-clear:$account');
}

class RecordingDevicePreferences extends MemoryDevicePreferences {
  RecordingDevicePreferences(this.log);

  final CallLog log;

  /// The next clear waits for this completer after it is recorded.
  Completer<void>? holdDelete;

  @override
  Future<void> deleteAccount(String accountId) async {
    log.calls.add('prefs-clear:$accountId');
    final hold = holdDelete;
    holdDelete = null;
    if (hold != null) await hold.future;
    return super.deleteAccount(accountId);
  }
}

/// The account-deletion fakes, wired into [app] before it starts.
class AccountDeleteFakes {
  AccountDeleteFakes(SessionApp app)
    : account = RecordingAccountRepository(app.log, app.session.auth),
      operations = RecordingOperationStore(app.log),
      preferences = RecordingDevicePreferences(app.log) {
    app.overrides.addAll([
      accountRepositoryProvider.overrideWithValue(account),
      financialOperationStoreProvider.overrideWithValue(operations),
      exportSharingProvider.overrideWithValue(RecordingExportSharing(app.log)),
      devicePreferencesProvider.overrideWithValue(preferences),
    ]);
  }

  final RecordingAccountRepository account;
  final RecordingOperationStore operations;
  final RecordingDevicePreferences preferences;
}
