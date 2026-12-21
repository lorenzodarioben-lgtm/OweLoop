import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/expenses/data/expense_draft_store.dart';

import '../../fakes/android_secure_storage_plugin.dart';

const a = 'account-a';
const b = 'account-b';

/// An account whose identifier extends [a]'s.
const a1 = '${a}1';
const storage = FlutterSecureStorage();
const defaultPrefix = AndroidSecureStoragePlugin.defaultPrefix;

String draftKey(String account, String group) =>
    'oweloop.unsent_expense.v1.$account.$group';
String draftPrefix(String account) => 'oweloop.unsent_expense.v1.$account.';
String operationsKey(String account) =>
    'oweloop.financial_operations.v1.$account';
String preferenceKey(String account) =>
    'oweloop.preferences.v1.$account.default_currency';
const recordKey = 'oweloop.deleted_account_cleanup.v1';

/// What a build with a per-account draft index left behind; nothing reads it.
String legacyIndexKey(String account) =>
    'oweloop.unsent_expense_index.v1.$account';

/// The storage objects the plugin keeps, by `<namespace>|<key prefix>`.
const defaultStorage = 'FlutterSecureStorage|$defaultPrefix';
String draftStorage(String account) =>
    'FlutterSecureStorage|${draftPrefix(account)}';

Future<void> noFlush() async {}

SecureExpenseDraftStore drafts({
  Future<void> Function()? flush,
  bool android = true,
}) =>
    SecureExpenseDraftStore(storage, flush: flush ?? noFlush, android: android);

