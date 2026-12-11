import 'dart:async';
import 'dart:convert';
import 'package:oweloop/features/expenses/data/expense_draft_store.dart';

class MemoryExpenseDraftStore implements ExpenseDraftStore {
  final Map<(String, String), String> records = {};

  /// The next read waits for this completer before reading [records].
  Completer<void>? delayedRead;

  /// The next write or delete waits for this completer, and throws its error
  /// if it completed with one.
  Completer<void>? delayedWrite;

  /// Each account deletion throws this, keeping the account's records.
  Object? deleteAccountError;

  Future<void> _awaitWrite() async {
    final delayed = delayedWrite;
    delayedWrite = null;
    if (delayed != null) await delayed.future;
  }

  @override
  Future<Map<String, dynamic>?> read(String accountId, String groupId) async {
    final delayed = delayedRead;
    delayedRead = null;
    if (delayed != null) await delayed.future;
    final text = records[(accountId, groupId)];
    return text == null
        ? null
        : Map<String, dynamic>.from(jsonDecode(text) as Map);
  }

  @override
  Future<void> write(
    String accountId,
    String groupId,
    Map<String, dynamic> fields,
  ) async {
    await _awaitWrite();
    records[(accountId, groupId)] = jsonEncode(fields);
  }

  @override
  Future<void> delete(String accountId, String groupId) async {
    await _awaitWrite();
    records.remove((accountId, groupId));
  }

  /// Called with the account of each whole-account deletion, before it runs.
  void Function(String accountId)? onDeleteAccount;

  @override
  Future<void> deleteAccount(String accountId) async {
    onDeleteAccount?.call(accountId);
    final error = deleteAccountError;
    if (error != null) throw error;
    records.removeWhere((key, value) => key.$1 == accountId);
  }
}
