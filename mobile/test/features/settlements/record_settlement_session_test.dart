import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/features/authentication/data/auth_repository.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/balances/state/balances_providers.dart';
import 'package:oweloop/features/expenses/domain/exact_money.dart';
import 'package:oweloop/features/expenses/presentation/session_bound_dialog.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/groups/presentation/group_detail_screen.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';
import 'package:oweloop/features/settlements/presentation/record_settlement_screen.dart';
import 'package:oweloop/features/settlements/state/settlements_controller.dart';
import 'package:oweloop/features/settlements/state/settlements_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/balances_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// Records the signed-in account when a settlement request reaches it. With
/// [operations] set, the request goes through persist-before-send recovery
/// with the payload the Supabase repository sends.
class _Settlements extends RecordingSettlementsRepository {
  _Settlements(super.log);

  PendingFinancialOperations? operations;

  /// The next record call waits for this completer.
  Completer<void>? hold;

  /// The client operation ID each record request arrived with, in order,
  /// noted before recovery can substitute a pending operation's ID.
  final List<String?> operationIds = [];

  @override
  Future<SettlementRecord> recordSettlement(
    SettlementCreationInput input,
  ) async {
    log.record('record-settlement');
    operationIds.add(input.operationId);
    final wait = hold;
    hold = null;
    if (wait != null) await wait.future;
    final operations = this.operations;
    if (operations == null) return super.recordSettlement(input);
    final row = await operations.execute(
      requestedOperationId: input.operationId,
      type: 'settlement',
      groupId: input.groupId,
      payload: {
        'p_group_id': input.groupId,
        'p_paying_member_id': input.payingMemberId,
        'p_receiving_member_id': input.receivingMemberId,
        'p_amount_minor': input.amount.minorUnits,
        'p_settled_at': input.settledAt.toUtc().toIso8601String(),
      },
    );
    return SettlementRecord(
      id: row['id'] as String,
      groupId: input.groupId,
      payingMemberId: input.payingMemberId,
      payingMemberName: 'Member',
      receivingMemberId: input.receivingMemberId,
      receivingMemberName: 'Member',
      amount: input.amount,
      settledAt: input.settledAt,
      isVoided: false,
    );
  }
}

/// Account-keyed operation records, copied through JSON like secure storage.
class _Store implements FinancialOperationStore {
  final Map<String, List<Map<String, dynamic>>> saved = {};

  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async => [
    for (final json in saved[accountId] ?? const <Map<String, dynamic>>[])
      PendingFinancialOperation.fromJson(json),
  ];

  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {
    saved[accountId] = [for (final operation in operations) operation.toJson()];
  }
}

/// Answers each send with [failure], or confirms it when that is null.
class _Transport implements FinancialOperationTransport {
  _Transport(this.account);

  final String? Function() account;

  /// The first says nothing about the outcome, the second is an answer.
  static final lost = TimeoutException('response lost');
  static final refused = StateError('refused');

  Object? failure = lost;

  /// `operationId:account` for each send, in order.
  final List<String> sent = [];

  @override
  Future<Map<String, dynamic>> submit(
    String type,
    Map<String, dynamic> payload,
    String operationId,
  ) async {
    sent.add('$operationId:${account()}');
    if (failure case final failure?) throw failure;
    return {'id': operationId};
  }

  @override
  Future<Map<String, dynamic>?> lookup(String operationId) async => null;

  @override
  bool isDefinitiveRejection(Object error) => error == refused;
}

class _App extends SessionApp {
  late final _settlements = _Settlements(log);

  @override
  _Settlements get settlements => _settlements;

  Iterable<String> get recorded =>
      log.calls.where((call) => call.startsWith('record-settlement'));

  FakeBalancesRepository get balances =>
      container.read(balancesRepositoryProvider) as FakeBalancesRepository;

  String get location => GoRouter.of(
    tester.element(find.byType(Scaffold).first),
  ).routeInformationProvider.value.uri.path;

