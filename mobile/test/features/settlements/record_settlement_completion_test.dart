import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/balances/state/balances_providers.dart';
import 'package:oweloop/features/expenses/domain/exact_money.dart';
import 'package:oweloop/features/expenses/presentation/session_bound_dialog.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/groups/presentation/group_detail_screen.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';
import 'package:oweloop/features/settlements/presentation/record_settlement_screen.dart';
import 'package:oweloop/features/settlements/state/settlements_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/balances_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';
import '../../fakes/settlements_fakes.dart';

/// Holds the next record or void request until its completer finishes.
class _Settlements extends RecordingSettlementsRepository {
  _Settlements(super.log);

  Completer<void>? hold;
  Completer<void>? holdVoid;

  @override
  Future<SettlementRecord> recordSettlement(
    SettlementCreationInput input,
  ) async {
    log.record('record-settlement');
    final wait = hold;
    hold = null;
    if (wait != null) await wait.future;
    return super.recordSettlement(input);
  }

  @override
  Future<SettlementRecord> voidSettlement({
    required String settlementId,
    required String groupId,
    required String currencyCode,
  }) async {
    final wait = holdVoid;
    holdVoid = null;
    if (wait != null) await wait.future;
    return super.voidSettlement(
      settlementId: settlementId,
      groupId: groupId,
      currencyCode: currencyCode,
    );
  }
}

class _App extends SessionApp {
  late final _settlements = _Settlements(log);

  @override
  _Settlements get settlements => _settlements;

  FakeBalancesRepository get balances =>
      container.read(balancesRepositoryProvider) as FakeBalancesRepository;

  GoRouter get router => container.read(appRouterProvider);

  Iterable<String> get recorded =>
      log.calls.where((call) => call.startsWith('record-settlement'));
}

final _submit = find.widgetWithText(FilledButton, 'Record settlement');
final _amount = find.byKey(const Key('settlement-amount-input'));
final _suggestion = find.widgetWithText(OutlinedButton, 'Record');

final _recordedRow = SettlementRecord(
  id: 'recorded',
  groupId: testGroup.id,
  payingMemberId: testGuestMember.id,
  payingMemberName: 'Recorded payer',
  receivingMemberId: testOwnerMember.id,
  receivingMemberName: 'Taylor',
  amount: testSettlement.amount,
  settledAt: testSettlement.settledAt,
  isVoided: false,
);

void _addGroup(_App app, String id) {
  app.groups.groupsById[id] = AppGroup(
    id: id,
    name: 'Other trip',
    currencyCode: 'AUD',
    currentUserRole: GroupRole.owner,
  );
  app.groups.membersByGroupId[id] = const [testOwnerMember, testGuestMember];
}

/// Scrolls the submit button into view, then taps it.
Future<void> _scrollAndSubmit(WidgetTester tester) async {
  await tester.ensureVisible(_submit);
  await tester.pump();
  await tester.tap(_submit);
}

/// Opens the form at [location] over the group page and enters an amount.
Future<void> _openFormAt(WidgetTester tester, _App app, String location) async {
  app.router.go(location);
  await tester.pumpAndSettle();
  expect(find.byType(RecordSettlementScreen), findsOneWidget);
  await tester.enterText(_amount, '5.00');
  await tester.pumpAndSettle();
}

/// Makes the whole group page fit, so every section stays built and loaded.
void _showWholePage(WidgetTester tester) {
  tester.view.physicalSize = const Size(2400, 9000);
  addTearDown(tester.view.reset);
}

/// Submits a form, then goes back to the group page. The record request
/// waits for the returned completer. The group page offers a repayment until
/// its balances load again.
Future<Completer<void>> _submitAndLeave(WidgetTester tester, _App app) async {
  _showWholePage(tester);
  app.settlements.settlements = [testSettlement];
  await app.start(tester);
  app.balances.balances = const [testCurrentOwedBalance, testGuestOwingBalance];
  await _openFormAt(tester, app, AppRoutes.newSettlementPath(testGroup.id));
  final hold = app.settlements.hold = Completer<void>();
  await _scrollAndSubmit(tester);
  await tester.pump();
  await tester.pageBack();
  await tester.pumpAndSettle();
  expect(find.byType(RecordSettlementScreen), findsNothing);
  expect(app.recorded, ['record-settlement:${testUser.id}']);
  expect(_suggestion, findsOneWidget);
  app.balances.balances = const [testCurrentSettledBalance];
  return hold;
}

