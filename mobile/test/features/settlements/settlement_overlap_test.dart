import 'dart:async';
import 'dart:math' show Random, min;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/history_page.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/balances/state/balances_providers.dart';
import 'package:oweloop/features/settlements/data/settlements_repository.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';
import 'package:oweloop/features/settlements/presentation/record_settlement_screen.dart';
import 'package:oweloop/features/settlements/state/settlements_controller.dart';
import 'package:oweloop/features/settlements/state/settlements_state.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/balances_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';
import '../../fakes/settlements_fakes.dart';

const _pageSize = 2;

SettlementRecord _row(int id, {bool voided = false}) => SettlementRecord(
  id: '$id',
  groupId: 'group-1',
  payingMemberId: 'member-a',
  payingMemberName: 'Taylor',
  receivingMemberId: 'member-b',
  receivingMemberName: 'Morgan',
  amount: testSettlement.amount,
  settledAt: testSettlement.settledAt,
  isVoided: voided,
);

/// A request the server handles at one point and answers at a later one.
class _Request {
  _Request.page(this.before, this._handle, this.reply, this.fail)
    : voids = null;
  _Request.voids(this.voids, this._handle, this.reply, this.fail)
    : before = null;

  /// The settlement to void, or null for a page.
  final String? voids;
  final HistoryCursor? before;
  final void Function() _handle;
  final void Function() reply;
  final void Function(Object error) fail;
  bool isHandled = false;

  void handle() {
    if (!isHandled) _handle();
    isHandled = true;
  }
}

class _Server extends FakeSettlementsRepository
    implements PagedSettlementsRepository {
  _Server(int count) {
    for (var id = 1; id <= count; id++) {
      isVoided[id] = false;
    }
  }

  /// By settlement ID. Higher IDs are newer.
  final Map<int, bool> isVoided = {};
  final List<_Request> open = [];

  List<SettlementRecord> matching(SettlementHistoryFilter filter) => [
    for (final id in isVoided.keys.toList()..sort((a, b) => b - a))
      if (filter.state == 'all' || (filter.state == 'voided') == isVoided[id]!)
        _row(id, voided: isVoided[id]!),
  ];

  @override
  Future<HistoryPage<SettlementRecord>> loadSettlementPage({
    required String groupId,
    required String currencyCode,
    HistoryCursor? before,
    SettlementHistoryFilter filter = const SettlementHistoryFilter(),
  }) {
    final answer = Completer<HistoryPage<SettlementRecord>>();
    late HistoryPage<SettlementRecord> page;
    open.add(
      _Request.page(
        before,
        () {
          final rows = matching(filter)
              .where(
                (row) =>
                    before == null || int.parse(row.id) < int.parse(before.id),
              )
              .toList();
          final items = rows.take(_pageSize).toList();
          page = HistoryPage(
            items: items,
            next: rows.length > _pageSize
                ? HistoryCursor(
                    occurredAt: DateTime.utc(2026),
                    createdAt: DateTime.utc(2026),
                    id: items.last.id,
                  )
                : null,
          );
        },
        () => answer.complete(page),
        answer.completeError,
      ),
    );
    return answer.future;
  }

  @override
  Future<SettlementRecord> voidSettlement({
    required String settlementId,
    required String groupId,
    required String currencyCode,
  }) {
    final answer = Completer<SettlementRecord>();
    open.add(
      _Request.voids(
        settlementId,
        () => isVoided[int.parse(settlementId)] = true,
        () => answer.complete(testVoidedSettlement),
        answer.completeError,
      ),
    );
    return answer.future;
  }
}

SettlementHistoryController _historyOf(_Server server) =>
    SettlementHistoryController(
      groupId: 'group-1',
      currencyCode: 'AUD',
      repository: server,
    );

/// A failure that says nothing about whether the server did the work.
final _lost = TimeoutException('response lost');
const _lostMessage = 'Something went wrong. Please try again.';
const _voidedOnly = SettlementHistoryFilter(state: 'voided');

