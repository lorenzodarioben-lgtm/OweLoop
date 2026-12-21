import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/expenses/data/expense_draft_store.dart';

const a = 'account-a';
const b = 'account-b';
const c = 'account-c';
const _indexKey = 'oweloop.deleted_account_cleanup.v1';

enum Step { operations, drafts, exports, preferences }

/// What the account page does once the server confirms a deletion.
extension on DeletedAccountCleanup {
  Future<bool> deletionConfirmed(String accountId) async {
    await record(accountId);
    return run(accountId);
  }
}

/// Fails the steps [fails] names for an account, and otherwise uses the
/// real secure stores and export folder of [Device].
class _Failures {
  bool Function(Step step, String account) fails = (_, _) => false;
  void check(Step step, String account) {
    if (fails(step, account)) throw StateError('${step.name} unavailable');
  }
}

class _Operations implements FinancialOperationStore {
  _Operations(this.real, this.failures);
  final FinancialOperationStore real;
  final _Failures failures;

  /// The next write waits for this completer.
  Completer<void>? hold;
  final List<String> writes = [];

  @override
  Future<List<PendingFinancialOperation>> read(String accountId) =>
      real.read(accountId);
  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {
    writes.add(accountId);
    final pending = hold;
    hold = null;
    if (pending != null) await pending.future;
    failures.check(Step.operations, accountId);
    await real.write(accountId, operations);
  }
}

class _Drafts implements ExpenseDraftStore {
  _Drafts(this.real, this.failures);
  final ExpenseDraftStore real;
  final _Failures failures;
  @override
  Future<Map<String, dynamic>?> read(String accountId, String groupId) =>
      real.read(accountId, groupId);
  @override
  Future<void> write(String a, String g, Map<String, dynamic> f) =>
      real.write(a, g, f);
  @override
  Future<void> delete(String accountId, String groupId) =>
      real.delete(accountId, groupId);
  @override
  Future<void> deleteAccount(String accountId) async {
    failures.check(Step.drafts, accountId);
    await real.deleteAccount(accountId);
  }
}

class _Preferences implements DevicePreferences {
  _Preferences(this.real, this.failures);
  final DevicePreferences real;
  final _Failures failures;
  @override
  Future<String?> defaultCurrency(String accountId) =>
      real.defaultCurrency(accountId);
  @override
  Future<void> setDefaultCurrency(String accountId, String? currency) =>
      real.setDefaultCurrency(accountId, currency);
  @override
  Future<void> deleteAccount(String accountId) async {
    failures.check(Step.preferences, accountId);
    await real.deleteAccount(accountId);
  }
}

class _Exports extends ExportSharing {
  _Exports(Directory temp, this.failures)
    : super(currentAccountId: () => null, temporaryDirectory: () async => temp);
  final _Failures failures;
  @override
  Future<void> clearAccount(String account) async {
    failures.check(Step.exports, account);
    await super.clearAccount(account);
  }
}

/// Secure storage that records and refuses `readAll` and `deleteAll`: on
/// Android a failing `readAll` deletes every entry.
class _NoEnumeration extends FlutterSecureStorage {
  _NoEnumeration();
  final List<String> enumerations = [];
  @override
  Future<Map<String, String>> readAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    enumerations.add('readAll');
    throw StateError('readAll');
  }

  @override
  Future<void> deleteAll({
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) {
    enumerations.add('deleteAll');
    throw StateError('deleteAll');
  }
}

/// Secure storage that yields to the event loop before each read, write and
/// delete and records the call, so two unserialised read-modify-writes would
/// both read before either writes.
class _Yielding extends FlutterSecureStorage {
  _Yielding();
  final List<String> calls = [];
  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    calls.add('read');
    await Future<void>.delayed(Duration.zero);
    return super.read(key: key);
  }

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    calls.add('write');
    await Future<void>.delayed(Duration.zero);
    await super.write(key: key, value: value);
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    calls.add('delete');
    await Future<void>.delayed(Duration.zero);
    await super.delete(key: key);
  }
}

