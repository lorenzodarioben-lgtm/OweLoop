import 'dart:async';
import 'dart:convert';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const requestA = 'aaaaaaaa-1111-4111-8111-111111111111';
const requestB = 'bbbbbbbb-2222-4222-8222-222222222222';
const payloadA = {'p_description': 'Dinner of A'};
const payloadB = {'p_description': 'Taxi of B'};

PendingFinancialOperation saved(
  String id,
  String account,
  Map<String, dynamic> payload,
) => PendingFinancialOperation(
  id: id,
  accountId: account,
  type: 'expense',
  groupId: 'group',
  payload: payload,
  status: FinancialOperationStatus.unknown,
  createdAt: DateTime.utc(2026),
);

/// Keeps each account's records as text, as the device does, so a test can
/// compare a stored request exactly.
class SavedRequests implements FinancialOperationStore {
  final Map<String, String> stored = {
    testUser.id: jsonEncode([saved(requestA, testUser.id, payloadA).toJson()]),
    otherUser.id: jsonEncode([
      saved(requestB, otherUser.id, payloadB).toJson(),
    ]),
  };

  /// The account of each read, in order.
  final List<String> reads = [];

  /// The next read waits for this completer and returns what it completes
  /// with.
  Completer<List<PendingFinancialOperation>>? holdRead;

  /// While set, reads wait for this completer before they return.
  Completer<void>? gate;

  PendingFinancialOperation only(String account) =>
      PendingFinancialOperation.fromJson(
        Map<String, dynamic>.from(
          (jsonDecode(stored[account]!) as List).single as Map,
        ),
      );

  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async {
    reads.add(accountId);
    final hold = holdRead;
    holdRead = null;
    if (hold != null) return hold.future;
    await gate?.future;
    return [
      for (final json in jsonDecode(stored[accountId]!) as List)
        PendingFinancialOperation.fromJson(
          Map<String, dynamic>.from(json as Map),
        ),
    ];
  }

  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {
    stored[accountId] = jsonEncode([
      for (final operation in operations) operation.toJson(),
    ]);
  }
}

class RecordingTransport implements FinancialOperationTransport {
  /// The operation id and payload of each request sent.
  final List<(String, Map<String, dynamic>)> submits = [];

  /// The operation id of each status check sent.
  final List<String> lookups = [];

  /// The next request or status check waits for this completer.
  Completer<void>? hold;

  Future<void> _held() async {
    final held = hold;
    hold = null;
    if (held != null) await held.future;
  }

  @override
  Future<Map<String, dynamic>> submit(
    String type,
    Map<String, dynamic> payload,
    String operationId,
  ) async {
    submits.add((operationId, payload));
    await _held();
    return {'id': 'expense'};
  }

  @override
  Future<Map<String, dynamic>?> lookup(String operationId) async {
    lookups.add(operationId);
    await _held();
    return {
      'operation_type': 'expense',
      'group_id': 'group',
      'expense_id': 'expense',
    };
  }

  @override
  bool isDefinitiveRejection(Object error) => false;
}

enum Change {
  signOut(SessionChange.signOut),
  switchAccount(SessionChange.switchAccount),
  switchAndReturn(SessionChange.switchAndReturn),

  /// The same account gets a new session.
  replaceSameAccount(null);

  const Change(this.shared);
  final SessionChange? shared;

  /// The account signed in afterwards.
  String? get account => switch (this) {
    signOut => null,
    switchAccount => otherUser.id,
    switchAndReturn || replaceSameAccount => testUser.id,
  };
}

typedef Fixture = ({
  SessionApp app,
  SavedRequests store,
  RecordingTransport transport,
});

/// Starts as A; [open] shows A's Pending submissions screen.
Future<Fixture> start(WidgetTester tester, {bool open = true}) async {
  final app = SessionApp();
  final store = SavedRequests();
  final transport = RecordingTransport();
  app.overrides.add(
    pendingFinancialOperationsProvider.overrideWithValue(
      PendingFinancialOperations(
        store: store,
        transport: transport,
        currentAccountId: () => app.account,
      ),
    ),
  );
  await app.start(tester);
  if (open) {
    app.container.read(appRouterProvider).go(AppRoutes.pendingOperations);
    await tester.pumpAndSettle();
    expect(find.text('Dinner of A'), findsOneWidget);
  }
  return (app: app, store: store, transport: transport);
}

