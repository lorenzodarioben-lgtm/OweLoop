import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/balances/domain/balance_models.dart';
import 'package:oweloop/features/balances/state/balances_controller.dart';
import 'package:oweloop/features/balances/state/balances_providers.dart';
import 'package:oweloop/features/expenses/domain/exact_money.dart';
import 'package:oweloop/features/expenses/presentation/session_bound_dialog.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/repayments/presentation/repayment_suggestions_section.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';
import 'package:oweloop/features/settlements/presentation/record_settlement_screen.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/balances_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

final record = find.widgetWithText(OutlinedButton, 'Record');
final form = find.byType(RecordSettlementScreen, skipOffstage: false);

/// The guest owes the owner [minorUnits].
List<GroupBalance> guestOwes(int minorUnits) => [
  GroupBalance(
    groupMemberId: testOwnerMember.id,
    displayName: 'Taylor',
    role: GroupRole.owner,
    isRemoved: false,
    isGuest: false,
    isCurrentUser: true,
    netBalance: ExactMoney(currencyCode: 'AUD', minorUnits: minorUnits),
  ),
  GroupBalance(
    groupMemberId: testGuestMember.id,
    displayName: 'Morgan',
    role: GroupRole.member,
    isRemoved: false,
    isGuest: true,
    isCurrentUser: false,
    netBalance: ExactMoney(currencyCode: 'AUD', minorUnits: -minorUnits),
  ),
];

/// Activates [button] as a screen reader does, which needs no frame. A missing
/// node or action is ignored silently, so both are checked.
void activate(WidgetTester tester, Finder button) {
  final node = tester.getSemantics(button);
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

/// Runs [change], or replaces the session of the same account when null,
/// without pumping a frame, and checks that the session really moved.
Future<void> changeWithoutFrame(
  WidgetTester tester,
  AuthenticationController auth,
  Session session,
  SessionChange? change,
) async {
  final before = auth.authenticatedSession;
  expect(auth.isCurrentSession(before), isTrue);
  if (change == null) {
    session.auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.userUpdated,
        user: testUser,
      ),
    );
    await tester.idle();
  } else {
    await session.change(tester, change, frame: false);
  }
  expect(
    auth.state.user?.id,
    change == null ? testUser.id : finalAccount[change],
  );
  expect(auth.isCurrentSession(before), isFalse);
}

/// Renames A to the same display name, then runs microtasks without a frame.
/// The auth controller publishes a new state for the same session. Fails
/// unless it notified at least twice and kept A's session object.
Future<void> notifyKeepingSession(WidgetTester tester, SessionApp app) async {
  final auth = app.container.read(authenticationControllerProvider);
  final session = auth.authenticatedSession;
  var notified = 0;
  void count() => notified++;
  auth.addListener(count);
  app.session.profiles.completeHandler = () async => AppProfile(
    id: testUser.id,
    displayName: 'Taylor',
    onboardingCompletedAt: DateTime.utc(2026, 7, 28),
  );
  await auth.completeProfile(displayName: 'Taylor');
  await tester.idle();
  auth.removeListener(count);
  expect(notified, greaterThanOrEqualTo(2));
  expect(auth.isCurrentSession(session), isTrue);
  expect(app.account, testUser.id);
}

String changeName(SessionChange? change) =>
    change?.name ?? 'a same-account session replacement';

/// Starts as A on Group details. A is suggested 30.00 and B 45.00.
Future<SessionApp> openGroup(WidgetTester tester) async {
  final app = SessionApp();
  await app.start(tester);
  (app.container.read(balancesRepositoryProvider) as FakeBalancesRepository)
      .loadBalancesHandler = () async =>
      guestOwes(app.account == otherUser.id ? 4500 : 3000);
  app.container
      .read(appRouterProvider)
      .go(AppRoutes.groupDetailPath(testGroup.id));
  await tester.pumpAndSettle();
  await showRecord(tester);
  return app;
}