  late WidgetTester tester;
}

/// The app with an auth repository a test can replace while it runs.
class _ReplaceableAuthApp extends _App {
  _ReplaceableAuthApp() {
    overrides.addAll([
      _auth.overrideWith((ref) => repository),
      authenticationControllerProvider.overrideWith(
        (ref) => AuthenticationController(
          authRepository: ref.watch(_auth),
          profileRepository: ref.watch(profileRepositoryProvider),
        )..initialize(),
      ),
    ]);
  }

  static final _auth = Provider<AuthRepository>(
    (ref) => throw UnimplementedError(),
  );

  late AuthRepository repository = session.auth;

  void replaceAuth() {
    repository = FakeAuthRepository();
    container.invalidate(_auth);
  }
}

final _submit = find.widgetWithText(FilledButton, 'Record settlement');
const _unknownOutcome =
    'The outcome is not confirmed. Your request is saved. Open Pending submissions to check or retry the same request safely.';

Future<void> _openForm(
  WidgetTester tester,
  _App app, {
  bool start = true,
}) async {
  app.tester = tester;
  if (start) {
    await app.start(tester);
    await tester.tap(find.text('Weekend trip'));
    await tester.pumpAndSettle();
  }
  final open = find.widgetWithText(OutlinedButton, 'Record settlement');
  await tester.scrollUntilVisible(
    open,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(open);
  await tester.pumpAndSettle();
  expect(find.byType(RecordSettlementScreen), findsOneWidget);
  await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '5.00');
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    _submit,
    200,
    scrollable: find.byType(Scrollable).first,
  );
}

/// Replaces the settlement controller with one that keeps its result across
/// a session change, so only the screen's own session check stands between
/// that result and the next account.
void _keepRecordResultAcrossSessions(_App app) => app.overrides.add(
  settlementCreationControllerProvider.overrideWith(
    (ref) => SettlementCreationController(app.settlements),
  ),
);

/// Signs [user] in again while they are signed in: same account, new
/// authenticated session.
void _replaceSession(_App app, AuthenticatedUser user) => app.session.auth.emit(
  AuthSessionEvent(type: AuthSessionEventType.signedIn, user: user),
);

/// Scrolls the submit button into view, then taps it. A stale-tap test taps
/// without this so no frame is pumped between the change and the tap.
Future<void> _scrollAndSubmit(WidgetTester tester) async {
  await tester.ensureVisible(_submit);
  await tester.pump();
  await tester.tap(_submit);
}

final _amount = find.widgetWithText(TextFormField, 'Amount');
const _third = GroupMember(
  id: 'third-member',
  displayName: 'Zed',
  role: GroupRole.member,
  userId: null,
);

Future<void> _chooseThird(WidgetTester tester, String label) async {
  final field = find.widgetWithText(DropdownButtonFormField<String>, label);
  await tester.ensureVisible(field);
  await tester.pump();
  await tester.tap(field);
  await tester.pumpAndSettle();
  await tester.tap(find.text('Zed (Guest)').last);
}

/// The date on the form's date button.
String _shownDate(WidgetTester tester) => tester
    .widget<Text>(
      find.descendant(
        of: find.ancestor(
          of: find.byIcon(Icons.calendar_today_outlined),
          matching: find.bySubtype<OutlinedButton>(),
        ),
        matching: find.byType(Text),
      ),
    )
    .data!;

/// Picks the 15th of the month before the one the date picker opens on, which
/// is never the date shown and never after today.
Future<void> _pickEarlierDate(WidgetTester tester) async {
  final date = find.byIcon(Icons.calendar_today_outlined);
  await tester.ensureVisible(date);
  await tester.pump();
  await tester.tap(date);
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Previous month'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('15'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('OK'));
}