/// Moves the session without pumping a frame, so the screen drawn for the
/// previous session is still mounted.
Future<void> changeWithoutFrame(
  WidgetTester tester,
  SessionApp app,
  Change change,
) async {
  final auth = app.container.read(authenticationControllerProvider);
  final before = auth.authenticatedSession;
  expect(auth.isCurrentSession(before), isTrue);
  final shared = change.shared;
  if (shared == null) {
    app.session.auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.userUpdated,
        user: testUser,
      ),
    );
    await tester.idle();
  } else {
    await app.session.change(tester, shared, frame: false);
  }
  expect(app.account, change.account);
  expect(auth.isCurrentSession(before), isFalse);
}

/// Activates [control] as a screen reader does. A missing node or action is
/// ignored silently, so both are checked first.
void activate(WidgetTester tester, Finder control) {
  final node = tester.getSemantics(control);
  expect(node.attached, isTrue, reason: 'no semantics node to activate');
  expect(
    node.getSemanticsData().hasAction(SemanticsAction.tap),
    isTrue,
    reason: 'the node cannot be activated',
  );
  tester.binding.performSemanticsAction(
    SemanticsActionEvent(
      type: SemanticsAction.tap,
      viewId: tester.view.viewId,
      nodeId: node.id,
    ),
  );
}

final retry = find.widgetWithText(TextButton, 'Retry saved request');
final check = find.widgetWithText(TextButton, 'Check status');
final refresh = find.byTooltip('Refresh saved submissions');
Finder anywhere(String text) => find.textContaining(text, skipOffstage: false);

/// The screen's outcome or failure message, whatever its text: the screen
/// announces it as a live region.
final message = find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.liveRegion == true,
  description: 'a live region',
  skipOffstage: false,
);
void expectNoMessage() => expect(message, findsNothing);

/// The list of the account signed in after [change], and nothing of A's
/// after A left.
void expectOwnList(Change change) {
  expect(
    anywhere('Dinner of A'),
    change.account == testUser.id ? findsOneWidget : findsNothing,
  );
  expect(
    anywhere(requestA),
    change.account == testUser.id ? findsOneWidget : findsNothing,
  );
  expect(
    anywhere('Taxi of B'),
    change.account == otherUser.id ? findsOneWidget : findsNothing,
  );
  expect(
    find.widgetWithText(AppBar, 'Pending submissions'),
    change == Change.signOut ? findsNothing : findsOneWidget,
  );
}

