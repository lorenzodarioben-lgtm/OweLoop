import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/core/operations/secure_storage_durability.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/expenses/data/expense_draft_store.dart';

import '../../fakes/android_secure_storage_plugin.dart';

/// Fails the delete of each key in [failing] with that key as the error, and
/// passes every other call to the plugin model.
class FailingDeletes extends FlutterSecureStorage {
  FailingDeletes(this.failing) : super(aOptions: appSecureStorage.aOptions);
  final Set<String> failing;
  final List<String> attempts = [];

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    attempts.add(key);
    return failing.contains(key) ? _refuse(key) : super.delete(key: key);
  }

  Future<void> _refuse(String key) async => throw StateError(key);
}

const a = 'account-a';
const b = 'account-b';

/// An account whose identifier extends [a]'s.
const a1 = '${a}1';

/// The app's configuration, as every production store uses it.
const storage = appSecureStorage;

/// A construction with the plugin's defaults, `resetOnError` on, as every
/// store used before P1; only the model's controls use it.
const resetOnErrorStorage = FlutterSecureStorage();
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
  /// app's options, as the app's start-up does before any cleanup.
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
      await resetOnErrorStorage.read(key: operationsKey(a));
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
        expect(await resetOnErrorStorage.read(key: draftKey(a, 'g1')), isNull);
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

    test('with resetOnError false, a read that meets an unreadable entry '
        'fails and deletes nothing', () async {
      plugin.seed(draftKey(a, 'g1'), '{}', readable: false);
      await expectLater(
        storage.read(key: draftKey(a, 'g1')),
        throwsA(isA<PlatformException>()),
      );
      await expectLater(storage.readAll(), throwsA(isA<PlatformException>()));
      expect(plugin.stored, contains('${defaultPrefix}_${draftKey(a, 'g1')}'));
      expect(plugin.wipes, isEmpty);
    });

    // The plugin sets the object's options on every initialisation attempt
    // and keeps the options of the first one that succeeds.
    test('a failed initialisation binds no options: the next call\'s options '
        'govern the object', () async {
      plugin.seed(draftKey(a, 'g1'), '{}', readable: false);
      plugin.failInitialise.add(defaultPrefix);
      await expectLater(
        storage.read(key: operationsKey(b)),
        throwsA(isA<PlatformException>()),
      );
      expect(plugin.initialised, isEmpty);
      expect(plugin.wipes, isEmpty);
      plugin.failInitialise.clear();

      // The next call initialises the object with resetOnError on, so a
      // later call with the app's options still deletes an unreadable entry.
      await resetOnErrorStorage.read(key: operationsKey(b));
      expect(plugin.initialised, [defaultStorage]);
      expect(await storage.read(key: draftKey(a, 'g1')), isNull);
      expect(
        plugin.stored,
        isNot(contains('${defaultPrefix}_${draftKey(a, 'g1')}')),
      );
    });

    test('a restart ends the binding; the data file stays', () async {
      plugin.seed(draftKey(a, 'g1'), '{}', readable: false);
      await resetOnErrorStorage.read(key: operationsKey(b));
      plugin.restart();
      await storage.read(key: operationsKey(b));
      expect(plugin.initialised, [defaultStorage, defaultStorage]);
      await expectLater(
        resetOnErrorStorage.read(key: draftKey(a, 'g1')),
        throwsA(isA<PlatformException>()),
      );
      expect(plugin.stored, contains('${defaultPrefix}_${draftKey(a, 'g1')}'));
    });
  });

  // P1: every production store shares the default object; an entry that
  // cannot be decrypted fails the call and stays on disk.
  group('undecryptable entries through the production providers', () {
    late ProviderContainer container;
    setUp(() {
      container = ProviderContainer();
      addTearDown(container.dispose);
    });

    test('the draft provider sends resetOnError false', () {
      final store =
          container.read(expenseDraftStoreProvider) as SecureExpenseDraftStore;
      expect(store.storage.aOptions.params['resetOnError'], 'false');
    });

    test('a draft is not read as "no draft" and is kept; discarding or '
        'saving over it still works', () async {
      plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'), readable: false);
      final store = container.read(expenseDraftStoreProvider);
      await expectLater(store.read(a, 'g1'), throwsA(isA<PlatformException>()));
      expect(plugin.defaultEntries[draftKey(a, 'g1')], draftJson(a, 'g1'));
      // Only the user's explicit save or discard replaces it.
      await SecureExpenseDraftStore(
        storage,
        flush: noFlush,
      ).write(a, 'g1', {'description': 'Rent'});
      expect(await store.read(a, 'g1'), {'description': 'Rent'});
      plugin.seed(draftKey(a, 'g2'), draftJson(a, 'g2'), readable: false);
      await SecureExpenseDraftStore(storage, flush: noFlush).delete(a, 'g2');
      expect(plugin.defaultEntries, isNot(contains(draftKey(a, 'g2'))));
      expect(plugin.wipes, isEmpty);
    });

    test('a device preference is not read as "unset" and is kept; choosing '
        'a currency replaces it', () async {
      plugin.seed(preferenceKey(a), 'AUD', readable: false);
      final preferences = container.read(devicePreferencesProvider);
      await expectLater(
        preferences.defaultCurrency(a),
        throwsA(isA<PlatformException>()),
      );
      expect(plugin.defaultEntries[preferenceKey(a)], 'AUD');
      await preferences.setDefaultCurrency(a, 'JPY');
      expect(await preferences.defaultCurrency(a), 'JPY');
      expect(plugin.wipes, isEmpty);
    });

    test('a deleted-account record is not read as "nothing pending" and is '
        'kept', () async {
      plugin.seed(recordKey, jsonEncode([a, b]), readable: false);
      final records = container.read(deletedAccountCleanupStoreProvider);
      await expectLater(records.pending(), throwsA(isA<PlatformException>()));
      await expectLater(records.add(a1), throwsA(isA<PlatformException>()));
      await expectLater(records.remove(a), throwsA(isA<PlatformException>()));
      expect(plugin.defaultEntries[recordKey], jsonEncode([a, b]));
      expect(plugin.wipes, isEmpty);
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

  group('on iOS, when a draft cannot be deleted', () {
    final failsWith = throwsA(
      isA<StateError>().having((e) => e.message, 'key', draftKey(a, 'g1')),
    );

    test('the other drafts are, the fence runs last, and the first error is '
        'thrown with its stack', () async {
      for (final group in ['g1', 'g2', 'g3', 'g4']) {
        plugin.seed(draftKey(a, group), draftJson(a, group));
      }
      plugin.seed(draftKey(b, 'g1'), draftJson(b, 'g1'));
      plugin.seed(operationsKey(a), '[]');
      final failing = FailingDeletes({draftKey(a, 'g1'), draftKey(a, 'g3')});
      final seen = <Set<String>>[];

      Object? error;
      StackTrace? stack;
      try {
        await SecureExpenseDraftStore(
          failing,
          android: false,
          flush: () async => seen.add(plugin.defaultEntries.keys.toSet()),
        ).deleteAccount(a);
      } catch (e, s) {
        error = e;
        stack = s;
      }

      expect(
        error,
        isA<StateError>().having((e) => e.message, 'key', draftKey(a, 'g1')),
      );
      expect('$stack', contains('FailingDeletes._refuse'));
      expect(failing.attempts, [
        for (final group in ['g1', 'g2', 'g3', 'g4']) draftKey(a, group),
      ]);
      expect(seen, [
        {
          draftKey(a, 'g1'),
          draftKey(a, 'g3'),
          draftKey(b, 'g1'),
          operationsKey(a),
        },
      ]);
    });

    test('and the fence fails too, the delete error is thrown', () async {
      plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'));
      var fences = 0;
      await expectLater(
        SecureExpenseDraftStore(
          FailingDeletes({draftKey(a, 'g1')}),
          android: false,
          flush: () async {
            fences++;
            throw StateError('fence');
          },
        ).deleteAccount(a),
        failsWith,
      );
      expect(fences, 1);
    });
  });

  test('on iOS, a failing fence alone fails the clear', () async {
    plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'));
    await expectLater(
      drafts(
        android: false,
        flush: () async => throw StateError('fence'),
      ).deleteAccount(a),
      throwsA(isA<StateError>().having((e) => e.message, 'message', 'fence')),
    );
    expect(plugin.defaultEntries, isEmpty);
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

    // Escalated, not decided: with the record unreadable, a confirmed
    // deletion clears the account's data but can never report success, and
    // the start-up cleanup of every recorded account stops. This pins what
    // the code does today; it is not a requirement.
    test('with an undecryptable record, a confirmed deletion reports failure '
        'every time and the record stays', () async {
      plugin.seed(recordKey, jsonEncode([a]), readable: false);
      final cleanup = DeletedAccountCleanup(
        records: records,
        operations: operations,
        drafts: drafts(),
        exports: ExportSharing(
          currentAccountId: () => null,
          temporaryDirectory: () async => temp,
        ),
        preferences: SecureDevicePreferences(storage),
      );
      expect(await cleanup.record(b), isFalse);
      expect(await cleanup.run(b), isFalse);
      expect(await cleanup.run(b), isFalse);
      await resume();
      expect(plugin.defaultEntries[recordKey], jsonEncode([a]));
      expect(plugin.unreadable, contains('${defaultPrefix}_$recordKey'));
      expect(plugin.wipes, [draftPrefix(b), draftPrefix(b)]);
      expect(await operations.read(b), isEmpty);
    });

    test('on iOS, keeps the record when one draft cannot be deleted, and the '
        'next start-up finishes the cleanup', () async {
      // The iOS branch lists the entries, which this model of Android cannot
      // do while one is unreadable.
      plugin.unreadable.clear();
      plugin.seed(draftKey(a, 'g1'), draftJson(a, 'g1'));
      final failing = FailingDeletes({draftKey(a, 'g0')});
      Future<void> resumeOnIos() => DeletedAccountCleanup(
        records: records,
        operations: operations,
        drafts: SecureExpenseDraftStore(
          failing,
          android: false,
          flush: noFlush,
        ),
        exports: ExportSharing(
          currentAccountId: () => null,
          temporaryDirectory: () async => temp,
        ),
        preferences: SecureDevicePreferences(storage),
      ).resumePending();

      await resumeOnIos();
      expect(await records.pending(), [a]);
      expect(plugin.defaultEntries, contains(draftKey(a, 'g0')));
      expect(plugin.defaultEntries, isNot(contains(draftKey(a, 'g1'))));

      failing.failing.clear();
      await resumeOnIos();
      expect(await records.pending(), isEmpty);
      expect(plugin.defaultEntries, isNot(contains(draftKey(a, 'g0'))));
      expect(plugin.defaultEntries, contains(draftKey(b, 'g0')));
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