/// One device: secure storage and a temporary folder that outlive each
/// [cleanup] built over them, as a restart would.
class Device {
  Device(this.temp);
  final Directory temp;
  final storage = const FlutterSecureStorage();
  final failures = _Failures();
  final recordStorage = _NoEnumeration();
  late final records = SecureDeletedAccountCleanupStore(recordStorage);
  late final operations = _Operations(
    SecureFinancialOperationStore(storage),
    failures,
  );

  /// A new service, as built after an app start.
  DeletedAccountCleanup cleanup({DeletedAccountCleanupStore? records}) =>
      DeletedAccountCleanup(
        records: records ?? this.records,
        operations: operations,
        drafts: _Drafts(SecureExpenseDraftStore(storage), failures),
        exports: _Exports(temp, failures),
        preferences: _Preferences(SecureDevicePreferences(storage), failures),
      );

  File _export(String account) => File(
    '${temp.path}${Platform.pathSeparator}oweloop_exports'
    '${Platform.pathSeparator}$account${Platform.pathSeparator}'
    'oweloop-personal-data-1.json',
  );

  Future<void> seed(String account) async {
    await SecureFinancialOperationStore(storage).write(account, [
      PendingFinancialOperation(
        id: 'operation-$account',
        accountId: account,
        type: 'expense',
        groupId: 'group',
        payload: const {},
        status: FinancialOperationStatus.unknown,
        createdAt: DateTime.utc(2026),
      ),
    ]);
    await SecureExpenseDraftStore(
      storage,
    ).write(account, 'group', {'description': 'Rent'});
    await SecureDevicePreferences(storage).setDefaultCurrency(account, 'AUD');
    final file = _export(account);
    await file.parent.create(recursive: true);
    await file.writeAsString('{}');
  }

  /// The stores that still hold [account]'s data.
  Future<Set<Step>> held(String account) async => {
    if ((await SecureFinancialOperationStore(storage).read(account)).isNotEmpty)
      Step.operations,
    if (await SecureExpenseDraftStore(storage).read(account, 'group') != null)
      Step.drafts,
    if (await _export(account).exists()) Step.exports,
    if (await SecureDevicePreferences(storage).defaultCurrency(account) != null)
      Step.preferences,
  };
}

