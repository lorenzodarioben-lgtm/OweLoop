import 'dart:async';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class MemoryStore implements FinancialOperationStore {
  final Map<String, String> data = {};
  bool failWrite = false;
  bool Function(List<PendingFinancialOperation> operations)? failWriteWhen;
  void Function(List<PendingFinancialOperation> operations)? onWrite;
  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async =>
      ((jsonDecode(data[accountId] ?? '[]')) as List)
          .map(
            (dynamic value) => PendingFinancialOperation.fromJson(
              Map<String, dynamic>.from(value as Map),
            ),
          )
          .toList();
  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {
    if (failWrite || (failWriteWhen?.call(operations) ?? false)) {
      throw StateError('storage unavailable');
    }
    data[accountId] = jsonEncode(
      operations.map((operation) => operation.toJson()).toList(),
    );
    onWrite?.call(operations);
  }
}

class DelayedReadStore extends MemoryStore {
  Completer<void>? readStarted, releaseRead;
  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async {
    final snapshot = await super.read(accountId);
    final release = releaseRead;
    if (release != null) {
      releaseRead = null;
      readStarted!.complete();
      await release.future;
    }
    return snapshot;
  }
}

class TestTransport implements FinancialOperationTransport {
  final List<String> ids = [];
  final Map<String, Map<String, dynamic>> committed = {};
  bool loseResponse = false;
  bool reject = false;
  Completer<void>? blocker;
  @override
  Future<Map<String, dynamic>> submit(
    String type,
    Map<String, dynamic> payload,
    String operationId,
  ) async {
    ids.add(operationId);
    if (blocker != null) await blocker!.future;
    if (reject) throw const FormatException('rejected');
    final result = committed.putIfAbsent(
      operationId,
      () => {
        'id': 'record-${committed.length}',
        'group_id': payload['p_group_id'],
        'operation_type': type,
      },
    );
    if (loseResponse) throw TimeoutException('response lost after commit');
    return result;
  }

  @override
  Future<Map<String, dynamic>?> lookup(String operationId) async =>
      committed[operationId];
  @override
  bool isDefinitiveRejection(Object error) => error is FormatException;
}

