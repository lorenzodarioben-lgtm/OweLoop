import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';

/// Cleanup records in memory, kept across service instances so a test can
/// simulate a restart by building a new service over the same store.
class MemoryDeletedAccountCleanupStore implements DeletedAccountCleanupStore {
  final Set<String> accounts = {};

  /// Called with the account of each add, before it is recorded.
  void Function(String accountId)? onAdd;

  /// Each add throws this without recording.
  Object? addError;

  /// Each removal throws this, keeping the record.
  Object? removeError;

  @override
  Future<List<String>> pending() async => accounts.toList()..sort();

  @override
  Future<void> add(String accountId) async {
    onAdd?.call(accountId);
    final error = addError;
    if (error != null) throw error;
    accounts.add(accountId);
  }

  @override
  Future<void> remove(String accountId) async {
    final error = removeError;
    if (error != null) throw error;
    accounts.remove(accountId);
  }
}