void main() {
  // A missed tap would make every "records nothing" expectation vacuous.
  setUp(() => WidgetController.hitTestWarningShouldBeFatal = true);
  tearDown(() => WidgetController.hitTestWarningShouldBeFatal = false);

  testWidgets('records in the session the form was opened under', (
    tester,
  ) async {
    final app = _App();
    await _openForm(tester, app);
    await tester.tap(_submit);
    await tester.pumpAndSettle();
    expect(app.recorded, ['record-settlement:${testUser.id}']);
    expect(find.byType(RecordSettlementScreen), findsNothing);
  });

  testWidgets('a token refresh for the same account keeps the form usable', (
    tester,
  ) async {
    final app = _App();
    await _openForm(tester, app);
    app.session.auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.tokenRefreshed,
        user: testUser,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(RecordSettlementScreen), findsOneWidget);
    await tester.tap(_submit);
    await tester.pumpAndSettle();
    expect(app.recorded, ['record-settlement:${testUser.id}']);
  });

  for (final change in SessionChange.values) {
    testWidgets('a tap before the next frame after ${change.name} records '
        'nothing', (tester) async {
      final app = _App();
      await _openForm(tester, app);
      final now = await app.session.change(tester, change, frame: false);
      expect(app.account, now);
      expect(_submit, findsOneWidget);
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(app.recorded, isEmpty, reason: 'calls=${app.log.calls}');
    });

    testWidgets('${change.name} with frames closes the form', (tester) async {
      final app = _App();
      await _openForm(tester, app);
      final now = await app.session.change(tester, change);
      expect(app.account, now);
      expect(find.byType(RecordSettlementScreen), findsNothing);
      expect(app.recorded, isEmpty);
    });
  }

  testWidgets('a same-account session replacement refuses a stale tap and '
      'closes the form', (tester) async {
    final app = _App();
    await _openForm(tester, app);
    _replaceSession(app, testUser);
    await tester.idle();
    expect(app.account, testUser.id);
    expect(_submit, findsOneWidget);
    await tester.tap(_submit);
    await tester.pumpAndSettle();
    expect(app.recorded, isEmpty, reason: 'calls=${app.log.calls}');
    expect(find.byType(RecordSettlementScreen), findsNothing);
  });

  testWidgets('a tap while the next account is still loading records nothing', (
    tester,
  ) async {
    final app = _App();
    await _openForm(tester, app);
    final profile = Completer<void>();
    final load = app.session.profiles.loadHandler!;
    app.session.profiles.loadHandler = () async {
      await profile.future;
      return load();
    };
    app.session.emitNow(SessionChange.switchAccount);
    await tester.idle();
    expect(app.account, otherUser.id);
    expect(_submit, findsOneWidget);
    await tester.tap(_submit);
    profile.complete();
    await tester.pumpAndSettle();
    expect(app.recorded, isEmpty, reason: 'calls=${app.log.calls}');
    expect(find.byType(RecordSettlementScreen), findsNothing);
  });

  group('a session change while a submission awaits', () {
    testWidgets('the record result reaches no other session', (tester) async {
      final app = _App();
      await _openForm(tester, app);
      final hold = app.settlements.hold = Completer<void>();
      await tester.tap(_submit);
      await tester.pump();
      expect(app.recorded, ['record-settlement:${testUser.id}']);
      await app.session.change(
        tester,
        SessionChange.switchAccount,
        frame: false,
      );
      final path = app.location;
      final loads = app.balances.loadBalancesCalls;
      hold.complete();
      await tester.idle();
      expect(app.balances.loadBalancesCalls, loads, reason: 'refreshed');
      expect(app.location, path);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    testWidgets('the screen refuses a record result even when its controller '
        'was not cleared', (tester) async {
      final app = _App();
      _keepRecordResultAcrossSessions(app);
      await _openForm(tester, app);
      final hold = app.settlements.hold = Completer<void>();
      await tester.tap(_submit);
      await tester.pump();
      await app.session.change(
        tester,
        SessionChange.switchAccount,
        frame: false,
      );
      final path = app.location;
      final loads = app.balances.loadBalancesCalls;
      hold.complete();
      await tester.idle();
      expect(app.balances.loadBalancesCalls, loads, reason: 'refreshed');
      expect(app.location, path);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    testWidgets('a rebuild under the next session before the form closes '
        'does not rebind it', (tester) async {
      final app = _App();
      _keepRecordResultAcrossSessions(app);
      await _openForm(tester, app);
      final hold = app.settlements.hold = Completer<void>();
      await tester.tap(_submit);
      await tester.pump();
      expect(app.recorded, ['record-settlement:${testUser.id}']);
      await app.session.change(
        tester,
        SessionChange.switchAccount,
        frame: false,
      );
      // Exactly one frame: the form builds under B, then its post-frame
      // close starts; it is still mounted when the record result arrives.
      await tester.pump();
      expect(find.byType(RecordSettlementScreen), findsOneWidget);
      final path = app.location;
      final loads = app.balances.loadBalancesCalls;
      hold.complete();
      await tester.idle();
      expect(app.balances.loadBalancesCalls, loads, reason: 'refreshed');
      expect(app.location, path);
      await tester.pumpAndSettle();
      expect(app.recorded, ['record-settlement:${testUser.id}']);
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    testWidgets('the refresh after a confirmed record navigates no other '
        'session', (tester) async {
      final app = _App();
      await _openForm(tester, app);
      final refresh = Completer<void>();
      final loads = app.balances.loadBalancesCalls;
      app.balances.loadBalancesHandler = () async {
        await refresh.future;
        return app.balances.balances;
      };
      final path = app.location;
      await tester.tap(_submit);
      await tester.pump();
      expect(app.recorded, ['record-settlement:${testUser.id}']);
      expect(app.balances.loadBalancesCalls, loads + 1, reason: 'no refresh');
      await app.session.change(
        tester,
        SessionChange.switchAccount,
        frame: false,
      );
      refresh.complete();
      await tester.idle();
      expect(app.location, path);
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });

    // Until its provider rebuilds, a controller whose repository was replaced
    // still calls its old session current, so only the provider can answer.
    // The app never replaces its repository, so this is defence in depth.
    testWidgets('the record result after the auth repository is replaced '
        'refreshes nothing', (tester) async {
      final app = _ReplaceableAuthApp();
      await _openForm(tester, app);
      final hold = app.settlements.hold = Completer<void>();
      await tester.tap(_submit);
      await tester.pump();
      // Leaving disposes the form's controller, so nothing clears its result.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(app.recorded, ['record-settlement:${testUser.id}']);
      final old = app.container.read(authenticationControllerProvider);
      final session = old.authenticatedSession;
      final loads = app.balances.loadBalancesCalls;
      final path = app.location;
      app.replaceAuth();
      expect(old.isCurrentSession(session), isTrue);
      hold.complete();
      await tester.idle();
      expect(app.balances.loadBalancesCalls, loads, reason: 'refreshed');
      expect(app.location, path);
      expect(app.account, isNull, reason: 'the repository was not replaced');
      expect(tester.takeException(), isNull);
    });
  });

  for (final change in [
    SessionChange.switchAccount,
    SessionChange.switchAndReturn,
  ]) {
    testWidgets('no frame after ${change.name} shows the entered amount', (
      tester,
    ) async {
      final app = _App();
      await _openForm(tester, app);
      expect(find.text('5.00'), findsOneWidget);
      await app.session.change(tester, change, frame: false);
      var frames = 0;
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
        if (find.byType(RecordSettlementScreen).evaluate().isNotEmpty) frames++;
        expect(find.text('5.00', skipOffstage: false), findsNothing);
      }
      expect(frames, greaterThan(0), reason: 'the form closed at once');
      await tester.pumpAndSettle();
      expect(find.byType(RecordSettlementScreen), findsNothing);
    });
  }

  // Each edit alone makes a different request, so it must not reuse the ID of
  // the failed one; a retry without an edit must.
  for (final (field, edit) in <(String, Future<void> Function(WidgetTester))>[
    ('amount', (tester) => tester.enterText(_amount, '6.00')),
    ('payer', (tester) => _chooseThird(tester, 'Paid by')),
    ('receiver', (tester) => _chooseThird(tester, 'Received by')),
    ('date', _pickEarlierDate),
  ]) {
    testWidgets('editing the $field after a failure sends a new operation ID', (
      tester,
    ) async {
      final app = _App();
      app.groups.membersByGroupId[testGroup.id] = const [
        testOwnerMember,
        testGuestMember,
        _third,
      ];
      await _openForm(tester, app);
      app.settlements.recordError = StateError('failed');
      final sent = <SettlementCreationInput>[];
      final shown = _shownDate(tester);
      for (final edits in [false, false, true]) {
        if (edits) await edit(tester);
        await tester.pumpAndSettle();
        await _scrollAndSubmit(tester);
        await tester.pumpAndSettle();
        sent.add(app.settlements.lastInput!);
      }
      final ids = app.settlements.operationIds;
      expect(ids, hasLength(3));
      expect(ids[1], ids[0], reason: 'a retry must keep its ID');
      expect(ids[2], isNot(ids[0]), reason: 'an edit is a new request');

      // The form sends local midnight of its date, in UTC.
      final original = sent.first.settledAt.toLocal();
      final (year, month, day) = (original.year, original.month, original.day);
      final earlier = DateTime(year, month - 1, 15);
      expect(sent[0].settledAt, DateTime(year, month, day).toUtc());
      expect(
        const DefaultMaterialLocalizations().formatMediumDate(original),
        shown,
      );
      expect(sent[1].settledAt, sent[0].settledAt);
      expect(
        sent[2].settledAt,
        field == 'date' ? earlier.toUtc() : sent[0].settledAt,
      );
      expect(sent[2].amount.minorUnits, field == 'amount' ? 600 : 500);
      expect(
        sent[2].payingMemberId,
        field == 'payer' ? _third.id : testOwnerMember.id,
      );
      expect(
        sent[2].receivingMemberId,
        field == 'receiver' ? _third.id : testGuestMember.id,
      );
    });
  }

  group('financial recovery', () {
    late _App app;
    late _Store store;
    late _Transport transport;

    /// Opens a filled form whose requests go through [transport].
    Future<void> start(WidgetTester tester) async {
      app = _App();
      store = _Store();
      transport = _Transport(() => app.account);
      app.settlements.operations = PendingFinancialOperations(
        store: store,
        transport: transport,
        currentAccountId: () => app.account,
      );
      await _openForm(tester, app);
    }

    Future<String> startWithUnknownOutcome(WidgetTester tester) async {
      await start(tester);
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(find.text(_unknownOutcome), findsOneWidget);
      final saved = await store.read(testUser.id);
      expect(saved, hasLength(1));
      expect(saved.single.status, FinancialOperationStatus.unknown);
      expect(transport.sent, ['${saved.single.id}:${testUser.id}']);
      // The error message pushed the button down; bring it back into view
      // while A is still signed in.
      await tester.ensureVisible(_submit);
      await tester.pump();
      return saved.single.id;
    }

    testWidgets('a retry in the same session reuses the original ID', (
      tester,
    ) async {
      final id = await startWithUnknownOutcome(tester);
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      // The form itself resubmits its original ID; recovery alone would
      // also reuse the pending ID, so the sends cannot prove this.
      expect(app.settlements.operationIds, [id, id]);
      expect(transport.sent, ['$id:${testUser.id}', '$id:${testUser.id}']);
      expect((await store.read(testUser.id)).single.id, id);
    });

    testWidgets('A unknown outcome is neither sent nor shown for B', (
      tester,
    ) async {
      final id = await startWithUnknownOutcome(tester);
      final before = Map.of(store.saved);
      await app.session.change(
        tester,
        SessionChange.switchAccount,
        frame: false,
      );
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(transport.sent, ['$id:${testUser.id}']);
      expect(store.saved, before);
      expect(store.saved[otherUser.id], isNull);
      expect(find.byType(RecordSettlementScreen), findsNothing);

      await _openForm(tester, app, start: false);
      expect(find.text(_unknownOutcome), findsNothing);
      expect(transport.sent, ['$id:${testUser.id}']);
    });

    testWidgets('A recovery is intact after A to B to A', (tester) async {
      final id = await startWithUnknownOutcome(tester);
      final saved = (await store.read(testUser.id)).single.toJson();
      await app.session.change(
        tester,
        SessionChange.switchAndReturn,
        frame: false,
      );
      expect(app.account, testUser.id);
      await tester.tap(_submit);
      await tester.pumpAndSettle();
      expect(transport.sent, ['$id:${testUser.id}']);
      expect(find.byType(RecordSettlementScreen), findsNothing);
      expect((await store.read(testUser.id)).single.toJson(), saved);

      // A new form in A's new session mints its own ID, but recovery matches
      // the unresolved operation by group, type and payload, so the send
      // retries the original identity rather than creating a second record.
      await _openForm(tester, app, start: false);
      expect(find.text(_unknownOutcome), findsNothing);
      await _scrollAndSubmit(tester);
      await tester.pumpAndSettle();
      expect(transport.sent, ['$id:${testUser.id}', '$id:${testUser.id}']);
      expect((await store.read(testUser.id)).single.id, id);
    });

    // The router keeps a page when only the group in its path changes.
    group('a form moved to another group', () {
      const request = (groupId: 'other-group', currencyCode: 'AUD');

      Future<void> moveTo(
        WidgetTester tester,
        String groupId, [
        SettlementDraft? draft,
      ]) async {
        app.container
            .read(appRouterProvider)
            .go(AppRoutes.newSettlementPath(groupId), extra: draft);
        // A held refresh shows a spinner, so the page may never settle. The
        // last frame shows the members the form starts with.
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        await tester.pump();
      }

      String entered(WidgetTester tester) =>
          tester.widget<TextFormField>(_amount).controller!.text;

      /// Makes balance loads from now on wait for the returned completer.
      Completer<void> holdBalances() {
        final hold = Completer<void>();
        app.balances.loadBalancesHandler = () async {
          await hold.future;
          return app.balances.balances;
        };
        return hold;
      }

      Future<void> startWithTwoGroups(WidgetTester tester) async {
        await start(tester);
        app.groups.groupsById[request.groupId] = AppGroup(
          id: request.groupId,
          name: 'Other trip',
          currencyCode: request.currencyCode,
          currentUserRole: GroupRole.owner,
        );
        app.groups.membersByGroupId[request.groupId] = const [
          _third,
          testOwnerMember,
          testGuestMember,
        ];
      }

      for (final (status, failure) in [
        (FinancialOperationStatus.unknown, _Transport.lost),
        (FinancialOperationStatus.rejected, _Transport.refused),
        (FinancialOperationStatus.confirmed, null),
      ]) {
        testWidgets('starts empty after the first result is ${status.name}, '
            'and keeps its record', (tester) async {
          await startWithTwoGroups(tester);
          final balances = holdBalances();
          transport.failure = failure;
          await tester.tap(_submit);
          await tester.pump();
          await tester.pump();
          final first = (await store.read(testUser.id)).single;
          expect(first.status, status);

          await moveTo(tester, request.groupId);
          expect(entered(tester), isEmpty);
          expect(find.text('Zed (Guest)'), findsOneWidget);
          expect(find.text(_unknownOutcome), findsNothing);
          expect(find.textContaining('went wrong'), findsNothing);
          expect(find.text('Settlement recorded.'), findsNothing);
          await _scrollAndSubmit(tester);
          await tester.pump();
          expect(transport.sent, hasLength(1), reason: 'sent by itself');

          transport.failure = null;
          await tester.enterText(_amount, '7.00');
          await _scrollAndSubmit(tester);
          balances.complete();
          await tester.pumpAndSettle();
          final saved = await store.read(testUser.id);
          expect(saved, hasLength(2));
          final kept = saved.singleWhere((entry) => entry.id == first.id);
          expect(kept.toJson(), first.toJson());
          final second = saved.singleWhere((entry) => entry.id != first.id);
          expect(second.groupId, request.groupId);
          expect(second.payload['p_amount_minor'], 700);
          expect(second.status, FinancialOperationStatus.confirmed);
          expect(app.settlements.operationIds, [first.id, second.id]);
          expect(find.byType(RecordSettlementScreen), findsNothing);
          expect(tester.takeException(), isNull);
        });
      }

      // Typing in the second form would give it a new ID in any case.
      testWidgets('sends a suggestion as it is under an ID of its own', (
        tester,
      ) async {
        await startWithTwoGroups(tester);
        await tester.tap(_submit);
        await tester.pumpAndSettle();
        final first = (await store.read(testUser.id)).single;
        expect(first.status, FinancialOperationStatus.unknown);

        final page = find.byType(GroupDetailScreen, skipOffstage: false);
        final draft = SettlementDraft(
          payingMemberId: testGuestMember.id,
          receivingMemberId: _third.id,
          amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 211),
        );
        await moveTo(
          tester,
          request.groupId,
          bindToSession(tester.element(page) as WidgetRef, draft),
        );
        expect(entered(tester), '2.11');
        transport.failure = null;
        await _scrollAndSubmit(tester);
        await tester.pumpAndSettle();

        final ids = app.settlements.operationIds;
        expect(ids, [first.id, isNot(first.id)]);
        final saved = await store.read(testUser.id);
        expect(saved, hasLength(2));
        final kept = saved.singleWhere((entry) => entry.id == first.id);
        expect(kept.toJson(), first.toJson());
        final second = saved.singleWhere((entry) => entry.id != first.id);
        expect(second.id, ids.last);
        expect(second.groupId, request.groupId);
        expect(second.payload['p_group_id'], request.groupId);
        expect(second.payload['p_paying_member_id'], testGuestMember.id);
        expect(second.payload['p_receiving_member_id'], _third.id);
        expect(second.payload['p_amount_minor'], 211);
        expect(second.status, FinancialOperationStatus.confirmed);
        expect(tester.takeException(), isNull);
      });

      testWidgets('stays open and unrecorded when the first result '
          'arrives', (tester) async {
        await startWithTwoGroups(tester);
        transport.failure = null;
        final hold = app.settlements.hold = Completer<void>();
        await tester.tap(_submit);
        await tester.pump();
        // Keeps the first group's data loaded, as an open page would.
        final first = (groupId: testGroup.id, currencyCode: 'AUD');
        for (final provider in [
          groupBalancesControllerProvider(first),
          settlementHistoryControllerProvider(first),
        ]) {
          final page = app.container.listen(provider, (_, _) {});
          addTearDown(page.close);
        }
        await moveTo(tester, request.groupId);
        await tester.enterText(_amount, '7.00');
        await tester.pumpAndSettle();
        final balances = app.balances.loadBalancesCalls;
        final history = app.settlements.loadCalls;
        hold.complete();
        await tester.pumpAndSettle();
        expect(app.balances.loadBalancesCalls, balances + 1);
        expect(app.balances.lastGroupId, testGroup.id);
        expect(app.settlements.loadCalls, history + 1);
        expect(find.text('Settlement recorded.'), findsNothing);
        expect(entered(tester), '7.00');
        expect(transport.sent, hasLength(1));

        // Back in the first group the form is new, as when reopened.
        await moveTo(tester, testGroup.id);
        expect(entered(tester), isEmpty);
        expect(tester.takeException(), isNull);
      });
    });
  });
}