void main() {
  late MemoryStore store;
  late TestTransport transport;
  String? account;
  PendingFinancialOperations service() => PendingFinancialOperations(
    store: store,
    transport: transport,
    currentAccountId: () => account,
  );
  const payload = {
    'p_group_id': 'group',
    'p_description': 'Dinner',
    'p_total_amount_minor': 100,
  };
  setUp(() {
    store = MemoryStore();
    transport = TestTransport();
    account = 'account-a';
  });
  for (final recover in ['reconcile', 'retry']) {
    test(
      '$recover locks before storage read and preserves other requests',
      () async {
        final delayed = DelayedReadStore();
        store = delayed;
        transport.loseResponse = true;
        final operations = service();
        await expectLater(
          operations.execute(
            type: 'expense',
            groupId: 'group',
            payload: payload,
          ),
          throwsA(isA<FinancialOperationException>()),
        );
        final original = (await operations.load()).single;
        final release = Completer<void>();
        delayed.readStarted = Completer<void>();
        delayed.releaseRead = release;
        transport.loseResponse = false;
        final recovery = recover == 'reconcile'
            ? operations.reconcile(original.id)
            : operations.retry(original.id);
        await delayed.readStarted!.future;
        await expectLater(
          operations.execute(
            type: 'expense',
            groupId: 'other',
            payload: {...payload, 'p_group_id': 'other'},
          ),
          throwsA(isA<FinancialOperationException>()),
        );
        await expectLater(
          operations.reconcile(original.id),
          throwsA(isA<FinancialOperationException>()),
        );
        release.complete();
        await recovery;
        expect(transport.ids.toSet(), {original.id});
        expect(transport.committed, hasLength(1));
        expect(
          (await operations.load()).single.status,
          FinancialOperationStatus.confirmed,
        );
        // The lock is released after completion, so a later independent request works.
        await operations.execute(
          type: 'expense',
          groupId: 'other',
          payload: {...payload, 'p_group_id': 'other'},
        );
        expect(await operations.load(), hasLength(2));
      },
    );
  }
  test(
    'storage read failure releases the account lock without sending',
    () async {
      final operations = service();
      store.data['account-a'] = 'corrupt';
      await expectLater(operations.reconcile('missing'), throwsFormatException);
      store.data.clear();
      await operations.execute(
        type: 'expense',
        groupId: 'group',
        payload: payload,
      );
      expect(transport.ids, hasLength(1));
    },
  );
  test('proxy and malformed success responses remain uncertain', () {
    final client = SupabaseClient('http://localhost:60421', 'public-test-key');
    addTearDown(client.dispose);
    final adapter = SupabaseFinancialOperationTransport(client);
    for (final code in ['200', '502', '503', '406', 'PGRST116', 'PGRST000']) {
      expect(
        adapter.isDefinitiveRejection(
          PostgrestException(message: 'response', code: code),
        ),
        isFalse,
        reason: code,
      );
    }
    for (final code in ['P0001', '42501', '23514', '22003', '40001', '40P01']) {
      expect(
        adapter.isDefinitiveRejection(
          PostgrestException(message: 'rejected', code: code),
        ),
        isTrue,
        reason: code,
      );
    }
  });
  test(
    'rejected retry never erases an earlier committed unknown outcome',
    () async {
      transport.loseResponse = true;
      await expectLater(
        service().execute(type: 'expense', groupId: 'group', payload: payload),
        throwsA(isA<FinancialOperationException>()),
      );
      final saved = (await service().load()).single;
      transport.loseResponse = false;
      transport.reject = true;
      await expectLater(
        service().retry(saved.id),
        throwsA(isA<FinancialOperationException>()),
      );
      expect((await service().load()).single.unresolved, isTrue);
      await expectLater(
        service().execute(
          type: 'expense',
          groupId: 'group',
          payload: {...payload, 'p_description': 'Different'},
        ),
        throwsA(isA<FinancialOperationException>()),
      );
      expect(transport.ids.toSet(), {saved.id});
      expect(await service().reconcile(saved.id), isTrue);
      expect(
        (await service().load()).single.status,
        FinancialOperationStatus.confirmed,
      );
    },
  );
  test(
    'lost response after commit survives restart and reconciles once',
    () async {
      transport.loseResponse = true;
      await expectLater(
        service().execute(type: 'expense', groupId: 'group', payload: payload),
        throwsA(isA<FinancialOperationException>()),
      );
      final restored = service();
      final pending = (await restored.load()).single;
      expect(pending.status, FinancialOperationStatus.unknown);
      expect(await restored.reconcile(pending.id), isTrue);
      expect(
        (await restored.load()).single.status,
        FinancialOperationStatus.confirmed,
      );
      expect(transport.committed, hasLength(1));
    },
  );
  test(
    'explicit retry uses original identity and cannot duplicate the commit',
    () async {
      transport.loseResponse = true;
      await expectLater(
        service().execute(type: 'expense', groupId: 'group', payload: payload),
        throwsA(isA<FinancialOperationException>()),
      );
      transport.loseResponse = false;
      final restarted = service();
      await restarted.retry((await restarted.load()).single.id);
      expect(transport.ids.toSet(), hasLength(1));
      expect(transport.committed, hasLength(1));
    },
  );
  test(
    'unknown outcome prevents modified request and remains account scoped',
    () async {
      transport.loseResponse = true;
      await expectLater(
        service().execute(type: 'expense', groupId: 'group', payload: payload),
        throwsA(isA<FinancialOperationException>()),
      );
      await expectLater(
        service().execute(
          type: 'expense',
          groupId: 'group',
          payload: {...payload, 'p_description': 'Different'},
        ),
        throwsA(isA<FinancialOperationException>()),
      );
      expect(transport.ids, hasLength(1));
      account = 'account-b';
      expect(await service().load(), isEmpty);
      account = 'account-a';
      expect(await service().load(), hasLength(1));
    },
  );
  test('failed local persistence never sends a financial request', () async {
    store.failWrite = true;
    await expectLater(
      service().execute(type: 'expense', groupId: 'group', payload: payload),
      throwsStateError,
    );
    expect(transport.ids, isEmpty);
  });
  test(
    'rapid submissions are guarded and pending is persisted before send',
    () async {
      transport.blocker = Completer<void>();
      final operations = service();
      final first = operations.execute(
        type: 'expense',
        groupId: 'group',
        payload: payload,
      );
      await Future<void>.delayed(Duration.zero);
      expect(
        (await store.read('account-a')).single.status,
        FinancialOperationStatus.pending,
      );
      await expectLater(
        operations.execute(type: 'expense', groupId: 'group', payload: payload),
        throwsA(isA<FinancialOperationException>()),
      );
      transport.blocker!.complete();
      await first;
      expect(transport.ids, hasLength(1));
    },
  );
  test('only an authoritative rejection permits a new operation', () async {
    transport.reject = true;
    await expectLater(
      service().execute(type: 'expense', groupId: 'group', payload: payload),
      throwsFormatException,
    );
    expect(
      (await service().load()).single.status,
      FinancialOperationStatus.rejected,
    );
    transport.reject = false;
    await service().execute(
      type: 'expense',
      groupId: 'group',
      payload: payload,
    );
    expect(transport.ids.toSet(), hasLength(2));
  });
  test(
    'empty lookup never turns an uncertain result into a rejection',
    () async {
      transport.blocker = Completer<void>();
      final operations = PendingFinancialOperations(
        store: store,
        transport: transport,
        currentAccountId: () => account,
        requestTimeout: const Duration(milliseconds: 5),
      );
      await expectLater(
        operations.execute(
          type: 'settlement',
          groupId: 'group',
          payload: payload,
        ),
        throwsA(isA<FinancialOperationException>()),
      );
      final pending = (await operations.load()).single;
      expect(await operations.reconcile(pending.id), isFalse);
      expect((await operations.load()).single.unresolved, isTrue);
      transport.blocker!.complete();
    },
  );
  test(
    'a confirmed form identity is replayed locally until navigation finishes',
    () async {
      final operations = service();
      await operations.execute(
        type: 'expense',
        groupId: 'group',
        payload: payload,
        requestedOperationId: 'same-form',
      );
      await operations.execute(
        type: 'expense',
        groupId: 'group',
        payload: payload,
        requestedOperationId: 'same-form',
      );
      expect(transport.ids, hasLength(1));
      await operations.execute(
        type: 'expense',
        groupId: 'group',
        payload: payload,
        requestedOperationId: 'new-form',
      );
      expect(transport.ids, hasLength(2));
    },
  );
  bool hasConfirmed(List<PendingFinancialOperation> written) => written.any(
    (operation) => operation.status == FinancialOperationStatus.confirmed,
  );
  // For the retry path, leave one unknown outcome to retry; returns its ID.
  Future<String?> prepare(
    String path,
    PendingFinancialOperations operations,
  ) async {
    if (path != 'retry') return null;
    transport.loseResponse = true;
    await expectLater(
      operations.execute(type: 'expense', groupId: 'group', payload: payload),
      throwsA(isA<FinancialOperationException>()),
    );
    transport.loseResponse = false;
    final saved = (await operations.load()).single;
    expect(saved.status, FinancialOperationStatus.unknown);
    return saved.id;
  }

  Future<void> submit(
    String path,
    PendingFinancialOperations operations,
    String? retryId,
  ) => path == 'retry'
      ? operations.retry(retryId!)
      : operations.execute(type: 'expense', groupId: 'group', payload: payload);
  const sessionChanged =
      'Your session changed. Sign in to the original account to recover this submission.';
  const outcomeUnknown =
      'The outcome is not confirmed. Your request is saved. Open Pending submissions to check or retry the same request safely.';
  Matcher failsWith(String message) => throwsA(
    isA<FinancialOperationException>().having(
      (error) => error.message,
      'message',
      message,
    ),
  );
  for (final path in ['execute', 'retry']) {
    for (final next in ['account-b', null]) {
      test('$path in flight confirms under A when session is $next', () async {
        final operations = service();
        final retryId = await prepare(path, operations);
        final sendsBefore = transport.ids.length;
        final blocker = transport.blocker = Completer<void>();
        final outcome = expectLater(
          submit(path, operations, retryId),
          failsWith(sessionChanged),
        );
        await Future<void>.delayed(Duration.zero);
        // The send is held in flight before the session changes.
        expect(transport.ids, hasLength(sendsBefore + 1));
        account = next;
        blocker.complete();
        await outcome;
        expect(transport.ids, hasLength(sendsBefore + 1));
        expect(transport.committed, hasLength(1));
        expect(store.data.keys, ['account-a']);
        final saved = (await store.read('account-a')).single;
        expect(saved.id, transport.committed.keys.single);
        expect(saved.status, FinancialOperationStatus.confirmed);
        expect(saved.result, transport.committed.values.single);
      });
      test('$path never sends when session is $next after the write', () async {
        final operations = service();
        final retryId = await prepare(path, operations);
        final sendsBefore = transport.ids.length;
        store.onWrite = (_) => account = next;
        await expectLater(
          submit(path, operations, retryId),
          failsWith(sessionChanged),
        );
        expect(transport.ids, hasLength(sendsBefore));
        expect(store.data.keys, ['account-a']);
        // A retry keeps its earlier uncertainty; a new request was never sent.
        expect(
          (await store.read('account-a')).single.status,
          path == 'retry'
              ? FinancialOperationStatus.unknown
              : FinancialOperationStatus.pending,
        );
      });
    }
    test(
      '$path keeps a confirmed outcome when the session changes after the save',
      () async {
        final operations = service();
        final retryId = await prepare(path, operations);
        final sendsBefore = transport.ids.length;
        // Every earlier guard sees account A: the switch happens only once the
        // confirmed outcome is durably written.
        var switched = false;
        store.onWrite = (written) {
          if (!switched && hasConfirmed(written)) {
            switched = true;
            account = 'account-b';
          }
        };
        await expectLater(
          submit(path, operations, retryId),
          failsWith(sessionChanged),
        );
        expect(switched, isTrue);
        expect(transport.ids, hasLength(sendsBefore + 1));
        expect(transport.committed, hasLength(1));
        final saved = (await store.read('account-a')).single;
        expect(saved.id, transport.committed.keys.single);
        expect(saved.status, FinancialOperationStatus.confirmed);
        expect(saved.result, transport.committed.values.single);
        // Back on account A, a different expense in the same group is not
        // blocked by a stale unknown outcome.
        store.onWrite = null;
        account = 'account-a';
        await operations.execute(
          type: 'expense',
          groupId: 'group',
          payload: {...payload, 'p_description': 'Different'},
        );
        expect(transport.committed, hasLength(2));
      },
    );
    final verb = path == 'retry' ? 'keeps' : 'records';
    test('$path $verb unknown when storage fails after the commit', () async {
      final operations = service();
      final retryId = await prepare(path, operations);
      final sendsBefore = transport.ids.length;
      store.failWriteWhen = hasConfirmed;
      await expectLater(
        submit(path, operations, retryId),
        failsWith(outcomeUnknown),
      );
      expect(transport.ids, hasLength(sendsBefore + 1));
      expect(transport.committed, hasLength(1));
      final saved = (await store.read('account-a')).single;
      expect(saved.status, FinancialOperationStatus.unknown);
      expect(saved.result, isNull);
      store.failWriteWhen = null;
      expect(await operations.reconcile(saved.id), isTrue);
      expect(
        (await store.read('account-a')).single.status,
        FinancialOperationStatus.confirmed,
      );
      expect(transport.committed, hasLength(1));
    });
  }
}
