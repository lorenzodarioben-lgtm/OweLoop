import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;

import '../../features/authentication/data/device_preferences.dart';
import '../../features/expenses/data/expense_draft_store.dart';
import 'deleted_account_cleanup_store.dart';
import 'export_sharing.dart';
import 'financial_operations_providers.dart';
import 'pending_financial_operations.dart';

/// Clears the local data of accounts whose deletion the server confirmed:
/// saved financial requests, unsent drafts, export files and device
/// preferences. Each account has a durable record, from when the device has
/// stored it until every step has succeeded, so a step that fails, or a run
/// that the app's exit interrupts, is repeated at the next start-up.
/// Whatever session is current, the steps touch the deleted account's own
/// storage keys and export folder, and the share-sheet copies
/// [ExportSharing.clearAccount] finds by the names of that folder's files.
class DeletedAccountCleanup {
  DeletedAccountCleanup({
    required this.records,
    required this.operations,
    required this.drafts,
    required this.exports,
    required this.preferences,
  });

  final DeletedAccountCleanupStore records;
  final FinancialOperationStore operations;
  final ExpenseDraftStore drafts;
  final ExportSharing exports;
  final DevicePreferences preferences;

  /// The run in flight for each account, so runs for one account never
  /// overlap.
  final Map<String, Future<bool>> _running = {};

  /// The latest recording attempt of each account, kept with its result, and
  /// the accounts whose attempt has not answered yet.
  final Map<String, Future<bool>> _recordings = {};
  final Set<String> _recording = {};

  /// Call [record] and then [run] only after the server confirmed that
  /// [accountId] is deleted: an unconfirmed or unknown deletion leaves the
  /// account, and its unresolved financial requests, in place.
  ///
  /// Records the pending cleanup of [accountId], so the next start-up
  /// repeats it until it succeeds. Returns whether the record is persisted
  /// (on Android, fenced to disk). While an attempt for [accountId] has not
  /// answered, joins it instead of starting another. Never throws.
  Future<bool> record(String accountId) async {
    if (!deletedAccountIdPattern.hasMatch(accountId)) return false;
    if (_recording.add(accountId)) _recordings[accountId] = _record(accountId);
    return recorded(accountId);
  }

  /// The result of the latest [record] of [accountId], once it answers; false
  /// if there was none. Never throws.
  Future<bool> recorded(String accountId) async =>
      await _recordings[accountId] ?? false;

  Future<bool> _record(String accountId) async {
    try {
      await records.add(accountId);
      return true;
    } catch (_) {
      return false;
    } finally {
      _recording.remove(accountId);
    }
  }

  /// Clears [accountId]'s local data once, after [record]; an unrecorded
  /// account is cleared too. Does not wait for a [record] that has not
  /// answered: if the app exits before that lands, nothing repeats the
  /// cleanup, so whatever was cleared by then is all that will be. The store
  /// removes the record only after an earlier add has answered, so a late one
  /// leaves none behind. Returns whether every step succeeded and no record
  /// remains. Never throws.
  Future<bool> run(String accountId) async {
    if (!deletedAccountIdPattern.hasMatch(accountId)) return false;
    return _run(accountId);
  }

  /// Runs the cleanup of every recorded account, one after another. Never
  /// throws; a record that cannot be read or finished waits for the next
  /// call.
  Future<void> resumePending() async {
    final List<String> accounts;
    try {
      accounts = await records.pending();
    } catch (_) {
      return;
    }
    for (final accountId in accounts) {
      if (deletedAccountIdPattern.hasMatch(accountId)) await _run(accountId);
    }
  }

  Future<bool> _run(String accountId) async {
    for (
      var running = _running[accountId];
      running != null;
      running = _running[accountId]
    ) {
      await running;
    }
    final run = _clear(accountId);
    _running[accountId] = run;
    try {
      return await run;
    } finally {
      if (identical(_running[accountId], run)) _running.remove(accountId);
    }
  }

  /// Starts every step at once, so one that fails or never answers does not
  /// keep the others from running: the export files, for example, do not need
  /// the secure storage the other steps use. No step depends on another, and
  /// each is safe to repeat. The record is removed only after all of them
  /// succeeded.
  Future<bool> _clear(String accountId) async {
    Future<bool> succeeds(Future<void> Function() step) async {
      try {
        await step();
        return true;
      } catch (_) {
        return false;
      }
    }

    final cleared = await Future.wait([
      succeeds(() => operations.write(accountId, [])),
      succeeds(() => drafts.deleteAccount(accountId)),
      succeeds(() => exports.clearAccount(accountId)),
      succeeds(() => preferences.deleteAccount(accountId)),
    ]);
    if (cleared.contains(false)) return false;
    try {
      await records.remove(accountId);
      return true;
    } catch (_) {
      return false;
    }
  }
}

final deletedAccountCleanupProvider = Provider<DeletedAccountCleanup>(
  (ref) => DeletedAccountCleanup(
    records: ref.watch(deletedAccountCleanupStoreProvider),
    operations: ref.watch(financialOperationStoreProvider),
    drafts: ref.watch(expenseDraftStoreProvider),
    exports: ref.watch(exportSharingProvider),
    preferences: ref.watch(devicePreferencesProvider),
  ),
);

/// The app's provider container. Building it starts, in the background, the
/// cleanup of accounts whose deletion the server confirmed before the app
/// last stopped, so the app's own [DeletedAccountCleanup] runs it and a
/// deletion confirmed later waits for a run in flight for the same account.
ProviderContainer createAppContainer({List<Override> overrides = const []}) {
  final container = ProviderContainer(overrides: overrides);
  unawaited(container.read(deletedAccountCleanupProvider).resumePending());
  return container;
}