void main() {
  for (final change in Change.values) {
    group('after ${change.name}', () {
      for (final (name, control) in [
        ('Retry', retry),
        ('Check status', check),
        ('Refresh', refresh),
      ]) {
        testWidgets('a stale $name does nothing and the stored requests stay', (
          tester,
        ) async {
          final (:app, :store, :transport) = await start(tester);
          final before = Map.of(store.stored);
          await changeWithoutFrame(tester, app, change);
          final reads = store.reads.length;

          activate(tester, control);
          await tester.idle();
          expect(transport.submits, isEmpty);
          expect(transport.lookups, isEmpty);
          expect(store.reads, hasLength(reads));

          await tester.pumpAndSettle();
          expect(transport.submits, isEmpty);
          expect(transport.lookups, isEmpty);
          expect(store.stored, before);
          expectNoMessage();
          expectOwnList(change);
          expect(tester.takeException(), isNull);
        });
      }

      testWidgets('the text of the previous session is gone after one frame', (
        tester,
      ) async {
        final (:app, :store, transport: _) = await start(tester);
        // No list loads until the gate opens, so any text here is the
        // previous session's.
        final gate = store.gate = Completer<void>();
        final before = Map.of(store.stored);
        await changeWithoutFrame(tester, app, change);
        expect(anywhere('Dinner of A'), findsOneWidget);

        await tester.pump();
        expect(anywhere('Dinner of A'), findsNothing);
        expect(anywhere(requestA), findsNothing);
        expect(store.stored, before);

        gate.complete();
        await tester.pumpAndSettle();
        expectOwnList(change);
        expect(tester.takeException(), isNull);
      });

      for (final fails in [false, true]) {
        final how = fails ? 'fails' : 'succeeds';

        testWidgets('a retry in flight that $how shows nothing in the new '
            'session and keeps the original request', (tester) async {
          final (:app, :store, :transport) = await start(tester);
          final others = store.stored[otherUser.id];
          final hold = transport.hold = Completer<void>();
          await tester.tap(retry);
          await tester.pump();
          expect(transport.submits, hasLength(1));
          await changeWithoutFrame(tester, app, change);
          await tester.pump();

          fails ? hold.completeError(StateError('offline')) : hold.complete();
          await tester.pumpAndSettle();
          expectNoMessage();
          expectOwnList(change);
          expect(transport.submits.map((sent) => sent.$1), [requestA]);
          final request = store.only(testUser.id);
          expect(request.id, requestA);
          expect(request.payload, payloadA);
          expect(
            request.status,
            fails
                ? FinancialOperationStatus.unknown
                : isNot(FinancialOperationStatus.rejected),
          );
          expect(store.stored[otherUser.id], others);
          expect(tester.takeException(), isNull);
        });

        testWidgets('a status check in flight that $how shows nothing in the '
            'new session', (tester) async {
          final (:app, :store, :transport) = await start(tester);
          final hold = transport.hold = Completer<void>();
          await tester.tap(check);
          await tester.pump();
          expect(transport.lookups, [requestA]);
          await changeWithoutFrame(tester, app, change);
          await tester.pump();

          fails ? hold.completeError(StateError('offline')) : hold.complete();
          await tester.pumpAndSettle();
          expectNoMessage();
          expectOwnList(change);
          expect(transport.submits, isEmpty);
          expect(store.only(testUser.id).payload, payloadA);
          expect(tester.takeException(), isNull);
        });

        testWidgets('a load in flight that $how is dropped', (tester) async {
          final (:app, :store, transport: _) = await start(tester);
          final before = Map.of(store.stored);
          final late = store.holdRead =
              Completer<List<PendingFinancialOperation>>();
          await tester.tap(refresh);
          await tester.pump();
          expect(store.holdRead, isNull, reason: 'the load is not held');
          await changeWithoutFrame(tester, app, change);
          await tester.pumpAndSettle();
          expectOwnList(change);

          if (fails) {
            late.completeError(StateError('locked'));
          } else {
            late.complete([
              saved(requestA, testUser.id, {'p_description': 'Late list of A'}),
            ]);
          }
          await tester.pumpAndSettle();
          expect(anywhere('Late list of A'), findsNothing);
          expectNoMessage();
          expectOwnList(change);
          expect(store.stored, before);
          expect(tester.takeException(), isNull);
        });
      }
    });
  }

  testWidgets('a failure message of the previous session is gone after one '
      'frame', (tester) async {
    final (:app, :store, transport: _) = await start(tester);
    final late = store.holdRead = Completer<List<PendingFinancialOperation>>();
    await tester.tap(refresh);
    late.completeError(StateError('locked'));
    await tester.pumpAndSettle();
    expect(anywhere('could not be loaded'), findsOneWidget);

    final next = store.holdRead = Completer<List<PendingFinancialOperation>>();
    await changeWithoutFrame(tester, app, Change.switchAccount);
    await tester.pump();
    expect(anywhere('could not be loaded'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    // An empty list is reported as empty, not as the earlier failure.
    next.complete([]);
    await tester.pumpAndSettle();
    expect(find.text('No saved submissions for this account.'), findsOneWidget);
    expectNoMessage();
  });

  testWidgets('the result of an action in the previous session does not '
      'return with the next list', (tester) async {
    final (:app, store: _, transport: _) = await start(tester);
    await tester.tap(retry);
    await tester.pumpAndSettle();
    expect(anywhere('saved request is confirmed'), findsOneWidget);

    await changeWithoutFrame(tester, app, Change.switchAccount);
    await tester.pumpAndSettle();
    expectNoMessage();
    expectOwnList(Change.switchAccount);
  });

  testWidgets('the list of the previous session does not return when the '
      'next list cannot be loaded', (tester) async {
    final (:app, :store, transport: _) = await start(tester);
    final next = store.holdRead = Completer<List<PendingFinancialOperation>>();
    await changeWithoutFrame(tester, app, Change.switchAccount);
    next.completeError(StateError('locked'));
    await tester.pumpAndSettle();
    expect(anywhere('could not be loaded'), findsOneWidget);
    expect(anywhere('Dinner of A'), findsNothing);
    expect(anywhere(requestA), findsNothing);
  });

  testWidgets('B can retry its own request while the request of A is still in '
      'flight, and the end of A\'s leaves B\'s busy', (tester) async {
    final (:app, :store, :transport) = await start(tester);
    final holdA = transport.hold = Completer<void>();
    await tester.tap(retry);
    await tester.pump();
    await changeWithoutFrame(tester, app, Change.switchAccount);
    await tester.pumpAndSettle();

    final holdB = transport.hold = Completer<void>();
    await tester.tap(retry);
    await tester.pump();
    expect(transport.submits.map((sent) => sent.$1), [requestA, requestB]);
    holdA.complete();
    await tester.pumpAndSettle();
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    expectNoMessage();

    holdB.complete();
    await tester.pumpAndSettle();
    expect(anywhere('saved request is confirmed'), findsOneWidget);
    expect(store.only(otherUser.id).status, FinancialOperationStatus.confirmed);
  });

  // The stale tap is refused, but the request stays recoverable: the user's
  // new decision sends the original request once.
  for (final change in [Change.switchAndReturn, Change.replaceSameAccount]) {
    testWidgets('a new Retry after ${change.name} sends the original request '
        'once', (tester) async {
      final (:app, :store, :transport) = await start(tester);
      await changeWithoutFrame(tester, app, change);
      activate(tester, retry);
      await tester.pumpAndSettle();
      expect(transport.submits, isEmpty);

      activate(tester, retry);
      await tester.pumpAndSettle();
      expect(transport.submits.single.$1, requestA);
      expect(transport.submits.single.$2, payloadA);
      expect(anywhere('saved request is confirmed'), findsOneWidget);
      expect(
        store.only(testUser.id).status,
        FinancialOperationStatus.confirmed,
      );
    });
  }

  // Both taps arrive before the redraw that disables the buttons.
  testWidgets('Retry activated twice in one frame sends once, and the first '
      'completes normally', (tester) async {
    final (app: _, :store, :transport) = await start(tester);
    final hold = transport.hold = Completer<void>();
    activate(tester, retry);
    activate(tester, retry);
    await tester.idle();
    await tester.pump();
    expect(transport.submits.map((sent) => sent.$1), [requestA]);
    expectNoMessage();
    expect(tester.widget<TextButton>(retry).onPressed, isNull);
    expect(tester.widget<TextButton>(check).onPressed, isNull);
    expect(
      tester
          .widget<IconButton>(find.widgetWithIcon(IconButton, Icons.refresh))
          .onPressed,
      isNull,
    );

    hold.complete();
    await tester.pumpAndSettle();
    expect(transport.submits, hasLength(1));
    expect(message, findsOneWidget);
    expect(anywhere('saved request is confirmed'), findsOneWidget);
    expect(store.only(testUser.id).id, requestA);
    expect(store.only(testUser.id).status, FinancialOperationStatus.confirmed);
  });

  // Controls: activated the same way in its own session, each action works.
  testWidgets('Retry in its own session sends the original request', (
    tester,
  ) async {
    final (app: _, :store, :transport) = await start(tester);
    activate(tester, retry);
    await tester.pumpAndSettle();
    expect(transport.submits.single.$1, requestA);
    expect(transport.submits.single.$2, payloadA);
    expect(anywhere('saved request is confirmed'), findsOneWidget);
    expect(store.only(testUser.id).id, requestA);
    expect(store.only(testUser.id).status, FinancialOperationStatus.confirmed);
    expect(retry, findsNothing, reason: 'the list was not reloaded');
  });

  testWidgets('Check status in its own session looks the request up, and '
      'Refresh works afterwards', (tester) async {
    final (app: _, :store, :transport) = await start(tester);
    activate(tester, check);
    await tester.pumpAndSettle();
    expect(transport.lookups, [requestA]);
    expect(transport.submits, isEmpty);
    expect(anywhere('server confirmed'), findsOneWidget);
    final reads = store.reads.length;
    activate(tester, refresh);
    await tester.pumpAndSettle();
    expect(store.reads, hasLength(reads + 1));
  });

  testWidgets('Refresh in its own session reads the list once more', (
    tester,
  ) async {
    final (app: _, :store, transport: _) = await start(tester);
    expect(store.reads, [testUser.id]);
    activate(tester, refresh);
    await tester.pumpAndSettle();
    expect(store.reads, [testUser.id, testUser.id]);
    expect(find.text('Dinner of A'), findsOneWidget);
  });
}
