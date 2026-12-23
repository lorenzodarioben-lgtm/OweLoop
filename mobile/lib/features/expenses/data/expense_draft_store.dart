import 'dart:convert';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../../../core/operations/deleted_account_cleanup_store.dart';
import '../../../core/operations/secure_storage_durability.dart';

abstract interface class ExpenseDraftStore {
  Future<Map<String, dynamic>?> read(String accountId, String groupId);
  Future<void> write(
    String accountId,
    String groupId,
    Map<String, dynamic> fields,
  );
  Future<void> delete(String accountId, String groupId);
  Future<void> deleteAccount(String accountId);
}

/// Keeps each draft under `oweloop.unsent_expense.v1.<account>.<group>`.
/// With [appSecureStorage] a draft that cannot be decrypted fails [read] and
/// stays on disk until the user saves over it or discards it, or until
/// [deleteAccount] (Clear drafts, or account-deletion cleanup) removes the
/// account's drafts. This store never calls `readAll` on Android: there it
/// decrypts every entry of every account, so one undecryptable entry would
/// fail the call (and, with the plugin's default `resetOnError`, delete
/// every entry).
class SecureExpenseDraftStore implements ExpenseDraftStore {
  SecureExpenseDraftStore(
    this.storage, {
    Future<void> Function()? flush,
    bool? android,
  }) : flush = flush ?? flushSecureStorage,
       android = android ?? Platform.isAndroid;
  final FlutterSecureStorage storage;
  final Future<void> Function() flush;
  final bool android;

  static String _prefix(String account) =>
      'oweloop.unsent_expense.v1.$account.';
  String _key(String account, String group) => '${_prefix(account)}$group';

  @override
  Future<Map<String, dynamic>?> read(String accountId, String groupId) async {
    final text = await storage.read(key: _key(accountId, groupId));
    if (text == null) return null;
    final value = jsonDecode(text) as Map<String, dynamic>;
    if (value['version'] != 1 ||
        value['account_id'] != accountId ||
        value['group_id'] != groupId) {
      throw const FormatException('Draft identity could not be verified.');
    }
    return Map<String, dynamic>.from(value['fields'] as Map);
  }

  @override
  Future<void> write(
    String accountId,
    String groupId,
    Map<String, dynamic> fields,
  ) async {
    await storage.write(
      key: _key(accountId, groupId),
      value: jsonEncode({
        'version': 1,
        'account_id': accountId,
        'group_id': groupId,
        'fields': fields,
      }),
    );
    await flush();
  }

  @override
  Future<void> delete(String accountId, String groupId) async {
    await storage.delete(key: _key(accountId, groupId));
    await flush();
  }

  /// Deletes the drafts of [accountId], then waits for the disk fence.
  /// Throws if [accountId] is not an account identifier, or if the deletion
  /// or the fence fails.
  ///
  /// On Android, flutter_secure_storage 11.2.0 keeps one storage object per
  /// key prefix, and its `deleteAll` removes every stored entry whose name
  /// contains that prefix without decrypting any. Using the account's draft
  /// prefix, trailing dot included, as the key prefix therefore removes the
  /// account's drafts even when one cannot be decrypted, and no entry whose
  /// name lacks that prefix. `resetOnError` stays off on that object too,
  /// as in [appSecureStorage]: there it would let a failed initialisation
  /// delete the key every entry is encrypted with. The plugin initialises
  /// the object before `deleteAll`,
  /// so storage that fails to initialise, for example because its key
  /// cannot be unwrapped, still fails the call and leaves the drafts in place.
  ///
  /// On iOS, where `deleteAll` deletes the whole keychain service, and on
  /// the other platforms, this lists the stored names, which skips a value
  /// that is not text and deletes nothing, and deletes the account's drafts
  /// by name. A delete that fails does not stop the others or the fence; the
  /// first such error is thrown after them, in place of an error from the
  /// fence, so the caller knows to clear the account again.
  @override
  Future<void> deleteAccount(String accountId) async {
    if (!deletedAccountIdPattern.hasMatch(accountId)) {
      throw ArgumentError.value(accountId, 'accountId', 'Not an account ID.');
    }
    final prefix = _prefix(accountId);
    if (android) {
      // Initialise the default storage object first: a prefixed object that
      // initialised first and met mismatched algorithm markers would migrate
      // only its own entries and rewrite the markers shared with the rest.
      await storage.containsKey(key: prefix);
      await storage.deleteAll(
        aOptions: storage.aOptions.copyWith(
          resetOnError: false,
          preferencesKeyPrefix: prefix,
        ),
      );
    } else {
      final names = (await storage.readAll()).keys;
      (Object, StackTrace)? failure;
      for (final name
          in names.where((name) => name.startsWith(prefix)).toList()) {
        try {
          await storage.delete(key: name);
        } catch (error, stack) {
          failure ??= (error, stack);
        }
      }
      if (failure case (final error, final stack)) {
        try {
          await flush();
        } catch (_) {}
        Error.throwWithStackTrace(error, stack);
      }
    }
    await flush();
  }
}

final expenseDraftStoreProvider = Provider<ExpenseDraftStore>(
  (ref) => SecureExpenseDraftStore(appSecureStorage),
);