/// Random user actions over random answers. The history must end equal to
/// the server's, however the requests overlapped. Returns whether it ended
/// with a history to compare.
Future<bool> _overlap(int seed, {required bool loadsFail}) async {
  final random = Random(seed);
  final server = _Server(3 + random.nextInt(5));
  final history = _historyOf(server);
  final trace = <String>[];
  final results = <Future<void>>[];
  var filter = const SettlementHistoryFilter();
  // Whether the server has a row that no load since could have read.
  var isChanged = false;
  // The void whose failure the user must still be told about.
  String? failed;

  void check(bool holds, String what) {
    if (holds) return;
    final state = history.state;
    fail(
      'seed $seed: $what\n${trace.join('\n')}\n${state.status.name} '
      '${[for (final row in state.settlements) '${row.id}${row.isVoided ? 'v' : ''}']} '
      'refreshing=${state.isRefreshing} voiding=${state.voidingSettlementId} '
      'error=${state.errorMessage} server=${server.isVoided}',
    );
  }

  void checkNow() {
    final state = history.state;
    final voids = server.open.where((request) => request.voids != null);
    check(voids.length <= 1, 'two voids in flight');
    check(
      voids.isEmpty || state.voidingSettlementId == voids.single.voids,
      'a void in flight is not shown',
    );
    if (failed == null || state.isRefreshing) return;
    final isShownVoided = state.settlements.any(
      (row) => row.id == failed && row.isVoided,
    );
    if (isShownVoided && state.status == SettlementHistoryStatus.ready) {
      check(state.errorMessage == null, 'voided, but shown as failed');
      failed = null;
    } else {
      check(state.errorMessage != null, 'the failed void is not explained');
    }
  }

  Future<void> end(_Request request) async {
    final fails = request.voids != null
        ? random.nextBool()
        : loadsFail && random.nextInt(6) == 0;
    // A request that failed may have reached the server.
    if (!fails || random.nextBool()) request.handle();
    server.open.remove(request);
    trace.add('end ${request.voids ?? 'page'} fails=$fails');
    if (fails && request.voids != null) failed = request.voids;
    fails ? request.fail(_lost) : request.reply();
    await pumpEventQueue();
    checkNow();
  }

  void ask(String name, Future<void> Function() action) {
    trace.add(name);
    failed = null;
    results.add(action());
  }

  ask('load', history.load);
  for (var step = 10 + random.nextInt(25); step > 0; step--) {
    final pick = random.nextInt(100);
    if (pick < 50) {
      if (server.open.isEmpty) continue;
      final request = server.open[random.nextInt(server.open.length)];
      pick < 40 ? await end(request) : request.handle();
    } else if (pick < 56) {
      isChanged = false;
      ask('refresh', history.refresh);
    } else if (pick < 66) {
      trace.add('new row');
      server.isVoided[server.isVoided.length + 1] = false;
      isChanged = true;
    } else if (pick < 76) {
      trace.add('reload');
      isChanged = false;
      results.add(history.reload());
    } else if (pick < 85) {
      if (!history.state.hasMore || history.state.isRefreshing) continue;
      ask('loadMore', history.loadMore);
    } else if (pick < 89) {
      filter = SettlementHistoryFilter(
        state: ['all', 'active', 'voided'][random.nextInt(3)],
      );
      isChanged = false;
      ask('filter ${filter.state}', () => history.filter(filter));
    } else {
      final rows = history.state.settlements.where((row) => !row.isVoided);
      if (rows.isEmpty || history.state.voidingSettlementId != null) continue;
      final id = rows.elementAt(random.nextInt(rows.length)).id;
      ask('void $id', () async {
        final mayHaveChanged = await history.voidSettlement(id);
        check(
          mayHaveChanged || !server.isVoided[int.parse(id)]!,
          'void $id changed the balances unreported',
        );
      });
    }
    await pumpEventQueue();
    checkNow();
  }
  if (isChanged) results.add(history.reload());
  for (var left = 200; server.open.isNotEmpty; left--) {
    check(left > 0, 'requests never end');
    await end(server.open.first);
  }
  await Future.wait(results);

  final state = history.state;
  check(!state.isRefreshing, 'still refreshing');
  check(state.voidingSettlementId == null, 'still voiding');
  final isReady = state.status == SettlementHistoryStatus.ready;
  check(loadsFail || isReady, 'an error nothing caused');
  if (isReady) {
    String key(Iterable<SettlementRecord> rows) =>
        rows.map((row) => '${row.id}${row.isVoided}').join(',');
    final expected = server.matching(filter);
    final shown = state.settlements.length;
    check(
      key(state.settlements) == key(expected.take(shown)) &&
          shown >= min(_pageSize, expected.length) &&
          state.hasMore == shown < expected.length,
      'the history differs from the server',
    );
  }
  history.dispose();
  return isReady;
}

