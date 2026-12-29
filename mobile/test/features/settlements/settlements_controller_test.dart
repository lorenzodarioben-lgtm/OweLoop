import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/history_page.dart';
import 'package:oweloop/features/expenses/domain/exact_money.dart';
import 'package:oweloop/features/settlements/data/settlements_repository.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';
import 'package:oweloop/features/settlements/state/settlements_controller.dart';
import 'package:oweloop/features/settlements/state/settlements_state.dart';

import '../../fakes/settlements_fakes.dart';

typedef _Page = HistoryPage<SettlementRecord>;

/// Pages and voids that wait until the test answers them.
class _HeldHistory extends FakeSettlementsRepository
    implements PagedSettlementsRepository {
  final List<
    ({
      HistoryCursor? before,
      SettlementHistoryFilter filter,
      Completer<_Page> answer,
    })
  >
  pages = [];
  final List<Completer<void>> voids = [];

  @override
  Future<_Page> loadSettlementPage({
    required String groupId,
    required String currencyCode,
    HistoryCursor? before,
    SettlementHistoryFilter filter = const SettlementHistoryFilter(),
  }) {
    final answer = Completer<_Page>();
    pages.add((before: before, filter: filter, answer: answer));
    return answer.future;
  }

  @override
  Future<SettlementRecord> voidSettlement({
    required String settlementId,
    required String groupId,
    required String currencyCode,
  }) async {
    final answer = Completer<void>();
    voids.add(answer);
    await answer.future;
    return testVoidedSettlement;
  }
}

SettlementRecord _row(String id, {bool voided = false}) => SettlementRecord(
  id: id,
  groupId: 'group-1',
  payingMemberId: 'member-a',
  payingMemberName: 'Taylor',
  receivingMemberId: 'member-b',
  receivingMemberName: 'Morgan',
  amount: testSettlement.amount,
  settledAt: testSettlement.settledAt,
  isVoided: voided,
);

final _older = HistoryCursor(
  occurredAt: DateTime.utc(2026),
  createdAt: DateTime.utc(2026),
  id: 'old',
);

/// A failure that says nothing about whether the server voided the record.
final _lost = TimeoutException('response lost');
const _lostMessage = 'Something went wrong. Please try again.';

