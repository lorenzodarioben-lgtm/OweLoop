import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'secure_storage_durability.dart';

/// Account identifiers are server UUIDs. The draft store matches keys by the
/// prefix `<account>.`, and export folders accept this same pattern, so an
/// identifier with a dot or a path separator is refused rather than risking
/// another account's keys.
final deletedAccountIdPattern = RegExp(r'^[a-zA-Z0-9_-]{1,100}$');

/// The accounts whose deletion the server confirmed and whose local data on
/// this device has not yet been cleared.
abstract interface class DeletedAccountCleanupStore {
  /// The recorded accounts.
  Future<List<String>> pending();

  /// Records [accountId]; completes once the record is persisted.
  Future<void> add(String accountId);

  /// Persists earlier secure-storage writes, then removes [accountId]'s
  /// record, after any earlier [add] has answered. If the persistence step
  /// fails, the record is kept.
  Future<void> remove(String accountId);
}

/// Keeps the records as one JSON list under a single key, read and written
/// only by that key, never through `readAll`. With [appSecureStorage] a value
/// that cannot be decrypted fails every call that reads it, [add] and
/// [remove] included, and stays on disk; with the plugin's default
/// `resetOnError` the read would delete it and report no pending accounts.
class SecureDeletedAccountCleanupStore implements DeletedAccountCleanupStore {
  SecureDeletedAccountCleanupStore(
    this.storage, {
    Future<void> Function()? flush,
  }) : flush = flush ?? flushSecureStorage;
  final FlutterSecureStorage storage;
  final Future<void> Function() flush;
  static const _key = 'oweloop.deleted_account_cleanup.v1';

  /// Serialises each read-modify-write of the list across every store in
  /// this process, which share the one key.
  static Future<void> _tail = Future.value();

  Future<T> _locked<T>(Future<T> Function() action) {
    final result = _tail.then((_) => action());
    _tail = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// The list as stored. A value that is not a JSON list counts as empty,
  /// and entries that are not valid identifiers are ignored.
  Future<List<String>> _read() async {
    final text = await storage.read(key: _key);
    if (text == null) return [];
    final Object? decoded;
    try {
      decoded = jsonDecode(text);
    } on FormatException {
      return [];
    }
    if (decoded is! List) return [];
    return {
      for (final entry in decoded)
        if (entry is String && deletedAccountIdPattern.hasMatch(entry)) entry,
    }.toList()..sort();
  }

  @override
  Future<List<String>> pending() => _locked(_read);

  /// On Android, completes only once the disk fence confirms the record.
  @override
  Future<void> add(String accountId) => _locked(() async {
    if (!deletedAccountIdPattern.hasMatch(accountId)) {
      throw const FormatException('Invalid account.');
    }
    final accounts = {...await _read(), accountId}.toList()..sort();
    await storage.write(key: _key, value: jsonEncode(accounts));
    await flush();
  });

  /// The fence runs before the removal, so the cleanup's earlier
  /// secure-storage deletions, including the unfenced device preference, are
  /// confirmed on disk before the record that would retry them is gone. The
  /// removal itself is not fenced: if it is lost, the next start-up repeats
  /// a cleanup that has nothing left to delete.
  @override
  Future<void> remove(String accountId) => _locked(() async {
    await flush();
    final accounts = await _read();
    if (!accounts.remove(accountId)) return;
    if (accounts.isEmpty) {
      await storage.delete(key: _key);
    } else {
      await storage.write(key: _key, value: jsonEncode(accounts));
    }
  });
}

final deletedAccountCleanupStoreProvider = Provider<DeletedAccountCleanupStore>(
  (ref) => SecureDeletedAccountCleanupStore(appSecureStorage),
);
