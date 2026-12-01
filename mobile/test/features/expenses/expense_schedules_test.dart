import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/app/app_bootstrap.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/balances/state/balances_providers.dart';
import 'package:oweloop/features/expenses/data/expense_schedules_repository.dart';
import 'package:oweloop/features/expenses/data/expense_templates_repository.dart';
import 'package:oweloop/features/expenses/domain/expense_schedule.dart';
import 'package:oweloop/features/expenses/domain/expense_template.dart';
import 'package:oweloop/features/expenses/state/expenses_providers.dart';
import 'package:oweloop/features/expenses/presentation/expense_schedules_screen.dart';
import 'package:oweloop/features/expenses/presentation/expense_templates_screen.dart';
import 'package:oweloop/features/groups/state/groups_providers.dart';
import 'package:oweloop/features/settlements/state/settlements_providers.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/balances_fakes.dart';
import '../../fakes/expense_schedules_fakes.dart';
import '../../fakes/expenses_fakes.dart';
import '../../fakes/expense_templates_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_fakes.dart';
import '../../fakes/settlements_fakes.dart';

const scheduleFailure =
    'Schedule could not be saved. Check name, date, timezone and current permissions, then retry.';

Future<void> reopen(WidgetTester tester, String screen) async {
  await tester.tap(find.text('Weekend trip'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip(screen));
  await tester.pumpAndSettle();
}

void main() {
  test(
    'calendar entry rejects normalized invalid dates and accepts leap day',
    () {
      expect(calendarDateError('2024-02-29'), isNull);
      expect(calendarDateError('2023-02-29'), isNotNull);
      expect(calendarDateError('2026-13-01'), isNotNull);
      expect(calendarDateError('1999-12-31'), isNotNull);
      expect(calendarDateError('2026-1-1'), isNotNull);
    },
  );
  Future<void> open(
    WidgetTester tester,
    ScheduleFake schedules,
    FakeExpensesRepository expenses, {
    Session? session,
    FakeExpenseTemplatesRepository? templates,
    String screen = 'Recurring drafts',
  }) async {
    final groups = FakeGroupsRepository(groups: const [testGroup])
      ..groupsById[testGroup.id] = testGroup
      ..membersByGroupId[testGroup.id] = const [
        testOwnerMember,
        testGuestMember,
      ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(
            session?.auth ?? FakeAuthRepository(restoredUser: testUser),
          ),
          profileRepositoryProvider.overrideWithValue(
            session?.profiles ??
                FakeProfileRepository(currentProfile: completedTestProfile),
          ),
          groupsRepositoryProvider.overrideWithValue(groups),
          balancesRepositoryProvider.overrideWithValue(
            FakeBalancesRepository(),
          ),
          settlementsRepositoryProvider.overrideWithValue(
            FakeSettlementsRepository(),
          ),
          expensesRepositoryProvider.overrideWithValue(expenses),
          expenseSchedulesRepositoryProvider.overrideWithValue(schedules),
          if (templates != null)
            expenseTemplatesRepositoryProvider.overrideWithValue(templates),
        ],
        child: const OweLoopBootstrap(),
      ),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(OweLoopBootstrap)),
      listen: false,
    );
    String? account() =>
        container.read(authenticationControllerProvider).state.user?.id;
    schedules.account = account;
    templates?.account = account;
    await tester.pumpAndSettle();
    await reopen(tester, screen);
  }

  testWidgets(
    'review opens ordinary form without posting and retains occurrence identity on explicit post',
    (tester) async {
      final expenses = FakeExpensesRepository();
      await open(tester, ScheduleFake(), expenses);
      expect(
        find.textContaining('Nothing posts automatically'),
        findsOneWidget,
      );
      await tester.tap(find.text('Review expense'));
      await tester.pumpAndSettle();
      expect(
        find.widgetWithText(TextFormField, 'Reviewed rent'),
        findsOneWidget,
      );
      expect(expenses.lastCreationInput, isNull);
      expect(
        tester
            .widget<PopupMenuButton<String>>(
              find.byType(PopupMenuButton<String>),
            )
            .enabled,
        isFalse,
      );
      // Leave creation pending so navigation cannot require a real backend.
      expenses.createExpenseError = StateError('offline');
      final post = find.widgetWithText(FilledButton, 'Post expense');
      await tester.ensureVisible(post);
      await tester.tap(post);
      await tester.pumpAndSettle();
      expect(expenses.lastCreationInput?.scheduledOccurrenceId, 'occurrence');
      expect(
        expenses.lastCreationInput?.occurredAt,
        DateTime.utc(2026, 10, 24, 12),
      );
    },
  );
  testWidgets(
    'skip requires confirmation and never posts; refresh errors retain stale warning',
    (tester) async {
      final schedules = ScheduleFake(), expenses = FakeExpensesRepository();
      await open(tester, schedules, expenses);
      await tester.tap(find.text('Skip occurrence'));
      await tester.pumpAndSettle();
      expect(schedules.skips, 0);
      await tester.tap(find.widgetWithText(FilledButton, 'Skip occurrence'));
      await tester.pumpAndSettle();
      expect(schedules.skips, 1);
      expect(expenses.lastCreationInput, isNull);
      schedules.fail = true;
      await tester.tap(find.byTooltip('Refresh recurring drafts'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('Displayed data may be stale'),
        findsOneWidget,
      );
      expect(
        tester
            .widget<TextButton>(
              find.widgetWithText(TextButton, 'Review expense'),
            )
            .onPressed,
        isNull,
      );
    },
  );
  testWidgets(
    'recurring drafts remain usable with large text on a small phone',
    (tester) async {
      await open(tester, ScheduleFake(), FakeExpensesRepository());
      tester.view.physicalSize = const Size(375, 667);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'a delayed schedule refresh cannot restore private state after sign-out',
    (tester) async {
      final repo = ScheduleFake();
      await open(tester, repo, FakeExpensesRepository());
      final container = ProviderScope.containerOf(
        tester.element(find.byType(ExpenseSchedulesScreen)),
        listen: false,
      );
      repo.delayed = Completer<ExpenseSchedulePage>();
      await tester.tap(find.byTooltip('Refresh recurring drafts'));
      await tester.pump();
      await container.read(authenticationControllerProvider).signOut();
      await tester.pumpAndSettle();
      repo.delayed!.complete(const ExpenseSchedulePage([], []));
      await tester.pumpAndSettle();
      expect(find.text('Recurring drafts'), findsNothing);
      expect(find.text('Sign in'), findsWidgets);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('sign-out during skip confirmation prevents a stale mutation', (
    tester,
  ) async {
    final repo = ScheduleFake();
    await open(tester, repo, FakeExpensesRepository());
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ExpenseSchedulesScreen)),
      listen: false,
    );
    await tester.tap(find.text('Skip occurrence'));
    await tester.pumpAndSettle();
    await container.read(authenticationControllerProvider).signOut();
    await tester.pumpAndSettle();
    // Routing to Sign in removes the dialog before any confirm is possible.
    expect(find.text('Skip this occurrence?'), findsNothing);
    expect(repo.skips, 0);
    expect(tester.takeException(), isNull);
  });

  const other = AuthenticatedUser(
    id: '22222222-2222-2222-2222-222222222222',
    email: 'other@example.test',
  );
  final otherProfile = AppProfile(
    id: other.id,
    displayName: 'Other',
    onboardingCompletedAt: DateTime.utc(2026),
  );
  final template = ExpenseTemplate(
    id: 'template',
    name: 'Private template',
    fields: {'description': 'Shared rent'},
    updatedAt: DateTime.utc(2026),
    canEdit: true,
  );

  Future<({FakeAuthRepository auth, FakeProfileRepository profiles})>
  openEditor(WidgetTester tester, ScheduleFake schedules, Widget screen) async {
    final auth = FakeAuthRepository(restoredUser: testUser);
    final profiles = FakeProfileRepository(
      currentProfile: completedTestProfile,
    );
    final groups = FakeGroupsRepository(groups: const [testGroup])
      ..groupsById[testGroup.id] = testGroup;
    final templates = FakeExpenseTemplatesRepository()..templates = [template];
    final router = GoRouter(
      routes: [
        GoRoute(path: '/', builder: (_, _) => screen),
        GoRoute(
          path: AppRoutes.expenseSchedulesPath(testGroup.id),
          builder: (_, _) => const Scaffold(body: Text('Schedule destination')),
        ),
      ],
    );
    addTearDown(auth.dispose);
    addTearDown(router.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(auth),
          profileRepositoryProvider.overrideWithValue(profiles),
          groupsRepositoryProvider.overrideWithValue(groups),
          expenseSchedulesRepositoryProvider.overrideWithValue(schedules),
          expenseTemplatesRepositoryProvider.overrideWithValue(templates),
        ],
        child: MaterialApp.router(routerConfig: router),
      ),
    );
    await tester.pumpAndSettle();
    return (auth: auth, profiles: profiles);
  }

  for (final create in [true, false]) {
    for (final returnToOriginal in [false, true]) {
      testWidgets('${create ? 'create' : 'edit'} dialog closes on '
          '${returnToOriginal ? 'A to B to A' : 'A to B'}', (tester) async {
        final schedules = ScheduleFake();
        final session = await openEditor(
          tester,
          schedules,
          create
              ? ExpenseTemplatesScreen(groupId: testGroup.id)
              : ExpenseSchedulesScreen(groupId: testGroup.id),
        );
        await tester.tap(
          find.text(create ? 'Create schedule' : 'Edit / pause'),
        );
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Schedule name'),
          'Private unsaved name',
        );
        session.profiles.currentProfile = otherProfile;
        session.auth.emit(
          const AuthSessionEvent(
            type: AuthSessionEventType.signedIn,
            user: other,
          ),
        );
        if (returnToOriginal) {
          session.auth.emit(
            const AuthSessionEvent(
              type: AuthSessionEventType.signedIn,
              user: testUser,
            ),
          );
          session.profiles.currentProfile = completedTestProfile;
        }
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text('Private unsaved name'), findsNothing);
        expect(schedules.creates, 0);
        expect(schedules.updates, 0);
        expect(tester.takeException(), isNull);
      });
    }
  }

  for (final create in [true, false]) {
    testWidgets(
      'late ${create ? 'create' : 'edit'} completion leaves the new session alone',
      (tester) async {
        final schedules = ScheduleFake()..delayedWrite = Completer<void>();
        final session = await openEditor(
          tester,
          schedules,
          create
              ? ExpenseTemplatesScreen(groupId: testGroup.id)
              : ExpenseSchedulesScreen(groupId: testGroup.id),
        );
        final open = find.widgetWithText(
          TextButton,
          create ? 'Create schedule' : 'Edit / pause',
        );
        await tester.tap(open);
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Schedule name'),
          'Private unsaved name',
        );
        await tester.tap(find.text('Save schedule'));
        await tester.pump();
        expect(schedules.creates + schedules.updates, 1);

        session.profiles.currentProfile = otherProfile;
        session.auth.emit(
          const AuthSessionEvent(
            type: AuthSessionEventType.signedIn,
            user: other,
          ),
        );
        await tester.pumpAndSettle();
        final newSessionLoads = schedules.loads;
        schedules.delayedWrite!.complete();
        await tester.pumpAndSettle();
        expect(schedules.loads, newSessionLoads);
        expect(find.text('Schedule destination'), findsNothing);
        expect(tester.widget<TextButton>(open).onPressed, isNotNull);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('template deletion confirmation closes on account change', (
    tester,
  ) async {
    final session = await openEditor(
      tester,
      ScheduleFake(),
      ExpenseTemplatesScreen(groupId: testGroup.id),
    );
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete template?'), findsOneWidget);
    session.profiles.currentProfile = otherProfile;
    session.auth.emit(
      const AuthSessionEvent(type: AuthSessionEventType.signedIn, user: other),
    );
    await tester.pumpAndSettle();
    expect(find.text('Delete template?'), findsNothing);
    expect(find.text(template.name), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Busy state recovers: the screen the new session sees accepts new intent.
  Future<void> expectUsable(
    WidgetTester tester,
    String screen,
    String opener,
  ) async {
    if (find.widgetWithText(AppBar, screen).evaluate().isEmpty) {
      await reopen(tester, screen);
    }
    expect(find.byType(LinearProgressIndicator), findsNothing);
    final button = tester.widget<TextButton>(
      find.widgetWithText(TextButton, opener),
    );
    expect(button.onPressed, isNotNull);
  }

  // Extends the sign-out late-refresh regression above to account changes.
  for (final change in SessionChange.values.skip(1)) {
    testWidgets(
      'a delayed A schedule refresh never renders after ${change.name}',
      (tester) async {
        final session = Session(), schedules = ScheduleFake();
        await open(
          tester,
          schedules,
          FakeExpensesRepository(),
          session: session,
        );
        final late = schedules.delayedOnce = Completer();
        await tester.tap(find.byTooltip('Refresh recurring drafts'));
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        await session.change(tester, change);
        late.complete(
          ExpenseSchedulePage([scheduleNamed('A private schedule')], const []),
        );
        await tester.pumpAndSettle();
        expect(find.text('A private schedule'), findsNothing);
        expect(find.text('Rent reminder'), findsWidgets);
        await expectUsable(tester, 'Recurring drafts', 'Edit / pause');
      },
    );
  }

  // The repository call starts under A and the session changes before it
  // returns: the request stays A's and its completion cannot wedge the screen.
  // Template delete is covered in expense_template_session_test.dart.
  final inFlight = [
    ('skip', 'Recurring drafts', 'Skip occurrence', 'Skip occurrence'),
    ('create', 'Expense templates', 'Create schedule', 'Save schedule'),
  ];
  for (final (action, screen, opener, confirm) in inFlight) {
    for (final change in SessionChange.values) {
      for (final fails in action == 'create' ? [false, true] : [false]) {
        // A succeeding create across an account switch is covered above.
        if (action == 'create' &&
            change == SessionChange.switchAccount &&
            !fails) {
          continue;
        }
        final outcome = fails ? 'failing ' : '';
        testWidgets(
          'an in-flight $outcome$action sent as A recovers after ${change.name}',
          (tester) async {
            final session = Session(), schedules = ScheduleFake();
            await open(
              tester,
              schedules,
              FakeExpensesRepository(),
              session: session,
              templates: rentTemplates(),
              screen: screen,
            );
            final pending = schedules.pendingAction = Completer<void>();
            await tester.tap(find.widgetWithText(TextButton, opener));
            await tester.pumpAndSettle();
            if (action == 'create') {
              await tester.enterText(
                find.widgetWithText(TextFormField, 'Schedule name'),
                'A rent',
              );
            }
            await tester.tap(find.widgetWithText(FilledButton, confirm));
            await tester.pump();
            final now = await session.change(tester, change);
            fails
                ? pending.completeError(StateError('offline'))
                : pending.complete();
            await tester.pumpAndSettle();
            expect(schedules.calls, ['$action:${testUser.id}']);
            expect(find.text(scheduleFailure), findsNothing);
            expect(tester.takeException(), isNull);
            if (now == null) {
              expect(find.text('Sign in'), findsWidgets);
              return;
            }
            if (action == 'create') {
              // A's completion must not navigate the later session.
              expect(find.byType(ExpenseSchedulesScreen), findsNothing);
            }
            await expectUsable(tester, screen, opener);
          },
        );
      }
    }
  }

  // Control for the case above: without a session change the failure is
  // reported and the screen stays put.
  testWidgets('a failing schedule create is reported to its own session', (
    tester,
  ) async {
    final schedules = ScheduleFake();
    await open(
      tester,
      schedules,
      FakeExpensesRepository(),
      templates: rentTemplates(),
      screen: 'Expense templates',
    );
    final pending = schedules.pendingAction = Completer<void>();
    await tester.tap(find.widgetWithText(TextButton, 'Create schedule'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Schedule name'),
      'A rent',
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Save schedule'));
    await tester.pump();
    pending.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(schedules.calls, ['create:${testUser.id}']);
    expect(find.text(scheduleFailure), findsOneWidget);
    expect(find.byType(ExpenseSchedulesScreen), findsNothing);
  });
}