/// Records whose add or remove throws, delegating otherwise.
class _BrokenRecords implements DeletedAccountCleanupStore {
  _BrokenRecords(this.real, {this.failAdd = false, this.failRemove = false});
  final DeletedAccountCleanupStore real;
  final bool failAdd;
  final bool failRemove;
  @override
  Future<List<String>> pending() => real.pending();
  @override
  Future<void> add(String accountId) =>
      failAdd ? Future.error(StateError('add failed')) : real.add(accountId);
  @override
  Future<void> remove(String accountId) => failRemove
      ? Future.error(StateError('remove failed'))
      : real.remove(accountId);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory temp;
  late Device device;
  const all = {...Step.values};

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    temp = await Directory.systemTemp.createTemp('deleted_account_cleanup');
    device = Device(temp);
    await device.seed(a);
    await device.seed(b);
  });
  tearDown(() => temp.delete(recursive: true));

  test('a confirmed deletion clears every store of the account, keeps the '
      'other account and removes the record', () async {
    expect(await device.held(a), all);
    expect(await device.cleanup().deletionConfirmed(a), isTrue);
    expect(await device.held(a), isEmpty);
    expect(await device.held(b), all);
    expect(await device.records.pending(), isEmpty);
  });

  for (final step in Step.values) {
    test('a failing ${step.name} step keeps the record and the other steps '
        'run; the next start-up finishes the cleanup', () async {
      device.failures.fails = (s, account) => s == step;
      expect(await device.cleanup().deletionConfirmed(a), isFalse);
      expect(await device.held(a), {step});
      expect(await device.records.pending(), [a]);

      device.failures.fails = (_, _) => false;
      await device.cleanup().resumePending();
      expect(await device.held(a), isEmpty);
      expect(await device.held(b), all);
      expect(await device.records.pending(), isEmpty);
    });
  }

  test('two pending accounts are both resumed; one that still fails keeps '
      'only its own record', () async {
    await device.seed(c);
    device.failures.fails = (_, _) => true;
    expect(await device.cleanup().deletionConfirmed(a), isFalse);
    expect(await device.cleanup().deletionConfirmed(c), isFalse);
    expect(await device.records.pending(), [a, c]);

    device.failures.fails = (s, account) => account == c && s == Step.exports;
    await device.cleanup().resumePending();
    expect(await device.held(a), isEmpty);
    expect(await device.held(c), {Step.exports});
    expect(await device.held(b), all);
    expect(await device.records.pending(), [c]);
  });

  test('a start-up with no record touches no store', () async {
    await device.cleanup().resumePending();
    expect(device.operations.writes, isEmpty);
    expect(await device.held(a), all);
    expect(await device.held(b), all);
  });

  test(
    'a record that cannot be written still clears the account once',
    () async {
      final records = _BrokenRecords(device.records, failAdd: true);
      expect(
        await device.cleanup(records: records).deletionConfirmed(a),
        isTrue,
      );
      expect(await device.held(a), isEmpty);
      expect(await device.held(b), all);
      expect(await device.records.pending(), isEmpty);
    },
  );

  test('record reports whether the record is persisted and clears '
      'nothing', () async {
    final broken = _BrokenRecords(device.records, failAdd: true);
    expect(await device.cleanup(records: broken).record(a), isFalse);
    expect(await device.cleanup().record('$a.group'), isFalse);
    expect(await device.records.pending(), isEmpty);
    expect(await device.cleanup().record(a), isTrue);
    expect(await device.records.pending(), [a]);
    expect(device.operations.writes, isEmpty);
    expect(await device.held(a), all);
  });

  test('a record that cannot be removed stays for the next start-up', () async {
    final records = _BrokenRecords(device.records, failRemove: true);
    expect(
      await device.cleanup(records: records).deletionConfirmed(a),
      isFalse,
    );
    expect(await device.held(a), isEmpty);
    expect(await device.records.pending(), [a]);
    await device.cleanup().resumePending();
    expect(await device.records.pending(), isEmpty);
  });

  test(
    'an identifier that could match another account\'s keys is refused',
    () async {
      for (final account in ['', '$a.group', 'account/..', 'a' * 101]) {
        expect(await device.cleanup().deletionConfirmed(account), isFalse);
      }
      expect(device.operations.writes, isEmpty);
      // Control: an identifier the pattern accepts reaches the stores.
      expect(await device.cleanup().deletionConfirmed('account'), isTrue);
      expect(device.operations.writes, ['account']);
      expect(await device.held(a), all);
      expect(await device.held(b), all);
      expect(await device.records.pending(), isEmpty);
    },
  );

  test('runs for one account do not overlap', () async {
    final cleanup = device.cleanup();
    final hold = device.operations.hold = Completer<void>();
    final first = cleanup.deletionConfirmed(a);
    await pumpEventQueue();
    final second = cleanup.deletionConfirmed(a);
    await pumpEventQueue();
    expect(device.operations.writes, [a]);
    hold.complete();
    expect(await first, isTrue);
    expect(await second, isTrue);
    expect(device.operations.writes, [a, a]);
    expect(await device.records.pending(), isEmpty);
  });

  test('a malformed index entry is ignored and not resumed', () async {
    await device.storage.write(
      key: _indexKey,
      value: jsonEncode(['$a.', '', 5, 'account/..', c]),
    );
    expect(await device.records.pending(), [c]);
    await device.cleanup().resumePending();
    expect(device.operations.writes, [c]);
    expect(await device.held(a), all);
    expect(await device.records.pending(), isEmpty);
  });

  test(
    'finding pending records never enumerates or wipes secure storage',
    () async {
      device.failures.fails = (_, _) => true;
      expect(await device.cleanup().deletionConfirmed(a), isFalse);
      device.failures.fails = (_, _) => false;
      expect(await device.records.pending(), [a]);
      await device.cleanup().resumePending();
      expect(device.recordStorage.enumerations, isEmpty);
      expect(await device.held(a), isEmpty);
      expect(await device.held(b), all);
      expect(await device.records.pending(), isEmpty);
    },
  );

  test('createAppContainer resumes a pending cleanup', () async {
    await device.records.add(a);
    final container = createAppContainer(
      overrides: [
        deletedAccountCleanupStoreProvider.overrideWithValue(device.records),
        financialOperationStoreProvider.overrideWithValue(device.operations),
        expenseDraftStoreProvider.overrideWithValue(
          SecureExpenseDraftStore(device.storage),
        ),
        exportSharingProvider.overrideWithValue(
          _Exports(temp, device.failures),
        ),
        devicePreferencesProvider.overrideWithValue(
          SecureDevicePreferences(device.storage),
        ),
      ],
    );
    addTearDown(container.dispose);
    for (
      var i = 0;
      i < 100 && (await device.records.pending()).isNotEmpty;
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(await device.records.pending(), isEmpty);
    expect(await device.held(a), isEmpty);
    expect(await device.held(b), all);
  });

  group('secure record store', () {
    test('records survive a restart', () async {
      await device.records.add(c);
      await device.records.add(a);
      final restarted = SecureDeletedAccountCleanupStore(device.storage);
      expect(await restarted.pending(), [a, c]);
      await restarted.remove(c);
      expect(await device.records.pending(), [a]);
    });

    test('concurrent adds and removes for two accounts lose neither', () async {
      await Future.wait([device.records.add(a), device.records.add(c)]);
      expect(await device.records.pending(), [a, c]);
      await Future.wait([device.records.remove(a), device.records.add(b)]);
      expect(await device.records.pending(), [b, c]);
      await Future.wait([device.records.remove(b), device.records.remove(c)]);
      expect(await device.records.pending(), isEmpty);
      expect(await device.storage.containsKey(key: _indexKey), isFalse);
    });

    test('two separate stores over the same storage serialise their changes '
        'and lose neither', () async {
      final storage = _Yielding();
      Future<void> noFlush() async {}
      final first = SecureDeletedAccountCleanupStore(storage, flush: noFlush);
      final second = SecureDeletedAccountCleanupStore(storage, flush: noFlush);

      await Future.wait([first.add(a), second.add(c)]);
      expect(storage.calls, ['read', 'write', 'read', 'write']);
      expect(await first.pending(), [a, c]);

      await storage.write(key: _indexKey, value: jsonEncode([a, c]));
      storage.calls.clear();
      await Future.wait([first.remove(a), second.add(b)]);
      expect(storage.calls, ['read', 'write', 'read', 'write']);
      expect(await second.pending(), [b, c]);
    });

    test('a corrupt index does not throw, enumerate or wipe storage', () async {
      for (final value in ['not json', '{"a": 1}', '"text"']) {
        await device.storage.write(key: _indexKey, value: value);
        expect(await device.records.pending(), isEmpty);
        await device.cleanup().resumePending();
      }
      expect(device.recordStorage.enumerations, isEmpty);
      expect(device.operations.writes, isEmpty);
      expect(await device.held(a), all);
      await device.records.add(a);
      expect(await device.records.pending(), [a]);
    });

    test('an invalid identifier is not recorded', () async {
      await expectLater(device.records.add('$a.group'), throwsFormatException);
      expect(await device.records.pending(), isEmpty);
    });

    test('add fences after writing; remove fences before deleting, and a '
        'failed fence keeps the record', () async {
      final seen = <String>[];
      var fail = false;
      final records = SecureDeletedAccountCleanupStore(
        device.storage,
        flush: () async {
          final index = await device.storage.read(key: _indexKey);
          final present =
              index != null && (jsonDecode(index) as List).contains(a);
          seen.add(present ? 'present' : 'absent');
          if (fail) throw StateError('disk failure');
        },
      );
      await records.add(a);
      expect(seen, ['present']);
      fail = true;
      await expectLater(records.remove(a), throwsStateError);
      expect(seen, ['present', 'present']);
      expect(await records.pending(), [a]);
      fail = false;
      await records.remove(a);
      expect(seen, ['present', 'present', 'present']);
      expect(await records.pending(), isEmpty);
    });
  });
}