/// Holds the next record or history request until its completer finishes.
class _Settlements extends RecordingSettlementsRepository {
  _Settlements(super.log);

  Completer<void>? hold;
  Completer<void>? holdHistory;

  @override
  Future<SettlementRecord> recordSettlement(
    SettlementCreationInput input,
  ) async {
    final wait = hold;
    hold = null;
    if (wait != null) await wait.future;
    return super.recordSettlement(input);
  }

  @override
  Future<List<SettlementRecord>> loadGroupSettlements({
    required String groupId,
    required String currencyCode,
  }) async {
    final wait = holdHistory;
    holdHistory = null;
    if (wait != null) await wait.future;
    return super.loadGroupSettlements(
      groupId: groupId,
      currencyCode: currencyCode,
    );
  }
}

class _App extends SessionApp {
  late final _settlements = _Settlements(log);

  @override
  _Settlements get settlements => _settlements;

  GoRouter get router => container.read(appRouterProvider);

  /// Makes every balance load from now on wait for the returned completer.
  Completer<void> holdBalances() {
    final hold = Completer<void>();
    final balances =
        container.read(balancesRepositoryProvider) as FakeBalancesRepository;
    balances.loadBalancesHandler = () async {
      await hold.future;
      return balances.balances;
    };
    return hold;
  }
}

final _submit = find.widgetWithText(FilledButton, 'Record settlement');
final _amount = find.byKey(const Key('settlement-amount-input'));
final _recorded = find.text('Settlement recorded.', skipOffstage: false);

/// Opens the form over a group page tall enough to build every section.
Future<_App> _openForm(WidgetTester tester) async {
  tester.view.physicalSize = const Size(2400, 9000);
  addTearDown(tester.view.reset);
  final app = _App();
  app.settlements.settlements = [testSettlement];
  await app.start(tester);
  app.router.go(AppRoutes.newSettlementPath(testGroup.id));
  await tester.pumpAndSettle();
  await tester.enterText(_amount, '5.00');
  await tester.pumpAndSettle();
  return app;
}