void main() {
  test('loads, records, and voids settlement history', () async {
    final repository = FakeSettlementsRepository()
      ..settlements = [testSettlement];
    final history = SettlementHistoryController(
      groupId: 'group-1',
      currencyCode: 'AUD',
      repository: repository,
    );
    final creation = SettlementCreationController(repository);

    await history.load();
    expect(history.state.status, SettlementHistoryStatus.ready);
    expect(history.state.settlements, [testSettlement]);

    final created = await creation.record(
      SettlementCreationInput(
        groupId: 'group-1',
        payingMemberId: 'member-a',
        receivingMemberId: 'member-b',
        amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 1250),
        settledAt: DateTime.utc(2026, 8, 1, 12),
        operationId: '00000000-0000-4000-8000-000000000001',
      ),
    );
    expect(created, testSettlement);
    expect(repository.lastInput?.amount.minorUnits, 1250);

    expect(await history.voidSettlement(testSettlement.id), isTrue);
    expect(history.state.settlements.single.isVoided, isTrue);
  });

  test('maps settlement failures and clears private state', () async {
    final repository = FakeSettlementsRepository()
      ..recordError = const SettlementsRepositoryException(
        'Settlement amount must be greater than zero',
      );
    final controller = SettlementCreationController(repository);

    final result = await controller.record(
      SettlementCreationInput(
        groupId: 'group-1',
        payingMemberId: 'member-a',
        receivingMemberId: 'member-b',
        amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 0),
        settledAt: DateTime.utc(2026, 8, 1),
        operationId: '00000000-0000-4000-8000-000000000002',
      ),
    );

    expect(result, isNull);
    expect(controller.state.errorMessage, 'Enter a valid positive amount.');
    controller.clear();
    expect(controller.state.errorMessage, isNull);
  });

  group('a void', () {
    late _HeldHistory repository;
    late SettlementHistoryController history;
    var notified = 0;

    List<String> ids() => [
      for (final entry in history.state.settlements) entry.id,
    ];

    /// Answers the latest page request.
    Future<void> answer(List<SettlementRecord> rows, {bool more = false}) {
      repository.pages.last.answer.complete(
        HistoryPage(items: rows, next: more ? _older : null),
      );
      return pumpEventQueue();
    }

    Future<void> refusePage() {
      repository.pages.last.answer.completeError(
        const SettlementsRepositoryException('Group is unavailable'),
      );
      return pumpEventQueue();
    }

    Future<void> endVoid({required bool fails}) {
      fails
          ? repository.voids.last.completeError(_lost)
          : repository.voids.last.complete();
      return pumpEventQueue();
    }

    setUp(() async {
      repository = _HeldHistory();
      history = SettlementHistoryController(
        groupId: 'group-1',
        currencyCode: 'AUD',
        repository: repository,
      );
      unawaited(history.load());
      await answer([_row('a'), _row('b')], more: true);
      expect(ids(), ['a', 'b']);
      notified = 0;
      history.addListener(() => notified++);
    });

    test('that fails reloads the history and keeps its message', () async {
      final result = history.voidSettlement('a');
      await endVoid(fails: true);
      expect(repository.pages, hasLength(2));
      expect(history.state.errorMessage, _lostMessage);
      await answer([_row('new'), _row('a'), _row('b')]);
      expect(ids(), ['new', 'a', 'b']);
      expect(history.state.status, SettlementHistoryStatus.ready);
      expect(history.state.errorMessage, _lostMessage);
      expect(history.state.voidingSettlementId, isNull);
      expect(await result, isFalse);
    });

    test('that failed here but reached the server shows as voided and '
        'reports that balances may have changed', () async {
      final result = history.voidSettlement('a');
      await endVoid(fails: true);
      await answer([_row('a', voided: true), _row('b')]);
      expect(history.state.settlements.first.isVoided, isTrue);
      expect(history.state.errorMessage, isNull);
      expect(await result, isTrue);
    });

    test('that fails keeps its message, the rows and older pages when the '
        'reload fails too', () async {
      final result = history.voidSettlement('a');
      await endVoid(fails: true);
      await refusePage();
      expect(history.state.status, SettlementHistoryStatus.error);
      expect(history.state.errorMessage, _lostMessage);
      expect(ids(), ['a', 'b']);
      expect(history.state.hasMore, isTrue);
      expect(history.state.voidingSettlementId, isNull);
      // Nothing shows whether it was voided.
      expect(await result, isTrue);
    });

    test('that succeeds shows a failed reload as its own error', () async {
      final result = history.voidSettlement('a');
      await endVoid(fails: false);
      await refusePage();
      expect(
        history.state.errorMessage,
        'This group or settlement is unavailable.',
      );
      expect(await result, isTrue);
    });

    test('leaves its message to a background reload, and a refresh clears '
        'it', () async {
      unawaited(history.voidSettlement('a'));
      await endVoid(fails: true);
      await answer([_row('a')]);
      unawaited(history.reload());
      expect(history.state.errorMessage, _lostMessage);
      await answer([_row('new'), _row('a')]);
      expect(ids(), ['new', 'a']);
      expect(history.state.errorMessage, _lostMessage);
      unawaited(history.refresh());
      expect(history.state.errorMessage, isNull);
      await answer([_row('a')]);
      expect(history.state.errorMessage, isNull);
    });

    test('that fails loses its message to older rows and to the next '
        'void', () async {
      for (final act in <Future<void> Function()>[
        () => history.loadMore(),
        () => history.voidSettlement('b'),
      ]) {
        unawaited(history.voidSettlement('a'));
        await endVoid(fails: true);
        await answer([_row('a'), _row('b'), _row('c')], more: true);
        expect(history.state.errorMessage, _lostMessage);
        unawaited(act());
        unawaited(history.reload());
        expect(history.state.errorMessage, isNull);
        await answer([_row('a'), _row('b'), _row('c')]);
        expect(history.state.errorMessage, isNull);
      }
    });

    test('leaves no message for the next session', () async {
      unawaited(history.voidSettlement('a'));
      await endVoid(fails: true);
      history.clear();
      unawaited(history.reload());
      await answer([_row('b')]);
      expect(history.state.errorMessage, isNull);
    });

    test('in flight stays in flight when a refresh fails', () async {
      unawaited(history.voidSettlement('a'));
      unawaited(history.refresh());
      await refusePage();
      expect(history.state.status, SettlementHistoryStatus.error);
      expect(history.state.voidingSettlementId, 'a');
      expect(await history.voidSettlement('b'), isFalse);
      expect(repository.voids, hasLength(1));
    });

    test('that fails reports that balances may have changed while a later '
        'refresh is still running', () async {
      final result = history.voidSettlement('a');
      await endVoid(fails: true);
      final replaced = repository.pages.last.answer;
      unawaited(history.refresh());
      replaced.complete(const HistoryPage(items: []));
      expect(await result, isTrue);
      expect(ids(), ['a', 'b']);
    });

    test('and a load error that arrive late replace nothing', () async {
      unawaited(history.refresh());
      final late = repository.pages.last.answer;
      unawaited(history.voidSettlement('a'));
      await endVoid(fails: true);
      await answer([_row('new'), _row('a')]);
      late.completeError(_lost);
      await pumpEventQueue();
      expect(history.state.status, SettlementHistoryStatus.ready);
      expect(ids(), ['new', 'a']);
    });

    for (final (name, end, rows) in <(String, Future<void> Function(), int)>[
      ('loaded', () => answer([_row('c')], more: true), 3),
      ('failed', () => refusePage(), 2),
      (
        'replaced by a reload',
        () async {
          unawaited(history.reload());
          await answer([_row('a'), _row('b')], more: true);
          await answer([_row('c')], more: true);
        },
        3,
      ),
      (
        'replaced by a failed reload',
        () async {
          unawaited(history.reload());
          await refusePage();
        },
        2,
      ),
    ]) {
      test('leaves a reload to read only what is shown once older rows '
          '$name', () async {
        unawaited(history.loadMore());
        await end();
        expect(ids(), hasLength(rows));
        unawaited(history.reload());
        final requests = repository.pages.length;
        await answer([
          for (final id in ['a', 'b', 'c'].take(rows)) _row(id),
        ], more: true);
        expect(repository.pages, hasLength(requests));
        expect(history.state.isRefreshing, isFalse);
      });
    }

    for (final fails in [true, false]) {
      final outcome = fails ? 'fails' : 'succeeds';

      test('that $outcome blocks another until its reload ends', () async {
        final result = history.voidSettlement('a');
        expect(history.state.voidingSettlementId, 'a');
        await endVoid(fails: fails);
        expect(history.state.voidingSettlementId, 'a');
        expect(await history.voidSettlement('b'), isFalse);
        expect(repository.voids, hasLength(1));
        await answer([_row('a', voided: !fails), _row('b')]);
        expect(history.state.voidingSettlementId, isNull);
        expect(await result, !fails);
        unawaited(history.voidSettlement('b'));
        expect(repository.voids, hasLength(2));
        expect(history.state.errorMessage, isNull);
      });

      const voided = SettlementHistoryFilter(state: 'voided');
      for (final (name, act) in <(String, void Function())>[
        ('reload', () => unawaited(history.reload())),
        ('refresh', () => unawaited(history.refresh())),
        ('filter change', () => unawaited(history.filter(voided))),
      ]) {
        test('that $outcome survives a $name finished before it', () async {
          final result = history.voidSettlement('a');
          act();
          expect(history.state.voidingSettlementId, 'a');
          await answer([_row('new'), _row('a')]);
          expect(ids(), ['new', 'a']);
          expect(history.state.voidingSettlementId, 'a');
          expect(await history.voidSettlement('new'), isFalse);
          await endVoid(fails: fails);
          expect(repository.pages, hasLength(3));
          if (name == 'filter change') {
            expect(repository.pages.last.filter, same(voided));
          }
          await answer([_row('new'), _row('a', voided: !fails)]);
          expect(history.state.errorMessage, fails ? _lostMessage : isNull);
          expect(history.state.voidingSettlementId, isNull);
          expect(await result, !fails);
        });

        test('that $outcome reads again after a $name still running', () async {
          final result = history.voidSettlement('a');
          act();
          final early = repository.pages.last.answer;
          await endVoid(fails: fails);
          expect(repository.pages, hasLength(3));
          await answer([_row('new'), _row('a', voided: !fails)]);
          // Read before the void ended, so it must not replace the rows.
          early.complete(HistoryPage(items: [_row('a')]));
          await pumpEventQueue();
          expect(ids(), ['new', 'a']);
          expect(history.state.errorMessage, fails ? _lostMessage : isNull);
          expect(history.state.isRefreshing, isFalse);
          expect(await result, !fails);
        });
      }

      test('that $outcome still delivers older rows being loaded', () async {
        unawaited(history.voidSettlement('a'));
        unawaited(history.loadMore());
        expect(repository.pages.last.before, same(_older));
        await endVoid(fails: fails);
        expect(repository.pages.last.before, isNull);
        await answer([_row('a', voided: !fails), _row('b')], more: true);
        expect(repository.pages.last.before, same(_older));
        await answer([_row('b'), _row('c')]);
        expect(ids(), ['a', 'b', 'c']);
        expect(history.state.hasMore, isFalse);
        expect(history.state.isRefreshing, isFalse);
      });

      test('that $outcome keeps older rows already loaded', () async {
        unawaited(history.loadMore());
        await answer([_row('c')], more: true);
        unawaited(history.voidSettlement('a'));
        await endVoid(fails: fails);
        await answer([_row('a', voided: !fails), _row('b')], more: true);
        await answer([_row('c')], more: true);
        expect(ids(), ['a', 'b', 'c']);
        expect(history.state.hasMore, isTrue);
        expect(repository.pages, hasLength(4));
      });

      test('that $outcome is released by a refresh that replaces its reload, '
          'and leaves the next void alone', () async {
        final result = history.voidSettlement('a');
        await endVoid(fails: fails);
        final stalled = repository.pages.last.answer;
        unawaited(history.refresh());
        await answer([_row('a', voided: !fails), _row('b')]);
        expect(history.state.voidingSettlementId, isNull);
        unawaited(history.voidSettlement('b'));
        stalled.complete(const HistoryPage(items: []));
        expect(await result, !fails);
        expect(ids(), ['a', 'b']);
        expect(history.state.voidingSettlementId, 'b');
        expect(history.state.errorMessage, isNull);
      });

      for (final (name, end) in <(String, void Function())>[
        ('clear', () => history.clear()),
        ('disposal', () => history.dispose()),
      ]) {
        test('that $outcome after $name does nothing', () async {
          final result = history.voidSettlement('a');
          end();
          final before = notified;
          await endVoid(fails: fails);
          expect(await result, isFalse);
          expect(repository.pages, hasLength(1));
          expect(notified, before);
        });

        test(
          'that $outcome does nothing when its reload ends after $name',
          () async {
            final result = history.voidSettlement('a');
            await endVoid(fails: fails);
            end();
            final before = notified;
            await answer([_row('a')], more: true);
            expect(await result, isFalse);
            expect(repository.pages, hasLength(2));
            expect(notified, before);
          },
        );
      }

      test('that $outcome after clear leaves the next session alone', () async {
        final result = history.voidSettlement('a');
        history.clear();
        unawaited(history.load());
        await answer([_row('b')]);
        unawaited(history.voidSettlement('b'));
        repository.voids.first.complete();
        expect(await result, isFalse);
        expect(history.state.voidingSettlementId, 'b');
        expect(history.state.errorMessage, isNull);
        expect(repository.pages, hasLength(2));
      });
    }
  });
}