String draftJson(String account, String group) => jsonEncode({
  'version': 1,
  'account_id': account,
  'group_id': group,
  'fields': {'description': 'Rent'},
});

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AndroidSecureStoragePlugin plugin;

  setUp(() {
    plugin = AndroidSecureStoragePlugin()..install();
    addTearDown(plugin.uninstall);
  });

  /// Another store's read creates the default storage object with the
  /// default options, as the app's start-up does before any cleanup.
  Future<void> initialiseDefaultStorage() =>
      storage.read(key: operationsKey(a));

  /// Entries the clear of [a]'s drafts must leave as they are, one of them
  /// unreadable.
  void seedOthers() {
    plugin.seed(draftKey(a1, 'g1'), draftJson(a1, 'g1'));
    plugin.seed(draftKey(b, 'g1'), draftJson(b, 'g1'));
    plugin.seed(legacyIndexKey(b), '{"groups":["g1"]}');
    plugin.seed(legacyIndexKey(a1), '{"groups":["g1"]}');
    plugin.seed(operationsKey(a), '[{"id":"unresolved-a"}]');
    plugin.seed(operationsKey(b), '[{"id":"unresolved-b"}]');
    plugin.seed(preferenceKey(b), 'AUD');
    plugin.seed(recordKey, jsonEncode([a]));
    plugin.seed('unrelated', 'x', readable: false);
  }

  group('the plugin model', () {
    // Control for the tests below: the model reproduces the reported wipe,
    // so a test that sees no wipe is not seeing a broken instrument.
    test('a readAll that meets an unreadable entry deletes every entry, '
        'even when this call asks for resetOnError false', () async {
      await initialiseDefaultStorage();
      plugin.seed(operationsKey(b), '[]');
      plugin.seed('unrelated', 'x', readable: false);
      final all = await const FlutterSecureStorage(
        aOptions: AndroidOptions(resetOnError: false),
      ).readAll();
      expect(all, isEmpty);
      expect(plugin.wipes, [defaultPrefix]);
      expect(plugin.stored, isEmpty);
    });

    test(
      'a read that meets an unreadable entry deletes only that entry',
      () async {
        plugin.seed(operationsKey(b), '[]');
        plugin.seed(draftKey(a, 'g1'), '{}', readable: false);
        expect(await storage.read(key: draftKey(a, 'g1')), isNull);
        expect(plugin.wipes, isEmpty);
        expect(plugin.defaultEntries, {operationsKey(b): '[]'});
      },
    );

    // Control for the failed-initialisation test below.
    test('an initialisation that fails with resetOnError deletes the key '
        'every other entry needs', () async {
      await initialiseDefaultStorage();
      plugin.seed(operationsKey(b), '[]');
      plugin.failInitialise.add('scoped');
      await const FlutterSecureStorage(
        aOptions: AndroidOptions(preferencesKeyPrefix: 'scoped'),
      ).deleteAll();
      expect(plugin.defaultEntries, {operationsKey(b): '[]'});
      expect(plugin.unreadable, {'${defaultPrefix}_${operationsKey(b)}'});
    });
  });

  group('clearing an account\'s drafts on Android', () {
    test('removes them, an undecryptable one included, and leaves every '
        'other seeded entry as it was', () async {
      await initialiseDefaultStorage();
      seedOthers();
      final others = Map.of(plugin.stored);
      final unreadable = Set.of(plugin.unreadable);
      plugin.seed(draftKey(a, 'g0'), draftJson(a, 'g0'), readable: false);
      plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'));

      await drafts().deleteAccount(a);

      expect(plugin.stored, others);
      expect(plugin.unreadable, unreadable);
      expect(plugin.wipes, [draftPrefix(a)]);
      expect(plugin.calls.where((call) => call.startsWith('readAll')), isEmpty);
    });

    test('initialises the default storage before the draft storage', () async {
      await drafts().deleteAccount(a);
      expect(plugin.initialised, [defaultStorage, draftStorage(a)]);
    });

    test('fails, deleting nothing, when the draft storage cannot be '
        'initialised', () async {
      await initialiseDefaultStorage();
      seedOthers();
      plugin.seed(draftKey(a, 'g0'), draftJson(a, 'g0'), readable: false);
      final stored = Map.of(plugin.stored);
      final unreadable = Set.of(plugin.unreadable);
      plugin.failInitialise.add(draftPrefix(a));

      await expectLater(
        drafts().deleteAccount(a),
        throwsA(isA<PlatformException>()),
      );

      expect(plugin.stored, stored);
      expect(plugin.unreadable, unreadable);
      expect(plugin.wipes, isEmpty);
    });

    test(
      'waits for the disk fence after deleting, and fails if it does',
      () async {
        await initialiseDefaultStorage();
        plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'));
        plugin.seed(operationsKey(b), '[]');
        final seen = <Set<String>>[];
        await drafts(
          flush: () async => seen.add(plugin.defaultEntries.keys.toSet()),
        ).deleteAccount(a);
        expect(seen, [
          {operationsKey(b)},
        ]);

        await expectLater(
          drafts(flush: () async => throw StateError('fence')).deleteAccount(a),
          throwsStateError,
        );
      },
    );
  });

  test('refuses an identifier that is not an account identifier', () async {
    plugin.seed(draftKey('x.y', 'g1'), draftJson('x.y', 'g1'));
    for (final android in [true, false]) {
      for (final account in ['', 'x.y', 'x/y']) {
        await expectLater(
          drafts(android: android).deleteAccount(account),
          throwsArgumentError,
        );
      }
    }
    expect(plugin.calls, isEmpty);
  });

  test('on iOS, deletes the account\'s drafts by name and never calls '
      'deleteAll, which there deletes the whole keychain service', () async {
    plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'));
    plugin.seed(draftKey(a1, 'g1'), draftJson(a1, 'g1'));
    plugin.seed(draftKey(b, 'g1'), draftJson(b, 'g1'));
    plugin.seed(operationsKey(a), '[]');
    final seen = <Set<String>>[];

    await drafts(
      android: false,
      flush: () async => seen.add(plugin.defaultEntries.keys.toSet()),
    ).deleteAccount(a);

    expect(plugin.calls.where((call) => call.startsWith('deleteAll')), isEmpty);
    expect(seen, [
      {draftKey(a1, 'g1'), draftKey(b, 'g1'), operationsKey(a)},
    ]);
  });

  group('drafts for callers', () {
    test('write, read after a restart and delete behave as before', () async {
      final seen = <Set<String>>[];
      final store = drafts(
        flush: () async => seen.add(plugin.defaultEntries.keys.toSet()),
      );
      await store.write(a, 'g1', {'description': 'Rent'});
      expect(seen, [
        {draftKey(a, 'g1')},
      ]);
      expect(await drafts().read(a, 'g1'), {'description': 'Rent'});
      expect(await drafts().read(a, 'g2'), isNull);
      expect(plugin.defaultEntries[draftKey(a, 'g1')], draftJson(a, 'g1'));
      await drafts().delete(a, 'g1');
      expect(await drafts().read(a, 'g1'), isNull);
    });

    test('a draft whose identity does not match is refused', () async {
      plugin.seed(draftKey(a, 'g1'), draftJson(b, 'g1'));
      await expectLater(drafts().read(a, 'g1'), throwsFormatException);
    });
  });

  group('a start-up cleanup over the real stores', () {
    late Directory temp;
    late SecureDeletedAccountCleanupStore records;
    late SecureFinancialOperationStore operations;
    final unresolved = PendingFinancialOperation(
      id: 'operation-b',
      accountId: b,
      type: 'expense',
      groupId: 'g1',
      payload: const {},
      status: FinancialOperationStatus.unknown,
      createdAt: DateTime.utc(2026),
    );

    setUp(() async {
      temp = await Directory.systemTemp.createTemp('draft_store_test');
      addTearDown(() => temp.delete(recursive: true));
      await initialiseDefaultStorage();
      records = SecureDeletedAccountCleanupStore(storage, flush: noFlush);
      operations = SecureFinancialOperationStore(storage, flush: noFlush);
      await operations.write(b, [unresolved]);
      await operations.write(a, [unresolved]);
      plugin.seed(draftKey(a, 'g0'), draftJson(a, 'g0'), readable: false);
      plugin.seed(draftKey(a1, 'g0'), draftJson(a1, 'g0'));
      plugin.seed(draftKey(b, 'g0'), draftJson(b, 'g0'));
      plugin.seed('unrelated', 'x', readable: false);
      await records.add(a);
    });

    Future<void> resume() => DeletedAccountCleanup(
      records: records,
      operations: operations,
      drafts: drafts(),
      exports: ExportSharing(
        currentAccountId: () => null,
        temporaryDirectory: () async => temp,
      ),
      preferences: SecureDevicePreferences(storage),
    ).resumePending();

    test('clears the deleted account, its undecryptable draft included, and '
        'keeps every other entry, including an unreadable one', () async {
      await resume();

      expect(plugin.wipes, [draftPrefix(a)]);
      expect(await records.pending(), isEmpty);
      expect(await operations.read(a), isEmpty);
      expect((await operations.read(b)).single.id, 'operation-b');
      expect(plugin.defaultEntries.keys, {
        operationsKey(a),
        operationsKey(b),
        draftKey(a1, 'g0'),
        draftKey(b, 'g0'),
        'unrelated',
      });
      expect(plugin.unreadable, {'${defaultPrefix}_unrelated'});
    });

    test('keeps the record when the drafts cannot be cleared, and the next '
        'start-up finishes the cleanup', () async {
      plugin.failInitialise.add(draftPrefix(a));
      await resume();
      expect(await records.pending(), [a]);
      expect(plugin.defaultEntries, contains(draftKey(a, 'g0')));

      plugin.failInitialise.clear();
      await resume();
      expect(await records.pending(), isEmpty);
      expect(plugin.defaultEntries, isNot(contains(draftKey(a, 'g0'))));
      expect(plugin.defaultEntries, contains(draftKey(a1, 'g0')));
    });
  });
}