/// Pumps past a page transition while a held load shows a spinner.
Future<void> _pumpPage(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  group('the history', () {
    late _Server server;
    late SettlementHistoryController history;

    List<String> ids() => [for (final row in history.state.settlements) row.id];

    Future<void> end(_Request request, {bool fails = false}) {
      server.open.remove(request);
      if (!fails) request.handle();
      fails ? request.fail(_lost) : request.reply();
      return pumpEventQueue();
    }

    setUp(() async {
      server = _Server(5);
      history = _historyOf(server);
      unawaited(history.load());
      await end(server.open.single);
      expect(ids(), ['5', '4']);
    });

    /// Sends a void whose answer is lost.
    Future<void> loseVoid(String id, {required bool isHandled}) {
      unawaited(history.voidSettlement(id));
      final request = server.open.single;
      if (isHandled) request.handle();
      return end(request, fails: true);
    }

    test('shows no failure for a void that it lists as voided', () async {
      await loseVoid('5', isHandled: true);
      expect(history.state.errorMessage, _lostMessage);
      await end(server.open.single);
      expect(history.state.settlements.first.isVoided, isTrue);
      expect(history.state.errorMessage, isNull);
      unawaited(history.reload());
      expect(history.state.errorMessage, isNull);
    });

    test('drops the failure when a later reload lists the void', () async {
      await loseVoid('5', isHandled: true);
      final first = server.open.single;
      unawaited(history.reload());
      await end(first);
      expect(history.state.errorMessage, _lostMessage);
      await end(server.open.single);
      expect(history.state.errorMessage, isNull);
    });

    test('keeps the failure of a void it does not list', () async {
      unawaited(history.filter(const SettlementHistoryFilter(state: 'active')));
      await end(server.open.single);
      await loseVoid('5', isHandled: true);
      await end(server.open.single);
      expect(ids(), ['4', '3']);
      expect(history.state.errorMessage, _lostMessage);
    });

    test('keeps the failure when only another settlement is voided', () async {
      server.isVoided[4] = true;
      await loseVoid('5', isHandled: false);
      await end(server.open.single);
      expect(history.state.settlements.last.isVoided, isTrue);
      expect(history.state.errorMessage, _lostMessage);
    });

    test('drops the failure of a void when the filter changes', () async {
      await loseVoid('5', isHandled: false);
      await end(server.open.single);
      expect(history.state.errorMessage, _lostMessage);
      unawaited(history.filter(_voidedOnly));
      expect(history.state.errorMessage, isNull);
      await end(server.open.single);
      expect(history.state.errorMessage, isNull);
    });

    test('continues from the rows it shows after a refresh', () async {
      server.isVoided[6] = false;
      unawaited(history.refresh());
      await end(server.open.single);
      expect(ids(), ['6', '5']);
      unawaited(history.loadMore());
      expect(server.open.single.before?.id, '5');
      await end(server.open.single);
      expect(ids(), ['6', '5', '4', '3']);
    });

    // The button stays until the next frame, so a tap can still arrive.
    for (final (name, act) in <(String, void Function())>[
      ('a refresh', () => unawaited(history.refresh())),
      ('older rows', () => unawaited(history.loadMore())),
      ('a filter change', () => unawaited(history.filter(_voidedOnly))),
    ]) {
      test('asks for no older rows while $name loads', () async {
        act();
        unawaited(history.loadMore());
        expect(server.open, hasLength(1));
      });
    }

    test('asks for no older rows of a session that ended', () async {
      history.clear();
      unawaited(history.loadMore());
      expect(server.open, isEmpty);
    });

    test('keeps a void in flight when one of an ended session '
        'returns', () async {
      unawaited(history.voidSettlement('5'));
      final old = server.open.single;
      history.clear();
      unawaited(history.load());
      await end(server.open.last);
      unawaited(history.voidSettlement('4'));
      await end(old);
      unawaited(history.refresh());
      await end(server.open.last);
      expect(history.state.voidingSettlementId, '4');
    });
  });

  for (final loadsFail in [false, true]) {
    test('random overlaps end with the server\'s history'
        '${loadsFail ? ' when loads fail' : ''}', () async {
      var compared = 0;
      for (var seed = 0; seed < 400; seed++) {
        if (await _overlap(seed, loadsFail: loadsFail)) compared++;
      }
      expect(compared, greaterThan(loadsFail ? 200 : 399));
    });
  }

  // Null gives the same account a new session, without a sign-out.
  for (final change in [...SessionChange.values, null]) {
    testWidgets(
      'no frame after ${change?.name ?? 'a new session of the same '
              'account'} shows the recorded settlement',
      (tester) async {
        final app = await _openForm(tester);
        final balances = app.holdBalances();
        await tester.tap(_submit);
        await tester.pump();
        expect(_recorded, findsOneWidget);
        final auth = app.container.read(authenticationControllerProvider);
        final session = auth.authenticatedSession;
        if (change == null) {
          app.session.auth.emit(
            const AuthSessionEvent(
              type: AuthSessionEventType.signedIn,
              user: testUser,
            ),
          );
          await tester.idle();
          expect(app.account, testUser.id);
        } else {
          await app.session.change(tester, change, frame: false);
        }
        expect(auth.isCurrentSession(session), isFalse);
        for (var frame = 0; frame < 20; frame++) {
          await tester.pump(Duration(milliseconds: frame == 0 ? 0 : 50));
          expect(_recorded, findsNothing, reason: 'frame $frame');
        }
        balances.complete();
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('the group page opens once its history is reloaded', (
    tester,
  ) async {
    final app = await _openForm(tester);
    final history = app.settlements.holdHistory = Completer<void>();
    await tester.tap(_submit);
    await _pumpPage(tester);
    expect(app.settlements.holdHistory, isNull, reason: 'no reload');
    expect(_recorded, findsOneWidget);
    history.complete();
    await tester.pumpAndSettle();
    expect(find.byType(RecordSettlementScreen), findsNothing);
  });

  testWidgets('all settlements, open before the result, list it', (
    tester,
  ) async {
    final app = await _openForm(tester);
    final hold = app.settlements.hold = Completer<void>();
    await tester.tap(_submit);
    await tester.pump();
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('View all settlements'));
    await tester.pumpAndSettle();
    final rows = find.descendant(
      of: find.byType(ListView),
      matching: find.byType(ListTile),
    );
    expect(rows, findsOneWidget);
    app.settlements.settlements = [_row(2), testSettlement];
    hold.complete();
    await tester.pumpAndSettle();
    expect(rows, findsNWidgets(2));
  });
}