void main() {
  setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);

  group('a form left in the same session while a submission awaits', () {
    late _App app;
    late Completer<void> hold;

    String top() => app.router.state.uri.path;

    /// Submits on a form whose record request waits for [hold]. The group
    /// page beneath shows an open balance until the balances load again.
    Future<void> submitHeld(WidgetTester tester) async {
      app = _App();
      _showWholePage(tester);
      await app.start(tester);
      app.balances.balances = const [
        testCurrentOwedBalance,
        testGuestOwingBalance,
      ];
      await tester.tap(find.text('Weekend trip'));
      await tester.pumpAndSettle();
      await _openFormAt(tester, app, AppRoutes.newSettlementPath(testGroup.id));
      hold = app.settlements.hold = Completer<void>();
      await _scrollAndSubmit(tester);
      await tester.pump();
      expect(app.recorded, ['record-settlement:${testUser.id}']);
    }

    /// Makes the balance reload after the record result wait.
    Completer<void> holdRefresh() {
      final refresh = Completer<void>();
      app.balances.loadBalancesHandler = () async {
        await refresh.future;
        return app.balances.balances;
      };
      return refresh;
    }

    /// Goes back, stopping while the form is still animating out.
    Future<void> backWithoutSettling(WidgetTester tester) async {
      await tester.pageBack();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(find.byType(RecordSettlementScreen), findsOneWidget);
      expect(top(), AppRoutes.groupDetailPath(testGroup.id));
    }

    /// Counts navigations requested from the router.
    int Function() countNavigations() {
      final requests = app.router.routeInformationProvider;
      var count = 0;
      void add() => count++;
      requests.addListener(add);
      addTearDown(() => requests.removeListener(add));
      return () => count;
    }

    // The group page beneath loads its balances only when told to, so
    // without the refresh it would keep offering the repayment just made.
    for (final exiting in [true, false]) {
      testWidgets('the record result updates the group page but does not '
          'navigate ${exiting ? 'during' : 'after'} the exit', (tester) async {
        await submitHeld(tester);
        await backWithoutSettling(tester);
        if (!exiting) {
          await tester.pumpAndSettle();
          expect(find.byType(RecordSettlementScreen), findsNothing);
        }
        final navigations = countNavigations();
        final loads = app.balances.loadBalancesCalls;
        app.balances.balances = const [testCurrentSettledBalance];
        hold.complete();
        await tester.idle();
        expect(navigations(), 0, reason: 'navigated');
        expect(app.balances.loadBalancesCalls, loads + 1);
        await tester.pumpAndSettle();
        expect(top(), AppRoutes.groupDetailPath(testGroup.id));
        expect(_suggestion, findsNothing);
        expect(
          find.text('No repayments are suggested. Everyone is settled up.'),
          findsOneWidget,
        );
        expect(app.recorded, ['record-settlement:${testUser.id}']);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('the refresh result does not navigate during the exit', (
      tester,
    ) async {
      await submitHeld(tester);
      final refresh = holdRefresh();
      final loads = app.balances.loadBalancesCalls;
      hold.complete();
      await tester.idle();
      expect(app.balances.loadBalancesCalls, loads + 1, reason: 'no refresh');
      await backWithoutSettling(tester);
      final navigations = countNavigations();
      refresh.complete();
      await tester.idle();
      expect(navigations(), 0, reason: 'navigated');
      await tester.pumpAndSettle();
      expect(top(), AppRoutes.groupDetailPath(testGroup.id));
      expect(tester.takeException(), isNull);
    });

    testWidgets('the refresh result is ignored after the exit', (tester) async {
      await submitHeld(tester);
      final refresh = holdRefresh();
      final loads = app.balances.loadBalancesCalls;
      hold.complete();
      await tester.idle();
      expect(app.balances.loadBalancesCalls, loads + 1, reason: 'no refresh');
      await tester.pageBack();
      // The held balance load shows a spinner, so the page never settles.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(RecordSettlementScreen), findsNothing);
      final navigations = countNavigations();
      // Using the unmounted form's ref or context would throw.
      refresh.complete();
      await tester.pumpAndSettle();
      expect(navigations(), 0, reason: 'navigated');
      expect(app.recorded, ['record-settlement:${testUser.id}']);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a page opened during the exit stays open', (tester) async {
      await submitHeld(tester);
      await backWithoutSettling(tester);
      app.router.go(AppRoutes.invitations);
      await tester.pump();
      expect(find.byType(RecordSettlementScreen), findsOneWidget);
      hold.complete();
      await tester.pumpAndSettle();
      expect(top(), AppRoutes.invitations);
      expect(tester.takeException(), isNull);
    });

    // The router already points at the new page, but until the next frame the
    // form's own route is still the active one.
    for (final (name, path) in [
      ('page', AppRoutes.invitations),
      ('page of the same group', AppRoutes.groupSettingsPath(testGroup.id)),
    ]) {
      testWidgets('a $name requested but not yet built stays open', (
        tester,
      ) async {
        await submitHeld(tester);
        app.router.go(path);
        hold.complete();
        await tester.idle();
        await tester.pumpAndSettle();
        expect(top(), path);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a page pushed over the form stays open', (tester) async {
      await submitHeld(tester);
      unawaited(app.router.push<void>(AppRoutes.invitations));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      hold.complete();
      await tester.pumpAndSettle();
      expect(top(), AppRoutes.invitations);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a second form opened during the exit stays open', (
      tester,
    ) async {
      await submitHeld(tester);
      await backWithoutSettling(tester);
      app.router.go(AppRoutes.newSettlementPath(testGroup.id));
      await tester.pump();
      expect(
        find.byType(RecordSettlementScreen, skipOffstage: false),
        findsNWidgets(2),
      );
      hold.complete();
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsOneWidget);
      expect(top(), AppRoutes.newSettlementPath(testGroup.id));
      expect(tester.takeException(), isNull);
    });

    testWidgets('a form requested for another group but not yet built stays '
        'open', (tester) async {
      await submitHeld(tester);
      const other = 'other-group';
      _addGroup(app, other);
      app.router.go(AppRoutes.newSettlementPath(other));
      hold.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(top(), AppRoutes.newSettlementPath(other));
      expect(tester.takeException(), isNull);
    });

    for (final during in ['request', 'refresh']) {
      testWidgets('the app closing during the $during raises nothing', (
        tester,
      ) async {
        await submitHeld(tester);
        final refresh = holdRefresh();
        if (during == 'refresh') {
          hold.complete();
          await tester.idle();
        }
        final loads = app.balances.loadBalancesCalls;
        await tester.pumpWidget(const SizedBox());
        if (during == 'request') hold.complete();
        refresh.complete();
        await tester.pumpAndSettle();
        expect(app.recorded, ['record-settlement:${testUser.id}']);
        expect(loads, greaterThan(0));
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('a group no longer open is not reloaded', (tester) async {
      await submitHeld(tester);
      app.router.go(AppRoutes.home);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsNothing);
      final loads = app.balances.loadBalancesCalls;
      final history = app.settlements.loadCalls;
      hold.complete();
      await tester.pumpAndSettle();
      expect(app.balances.loadBalancesCalls, loads);
      expect(app.settlements.loadCalls, history);
      expect(top(), AppRoutes.home);
      expect(tester.takeException(), isNull);
    });

    // The form's controller is disposed with it, so nothing clears the result
    // of a request still in flight when the session then changes.
    for (final change in SessionChange.values) {
      testWidgets('the record result after ${change.name} refreshes nothing', (
        tester,
      ) async {
        await submitHeld(tester);
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(RecordSettlementScreen), findsNothing);
        await app.session.change(tester, change, frame: false);
        final loads = app.balances.loadBalancesCalls;
        final navigations = countNavigations();
        hold.complete();
        await tester.idle();
        expect(app.balances.loadBalancesCalls, loads, reason: 'refreshed');
        expect(navigations(), 0, reason: 'navigated');
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      });
    }
  });

  group('the refresh after a settlement', () {
    testWidgets('reloads the balances and settlement history only', (
      tester,
    ) async {
      final app = _App();
      final hold = await _submitAndLeave(tester, app);
      final balances = app.balances.loadBalancesCalls;
      final history = app.settlements.loadCalls;
      final groups = app.groups.loadGroupsCalls;
      final members = app.groups.loadMembersCalls;
      app.settlements.settlements = [testSettlement, testVoidedSettlement];
      hold.complete();
      await tester.pumpAndSettle();
      expect(app.balances.loadBalancesCalls, balances + 1);
      expect(app.settlements.loadCalls, history + 1);
      expect(app.groups.loadGroupsCalls, groups);
      expect(app.groups.loadMembersCalls, members);
      expect(_suggestion, findsNothing);
      expect(find.textContaining('· Voided'), findsOneWidget);
    });

    testWidgets('leaves an Add guest request in flight alone', (tester) async {
      final app = _App();
      final hold = await _submitAndLeave(tester, app);
      final added = Completer<GroupMember>();
      var sends = 0;
      app.groups.addGuestHandler = ({required groupId, required input}) {
        sends++;
        return added.future;
      };
      await tester.tap(find.widgetWithText(OutlinedButton, 'Add guest'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextFormField), 'Sam');
      final add = find.descendant(
        of: find.byType(AlertDialog),
        matching: find.byType(FilledButton),
      );
      await tester.tap(add);
      await tester.pump();
      expect(sends, 1);
      hold.complete();
      await tester.pump();
      await tester.pump();
      expect(
        tester.widget<FilledButton>(add).onPressed,
        isNull,
        reason: 'Add guest can be sent again while its request is in flight',
      );
      added.complete(testGuestMember);
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      expect(sends, 1);
      expect(_suggestion, findsNothing);
    });

    // The void ends before or after the settlement is confirmed.
    for (final (fails, isFirst) in [
      (false, false),
      (true, false),
      (true, true),
    ]) {
      testWidgets(
        'lists the settlement when a void ${fails ? 'fails' : 'ends'} '
        '${isFirst ? 'before' : 'after'} it',
        (tester) async {
          final app = _App();
          final hold = await _submitAndLeave(tester, app);
          final voided = app.settlements.holdVoid = Completer<void>();
          if (fails) app.settlements.voidError = TimeoutException('lost');
          await tester.tap(find.byTooltip('Void settlement'));
          await tester.pumpAndSettle();
          await tester.tap(
            find.widgetWithText(FilledButton, 'Void settlement'),
          );
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
          expect(app.settlements.holdVoid, isNull, reason: 'nothing was sent');
          final history = app.settlements.loadCalls;
          final balances = app.balances.loadBalancesCalls;
          void record() {
            app.settlements.settlements = [_recordedRow, testSettlement];
            hold.complete();
          }

          isFirst ? voided.complete() : record();
          await tester.idle();
          if (!isFirst) {
            expect(app.balances.loadBalancesCalls, balances + 1);
            expect(app.settlements.loadCalls, history + 1);
          }
          isFirst ? record() : voided.complete();
          await tester.pumpAndSettle();
          expect(app.settlements.loadCalls, history + 2);
          expect(app.balances.loadBalancesCalls, balances + (fails ? 1 : 2));
          expect(find.textContaining('Recorded payer'), findsOneWidget);
          expect(
            find.textContaining('· Voided'),
            fails ? findsNothing : findsOneWidget,
          );
          final request = (
            groupId: testGroup.id,
            currencyCode: testGroup.currencyCode,
          );
          final state = app.container
              .read(settlementHistoryControllerProvider(request))
              .state;
          expect(state.voidingSettlementId, isNull);
          expect(state.errorMessage, fails ? isNotNull : isNull);
        },
      );
    }

    for (final leaves in [true, false]) {
      testWidgets('reads the balances again while an older pull to refresh is '
          'running and the form is ${leaves ? 'closed' : 'open'}', (
        tester,
      ) async {
        final app = _App();
        _showWholePage(tester);
        await app.start(tester);
        app.balances.balances = const [
          testCurrentOwedBalance,
          testGuestOwingBalance,
        ];
        app.router.go(AppRoutes.groupDetailPath(testGroup.id));
        await tester.pumpAndSettle();
        // This refresh reads the balances now and ends later.
        final old = app.groups.holdGroupsLoad = Completer<void>();
        unawaited(
          tester
              .state<RefreshIndicatorState>(find.byType(RefreshIndicator))
              .show(),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        expect(app.groups.holdGroupsLoad, isNull, reason: 'no refresh ran');
        app.router.go(AppRoutes.newSettlementPath(testGroup.id));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.enterText(_amount, '30.00');
        await tester.pump();
        final hold = app.settlements.hold = Completer<void>();
        await _scrollAndSubmit(tester);
        await tester.pump();
        if (leaves) {
          await tester.pageBack();
          await tester.pump();
          await tester.pump(const Duration(seconds: 1));
        }
        app.balances.balances = const [testCurrentSettledBalance];
        hold.complete();
        await tester.idle();
        old.complete();
        await tester.pumpAndSettle();
        expect(find.byType(RecordSettlementScreen), findsNothing);
        expect(find.text('Repayment suggestions'), findsOneWidget);
        expect(_suggestion, findsNothing, reason: 'still offers what was paid');
      });
    }
  });

  group('a recorded settlement returns to the group', () {
    for (final id in ['a b', '\u00e9', 'a%b', 'a+b:c']) {
      testWidgets('for the group ID "$id"', (tester) async {
        final app = _App();
        _addGroup(app, id);
        await app.start(tester);
        await _openFormAt(
          tester,
          app,
          AppRoutes.newSettlementPath(Uri.encodeComponent(id)),
        );
        await _scrollAndSubmit(tester);
        await tester.pumpAndSettle();
        expect(app.recorded, ['record-settlement:${testUser.id}']);
        expect(find.byType(RecordSettlementScreen), findsNothing);
      });
    }

    for (final suffix in ['?x=1', '#part']) {
      testWidgets('from a location ending in $suffix', (tester) async {
        final app = _App();
        await app.start(tester);
        await _openFormAt(
          tester,
          app,
          '${AppRoutes.newSettlementPath(testGroup.id)}$suffix',
        );
        await _scrollAndSubmit(tester);
        await tester.pumpAndSettle();
        expect(app.recorded, ['record-settlement:${testUser.id}']);
        expect(find.byType(RecordSettlementScreen), findsNothing);
        expect(
          app.router.state.uri.path,
          AppRoutes.groupDetailPath(testGroup.id),
        );
      });
    }

    testWidgets('with a date picker open over the form', (tester) async {
      final app = _App();
      await app.start(tester);
      await _openFormAt(tester, app, AppRoutes.newSettlementPath(testGroup.id));
      final hold = app.settlements.hold = Completer<void>();
      await _scrollAndSubmit(tester);
      // The date button is still enabled until the next frame.
      await tester.tap(find.byIcon(Icons.calendar_today_outlined));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(DatePickerDialog), findsOneWidget);
      hold.complete();
      await tester.pumpAndSettle();
      expect(find.byType(DatePickerDialog), findsNothing);
      expect(find.byType(RecordSettlementScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });
  });

  group('a confirmed settlement is never sent again', () {
    late _App app;
    late Completer<void> refresh;

    /// Submits, and holds the refresh that follows the confirmed result.
    Future<void> confirm(WidgetTester tester) async {
      app = _App();
      _showWholePage(tester);
      await app.start(tester);
      await _openFormAt(tester, app, AppRoutes.newSettlementPath(testGroup.id));
      refresh = Completer<void>();
      app.balances.loadBalancesHandler = () async {
        await refresh.future;
        return app.balances.balances;
      };
      final loads = app.balances.loadBalancesCalls;
      await _scrollAndSubmit(tester);
      await tester.idle();
      expect(app.recorded, hasLength(1));
      expect(app.balances.loadBalancesCalls, loads + 1, reason: 'no refresh');
    }

    testWidgets('by a second tap', (tester) async {
      app = _App();
      await app.start(tester);
      await _openFormAt(tester, app, AppRoutes.newSettlementPath(testGroup.id));
      final hold = app.settlements.hold = Completer<void>();
      await _scrollAndSubmit(tester);
      await tester.tap(_submit);
      hold.complete();
      await tester.pumpAndSettle();
      expect(app.recorded, hasLength(1));
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    testWidgets('by an edit and a tap before the next frame', (tester) async {
      await confirm(tester);
      tester.widget<TextFormField>(_amount).controller!.text = '5.0';
      tester.widget<TextFormField>(_amount).onChanged!('5.0');
      await tester.tap(_submit);
      await tester.idle();
      expect(app.recorded, hasLength(1));
      refresh.complete();
      await tester.pumpAndSettle();
      expect(app.recorded, hasLength(1));
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    testWidgets('while the refresh never returns, and the user can leave', (
      tester,
    ) async {
      await confirm(tester);
      await tester.pump();
      await tester.pump(const Duration(minutes: 5));
      expect(_amount, findsNothing);
      expect(_submit, findsNothing);
      expect(find.textContaining('Settlement recorded.'), findsOneWidget);
      await tester.tap(find.text('Back to group'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(RecordSettlementScreen), findsNothing);
      expect(
        app.router.state.uri.path,
        AppRoutes.groupDetailPath(testGroup.id),
      );
      refresh.complete();
      await tester.pumpAndSettle();
      expect(app.recorded, hasLength(1));
      expect(tester.takeException(), isNull);
    });

    testWidgets('when the refresh fails', (tester) async {
      await confirm(tester);
      refresh.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(app.recorded, hasLength(1));
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    // Navigation is skipped under the other page, so the form is shown again.
    testWidgets('on return from a page pushed over the form', (tester) async {
      await confirm(tester);
      unawaited(app.router.push<void>(AppRoutes.invitations));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      refresh.complete();
      await tester.pumpAndSettle();
      expect(app.router.state.uri.path, AppRoutes.invitations);
      app.router.pop();
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsOneWidget);
      expect(_submit, findsNothing);
      expect(find.textContaining('Settlement recorded.'), findsOneWidget);
      await tester.tap(find.text('Back to group'));
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsNothing);
      expect(app.recorded, hasLength(1));
    });

    for (final change in SessionChange.values) {
      testWidgets('nor does its page navigate after ${change.name}', (
        tester,
      ) async {
        await confirm(tester);
        await tester.pump();
        var navigations = 0;
        void count() => navigations++;
        final requests = app.router.routeInformationProvider;
        await app.session.change(tester, change, frame: false);
        requests.addListener(count);
        addTearDown(() => requests.removeListener(count));
        await tester.tap(find.text('Back to group'));
        await tester.idle();
        expect(navigations, 0);
        refresh.complete();
        await tester.pumpAndSettle();
        expect(find.byType(RecordSettlementScreen), findsNothing);
        expect(app.recorded, hasLength(1));
      });
    }
  });

  testWidgets('a suggestion chosen in its own session fills the form', (
    tester,
  ) async {
    final app = _App();
    await app.start(tester);
    app.router.go(AppRoutes.groupDetailPath(testGroup.id));
    await tester.pumpAndSettle();
    final opener = tester.element(find.byType(GroupDetailScreen)) as WidgetRef;
    app.router.go(
      AppRoutes.newSettlementPath(testGroup.id),
      extra: bindToSession(
        opener,
        SettlementDraft(
          payingMemberId: testGuestMember.id,
          receivingMemberId: testOwnerMember.id,
          amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 1234),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('12.34'), findsOneWidget);
    await _scrollAndSubmit(tester);
    await tester.pumpAndSettle();
    final sent = app.settlements.lastInput!;
    expect(sent.payingMemberId, testGuestMember.id);
    expect(sent.receivingMemberId, testOwnerMember.id);
    expect(sent.amount.minorUnits, 1234);
    expect(find.byType(RecordSettlementScreen), findsNothing);
  });
}
