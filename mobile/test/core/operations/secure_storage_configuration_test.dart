import 'dart:convert';
import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/secure_storage_durability.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/expenses/data/expense_draft_store.dart';

import '../../fakes/android_secure_storage_plugin.dart';
import 'pending_financial_operations_test.dart' show TestTransport;

void main() => androidSecureStorageTests();

/// The production store over a model of the Android plugin (finding P1):
/// an unresolved request whose saved record cannot be decrypted must block
/// new requests, never read as "nothing pending".
void androidSecureStorageTests() {
  const a = 'account-a';
  const b = 'account-b';
  const g = 'group-1';
  String opsKey(String account) => 'oweloop.financial_operations.v1.$account';
  String stored(String key) =>
      '${AndroidSecureStoragePlugin.defaultPrefix}_$key';
  final unknownRecord = jsonEncode([
    {
      'version': 1,
      'id': 'earlier-op',
      'account_id': a,
      'type': 'expense',
      'group_id': g,
      'payload': {'p_group_id': g, 'p_description': 'Dinner', 'p_total': 1000},
      'status': 'unknown',
      'created_at': '2026-12-01T00:00:00.000Z',
      'result': null,
    },
  ]);
  // The user re-enters the expense with a changed description.
  const changedPayload = {
    'p_group_id': g,
    'p_description': 'Dinner!',
    'p_total': 1000,
  };

  group('over the Android secure storage plugin', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    late AndroidSecureStoragePlugin plugin;
    late ProviderContainer container;
    late TestTransport transport;

    setUp(() {
      plugin = AndroidSecureStoragePlugin()..install();
      addTearDown(plugin.uninstall);
      container = ProviderContainer();
      addTearDown(container.dispose);
      transport = TestTransport();
    });

    FinancialOperationStore opsStore() =>
        container.read(financialOperationStoreProvider);
    PendingFinancialOperations operations() => PendingFinancialOperations(
      store: opsStore(),
      transport: transport,
      currentAccountId: () => a,
    );
    Future<Map<String, dynamic>> submitChanged() => operations().execute(
      type: 'expense',
      groupId: g,
      payload: changedPayload,
    );
    final failsClosed = throwsA(
      isA<FinancialOperationException>().having(
        (error) => error.message,
        'message',
        contains('No request was sent'),
      ),
    );

    test('the provider sends resetOnError false', () {
      final store =
          container.read(financialOperationStoreProvider)
              as SecureFinancialOperationStore;
      expect(store.storage.aOptions.params['resetOnError'], 'false');
      expect(identical(store.storage, appSecureStorage), isTrue);
    });

    // Control: the guard below also blocks a readable record, so a test that
    // sees the block on an unreadable one is not seeing a broken instrument.
    test('a readable unknown record blocks a changed re-entry', () async {
      plugin.seed(opsKey(a), unknownRecord);
      await expectLater(
        submitChanged(),
        throwsA(isA<FinancialOperationException>()),
      );
      expect(transport.ids, isEmpty);
      expect(plugin.stored[stored(opsKey(a))], unknownRecord);
    });

    test('an undecryptable unknown record fails closed: no request is sent '
        'and the record is kept as it was', () async {
      plugin.seed(opsKey(a), unknownRecord, readable: false);
      await expectLater(submitChanged(), failsClosed);
      expect(transport.ids, isEmpty);
      expect(plugin.stored[stored(opsKey(a))], unknownRecord);
      expect(plugin.unreadable, contains(stored(opsKey(a))));
      expect(plugin.wipes, isEmpty);
    });

    test('loading Pending submissions reports an undecryptable record as an '
        'error, not as an empty list', () async {
      plugin.seed(opsKey(a), unknownRecord, readable: false);
      await expectLater(operations().load(), failsClosed);
      expect(plugin.stored[stored(opsKey(a))], unknownRecord);
    });

    test(
      'a retry or status check of the earlier request fails closed too',
      () async {
        plugin.seed(opsKey(a), unknownRecord, readable: false);
        await expectLater(operations().retry('earlier-op'), failsClosed);
        await expectLater(operations().reconcile('earlier-op'), failsClosed);
        expect(transport.ids, isEmpty);
        expect(plugin.stored[stored(opsKey(a))], unknownRecord);
      },
    );

    // The four stores share the one native object; whichever touches it
    // first binds resetOnError for the process.
    final firstTouchers = <String, Future<Object?> Function(ProviderContainer)>{
      'deleted-account cleanup (app start-up)': (c) =>
          c.read(deletedAccountCleanupStoreProvider).pending(),
      'device preferences (settings, create group)': (c) =>
          c.read(devicePreferencesProvider).defaultCurrency(b),
      'expense drafts (restore)': (c) =>
          c.read(expenseDraftStoreProvider).read(b, g),
      'financial operations (another account)': (c) =>
          c.read(financialOperationStoreProvider).read(b),
    };
    for (final entry in firstTouchers.entries) {
      test('after ${entry.key} initialises the shared object first, an '
          'undecryptable record still fails closed', () async {
        await entry.value(container);
        expect(plugin.initialised, [
          'FlutterSecureStorage|${AndroidSecureStoragePlugin.defaultPrefix}',
        ]);
        plugin.seed(opsKey(a), unknownRecord, readable: false);
        await expectLater(submitChanged(), failsClosed);
        expect(transport.ids, isEmpty);
        expect(plugin.stored[stored(opsKey(a))], unknownRecord);
      });
    }

    test('a process that a reset-on construction initialised wipes the '
        'record; after a restart, the production stores fail closed', () async {
      plugin.seed(opsKey(a), unknownRecord, readable: false);
      plugin.seed(opsKey(b), unknownRecord, readable: false);
      // Process 1: something constructed with the plugin's defaults touches
      // the shared object first (as every store did before this fix).
      await const FlutterSecureStorage().read(key: 'oweloop.other');
      // Control: the binding is process-wide, so even the production store
      // now deletes an undecryptable record and reads it as empty.
      expect(await opsStore().read(b), isEmpty);
      expect(plugin.stored.containsKey(stored(opsKey(b))), isFalse);

      plugin.restart();
      // Process 2: the production stores initialise the object.
      await container.read(devicePreferencesProvider).defaultCurrency(b);
      await expectLater(submitChanged(), failsClosed);
      expect(transport.ids, isEmpty);
      expect(plugin.stored[stored(opsKey(a))], unknownRecord);
    });

    test('when the shared object cannot initialise, nothing is sent and '
        'nothing is deleted (no recovery path yet: escalated)', () async {
      plugin.seed(opsKey(a), unknownRecord);
      plugin.failInitialise.add(AndroidSecureStoragePlugin.defaultPrefix);
      await expectLater(submitChanged(), failsClosed);
      await expectLater(operations().load(), failsClosed);
      expect(transport.ids, isEmpty);
      expect(plugin.stored[stored(opsKey(a))], unknownRecord);
      expect(plugin.unreadable, isEmpty);
      expect(plugin.wipes, isEmpty);
    });
  });

  group('secure storage construction (drift guard)', () {
    final construction = RegExp(r'\bFlutterSecureStorage\s*\(');
    Map<String, int> constructions(String directory) => {
      for (final file in Directory(directory).listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          file.path.replaceAll(r'\', '/'): construction
              .allMatches(file.readAsStringSync())
              .length,
    }..removeWhere((_, count) => count == 0);

    test('lib/ constructs FlutterSecureStorage exactly once, in the shared '
        'configuration', () {
      final found = constructions('lib');
      // The scan finds the shared construction, so an empty result would be
      // a broken scan, not a clean tree.
      expect(found, {'lib/core/operations/secure_storage_durability.dart': 1});
    });

    test('the native probes use the shared configuration', () {
      expect(constructions('integration_test'), isEmpty);
      expect(
        File('integration_test/recovery_probe_app.dart').readAsStringSync(),
        contains('appSecureStorage'),
      );
      expect(
        File('integration_test/draft_recovery_probe.dart').readAsStringSync(),
        contains('appSecureStorage'),
      );
    });

    test('the shared configuration changes resetOnError and nothing else', () {
      const defaults = FlutterSecureStorage();
      expect({
        ...appSecureStorage.aOptions.params,
        'resetOnError': 'true',
      }, defaults.aOptions.params);
      expect(appSecureStorage.aOptions.params['resetOnError'], 'false');
      expect(appSecureStorage.iOptions.params, defaults.iOptions.params);
      expect(appSecureStorage.mOptions.params, defaults.mOptions.params);
      expect(appSecureStorage.lOptions.params, defaults.lOptions.params);
      expect(appSecureStorage.wOptions.params, defaults.wOptions.params);
      expect(appSecureStorage.webOptions.params, defaults.webOptions.params);
    });

    // P1: the store shares the default Android storage object with the
    // financial records, so it must not be the construction that binds
    // resetOnError on. Its behaviour over an undecryptable record is in
    // expense_draft_store_test.dart, which runs over the plugin model.
    test('the provider sends resetOnError false', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final store =
          container.read(deletedAccountCleanupStoreProvider)
              as SecureDeletedAccountCleanupStore;
      expect(store.storage.aOptions.params['resetOnError'], 'false');
    });

    // Other ways to reach the shared native object with other options: a
    // per-call or tear-off construction, or a resetOnError that is not off.
    Map<String, int> matches(String directory, RegExp pattern) => {
      for (final file in Directory(directory).listSync(recursive: true))
        if (file is File && file.path.endsWith('.dart'))
          file.path.replaceAll(r'\', '/'): pattern
              .allMatches(file.readAsStringSync())
              .length,
    }..removeWhere((_, count) => count == 0);
    const shared = 'lib/core/operations/secure_storage_durability.dart';

    test('only the shared configuration constructs AndroidOptions', () {
      final options = RegExp(r'\bAndroidOptions\s*[(.]');
      // The shared construction is found, so the scan is not empty by
      // accident.
      expect(matches('lib', options), {shared: 1});
      expect(matches('integration_test', options), isEmpty);
    });

    test('nothing tears off the FlutterSecureStorage constructor', () {
      final tearOff = RegExp(r'\bFlutterSecureStorage\s*\.\s*new\b');
      expect(matches('lib', tearOff), isEmpty);
      expect(matches('integration_test', tearOff), isEmpty);
    });

    test('every resetOnError in lib/ and integration_test/ is false', () {
      final named = RegExp(r'\bresetOnError\s*:');
      final notFalse = RegExp(r'\bresetOnError\s*:(?!\s*false\b)');
      // Control: the shared configuration and the draft-prefix copyWith both
      // name it, so a scan that finds nothing is broken.
      expect(matches('lib', named), {
        shared: 1,
        'lib/features/expenses/data/expense_draft_store.dart': 1,
      });
      expect(matches('lib', notFalse), isEmpty);
      // Control: the probes name the shared configuration, so the scan of
      // integration_test/ reads them.
      expect(
        matches('integration_test', RegExp(r'\bappSecureStorage\b')),
        contains('integration_test/recovery_probe_app.dart'),
      );
      expect(matches('integration_test', notFalse), isEmpty);
    });
  });
}