Future<void> showRecord(WidgetTester tester) async {
  await tester.scrollUntilVisible(
    record,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

void expectPrefilled(WidgetTester tester, String amount) {
  expect(find.text('Record a repayment'), findsOneWidget);
  String? chosen(String label) => tester
      .state<FormFieldState<String>>(
        find.widgetWithText(DropdownButtonFormField<String>, label),
      )
      .value;
  expect(chosen('Paid by'), testGuestMember.id);
  expect(chosen('Received by'), testOwnerMember.id);
  expect(
    tester
        .widget<TextFormField>(find.byKey(const Key('settlement-amount-input')))
        .controller!
        .text,
    amount,
  );
}

void main() {
  testWidgets('Record in its own session opens the form with the suggestion', (
    tester,
  ) async {
    await openGroup(tester);
    activate(tester, record);
    await tester.pumpAndSettle();
    expectPrefilled(tester, '30.00');
    expect(tester.takeException(), isNull);
  });

  for (final change in [...SessionChange.values, null]) {
    testWidgets('Record activated before the next frame after '
        '${changeName(change)} opens nothing', (tester) async {
      final app = await openGroup(tester);
      final router = app.container.read(appRouterProvider);
      await changeWithoutFrame(
        tester,
        app.container.read(authenticationControllerProvider),
        app.session,
        change,
      );
      final before = router.routeInformationProvider.value;
      activate(tester, record);
      // Read before any redirect: after a sign-out the router would hide the
      // form even if the suggestion had been sent to it.
      expect(
        router.routeInformationProvider.value.uri,
        before.uri,
        reason: 'a stale Record navigated',
      );
      await tester.pumpAndSettle();
      expect(find.text('Record a repayment'), findsNothing);
      expect(tester.takeException(), isNull);
      if (change == SessionChange.signOut) {
        expect(find.text('Sign in'), findsWidgets);
        return;
      }

      // The next session's own Record carries its own suggestion.
      expect(find.text('Group details'), findsOneWidget);
      await showRecord(tester);
      activate(tester, record);
      await tester.pumpAndSettle();
      expectPrefilled(
        tester,
        change == SessionChange.switchAccount ? '45.00' : '30.00',
      );
      expect(tester.takeException(), isNull);
    });
  }

  // The tap is accepted in A's session, then GoRouter builds the form on a
  // later frame. The change lands in between, so the form's first build
  // already runs in the next session and must not take A's suggestion.
  for (final change in [...SessionChange.values, null]) {
    testWidgets('a Record tap still opening across ${changeName(change)} '
        'shows none of its suggestion', (tester) async {
      final app = await openGroup(tester);
      final router = app.container.read(appRouterProvider);
      activate(tester, record);
      expect(
        router.routeInformationProvider.value.uri.path,
        AppRoutes.newSettlementPath(testGroup.id),
        reason: 'the tap did not navigate',
      );
      expect(form, findsNothing);
      await changeWithoutFrame(
        tester,
        app.container.read(authenticationControllerProvider),
        app.session,
        change,
      );
      expect(form, findsNothing);
      var built = false;
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
        built |= form.evaluate().isNotEmpty;
        expect(
          find.descendant(
            of: form,
            matching: find.byWidgetPredicate(
              (widget) => widget is Text || widget is EditableText,
              skipOffstage: false,
            ),
            skipOffstage: false,
          ),
          findsNothing,
          reason: 'frame $frame shows a form',
        );
      }
      await tester.pumpAndSettle();
      expect(form, findsNothing);
      expect(app.settlements.lastInput, isNull);
      expect(tester.takeException(), isNull);
      if (change == SessionChange.signOut) {
        expect(find.text('Sign in'), findsWidgets);
        return;
      }
      expect(built, isTrue, reason: 'the pending form was never built');
      expect(find.widgetWithText(AppBar, 'Group details'), findsOneWidget);

      // The next session's own Record still opens its own suggestion.
      await showRecord(tester);
      activate(tester, record);
      await tester.pumpAndSettle();
      expectPrefilled(
        tester,
        change == SessionChange.switchAccount ? '45.00' : '30.00',
      );
    });
  }

  testWidgets('an open form keeps its entries across a route refresh, a token '
      'refresh and a same-session notification', (tester) async {
    final app = await openGroup(tester);
    activate(tester, record);
    await tester.pumpAndSettle();
    expectPrefilled(tester, '30.00');
    await tester.enterText(
      find.byKey(const Key('settlement-amount-input')),
      '12.00',
    );
    app.container.read(appRouterProvider).refresh();
    await tester.pumpAndSettle();
    expectPrefilled(tester, '12.00');
    app.session.auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.tokenRefreshed,
        user: testUser,
      ),
    );
    await tester.pumpAndSettle();
    expectPrefilled(tester, '12.00');
    await notifyKeepingSession(tester, app);
    await tester.pumpAndSettle();
    expectPrefilled(tester, '12.00');
    expect(tester.takeException(), isNull);
  });

  // An opener that forgets to bind its draft is refused rather than trusted.
  testWidgets('a form opened with an unbound suggestion closes without it', (
    tester,
  ) async {
    final app = await openGroup(tester);
    app.container
        .read(appRouterProvider)
        .go(
          AppRoutes.newSettlementPath(testGroup.id),
          extra: SettlementDraft(
            payingMemberId: testGuestMember.id,
            receivingMemberId: testOwnerMember.id,
            amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 3000),
          ),
        );
    await tester.pump();
    expect(form, findsOneWidget);
    expect(find.byType(TextFormField, skipOffstage: false), findsNothing);
    await tester.pumpAndSettle();
    expect(form, findsNothing);
    expect(find.widgetWithText(AppBar, 'Group details'), findsOneWidget);
  });

  // The router keeps the page when only the group in its path changes, but
  // the suggestion belongs to one group and one session.
  for (final isStale in [false, true]) {
    testWidgets(
      'a form moved to another group with '
      '${isStale ? 'an earlier session\'s suggestion shows none of it' : 'its suggestion shows that one'}',
      (tester) async {
        final app = await openGroup(tester);
        app.groups.groupsById['other-group'] = const AppGroup(
          id: 'other-group',
          name: 'Other trip',
          currencyCode: 'AUD',
          currentUserRole: GroupRole.owner,
        );
        app.groups.membersByGroupId['other-group'] = const [
          testOwnerMember,
          testGuestMember,
        ];
        final draft = bindToSession(
          tester.element(find.byType(RepaymentSuggestionsSection)) as WidgetRef,
          SettlementDraft(
            payingMemberId: testGuestMember.id,
            receivingMemberId: testOwnerMember.id,
            amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 7700),
          ),
        );
        if (isStale) {
          await changeWithoutFrame(
            tester,
            app.container.read(authenticationControllerProvider),
            app.session,
            null,
          );
          await tester.pumpAndSettle();
          await showRecord(tester);
        }
        activate(tester, record);
        await tester.pumpAndSettle();
        expectPrefilled(tester, '30.00');
        app.container
            .read(appRouterProvider)
            .go(AppRoutes.newSettlementPath('other-group'), extra: draft);
        if (isStale) {
          await tester.pump();
          expect(form, findsOneWidget);
          expect(find.byType(TextFormField, skipOffstage: false), findsNothing);
          await tester.pumpAndSettle();
          expect(form, findsNothing);
        } else {
          await tester.pumpAndSettle();
          expectPrefilled(tester, '77.00');
        }
        expect(app.settlements.lastInput, isNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  // The balances here never reload and the parent never rebuilds, so only the
  // section itself can notice the new session.
  for (final change in [
    SessionChange.switchAccount,
    SessionChange.switchAndReturn,
    null,
  ]) {
    testWidgets('Record works again one frame after ${changeName(change)} '
        'without a balance reload', (tester) async {
      final session = Session();
      final opened = <Object?>[];
      final router = GoRouter(
        routes: [
          GoRoute(
            path: '/',
            builder: (_, _) => const Scaffold(
              body: RepaymentSuggestionsSection(group: testGroup),
            ),
          ),
          GoRoute(
            path: AppRoutes.newSettlement,
            builder: (_, state) {
              opened.add(state.extra);
              return const Text('Form');
            },
          ),
        ],
      );
      addTearDown(router.dispose);
      final balances = GroupBalancesController(
        groupId: testGroup.id,
        currencyCode: testGroup.currencyCode,
        repository: FakeBalancesRepository(balances: guestOwes(3000)),
      );
      await balances.load();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authRepositoryProvider.overrideWithValue(session.auth),
            profileRepositoryProvider.overrideWithValue(session.profiles),
            groupBalancesControllerProvider.overrideWith((_, _) => balances),
          ],
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      final auth = ProviderScope.containerOf(
        tester.element(find.byType(MaterialApp)),
        listen: false,
      ).read(authenticationControllerProvider);
      await tester.pumpAndSettle();

      await changeWithoutFrame(tester, auth, session, change);
      activate(tester, record);
      await tester.pump();
      expect(opened, isEmpty);

      activate(tester, record);
      await tester.pumpAndSettle();
      expect(find.text('Form'), findsOneWidget);
      final draft = opened.last! as SettlementDraft;
      expect(draft.payingMemberId, testGuestMember.id);
      expect(draft.receivingMemberId, testOwnerMember.id);
      expect(draft.amount.minorUnits, 3000);
      expect(tester.takeException(), isNull);
    });
  }
}
