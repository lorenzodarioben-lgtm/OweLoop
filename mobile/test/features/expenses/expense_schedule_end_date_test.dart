import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/data/expense_schedules_repository.dart';
import 'package:oweloop/features/expenses/data/expense_templates_repository.dart';
import 'package:oweloop/features/expenses/domain/expense_schedule.dart';
import 'package:oweloop/features/expenses/domain/expense_template.dart';
import 'package:oweloop/features/expenses/presentation/expense_schedules_screen.dart';
import 'package:oweloop/features/expenses/presentation/schedule_end_date_field.dart';
import 'package:oweloop/features/expenses/presentation/expense_templates_screen.dart';
import 'package:oweloop/features/groups/state/groups_providers.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/expense_schedules_fakes.dart';
import '../../fakes/expense_templates_fakes.dart';
import '../../fakes/groups_fakes.dart';

const endDateLabel = 'End date (YYYY-MM-DD, optional)';
const beforeAnchor = 'End date must be on or after the anchor date.';

void main() {
  group('end date domain', () {
    test('empty or blank means open-ended', () {
      expect(scheduleEndDateError(null, '2026-01-31'), isNull);
      expect(scheduleEndDateError('   ', '2026-01-31'), isNull);
      expect(scheduleEndDateValue(''), isNull);
      expect(scheduleEndDateValue('  '), isNull);
      expect(scheduleEndDateValue(' 2026-12-31 '), '2026-12-31');
    });

    test('end date is inclusive of the anchor and rejects earlier dates', () {
      expect(scheduleEndDateError('2026-01-31', '2026-01-31'), isNull);
      expect(scheduleEndDateError('2026-02-01', '2026-01-31'), isNull);
      expect(scheduleEndDateError('2026-01-30', '2026-01-31'), beforeAnchor);
      expect(scheduleEndDateError('2025-12-31', '2026-01-01'), beforeAnchor);
    });

    test('malformed end dates use the calendar date rules', () {
      expect(
        scheduleEndDateError('2026-02-30', '2026-01-31'),
        'Enter a calendar date from 2000 through 2100.',
      );
      expect(scheduleEndDateError('2026-2-1', '2026-01-31'), 'Use YYYY-MM-DD.');
      expect(
        scheduleEndDateError('2101-01-01', '2026-01-31'),
        'Enter a calendar date from 2000 through 2100.',
      );
    });

    test('an unreadable anchor is reported by its own field only', () {
      expect(scheduleEndDateError('2026-01-01', 'not a date'), isNull);
    });

    test('schedule rows read the end date', () {
      expect(scheduleNamed('Rent').endDate, isNull);
      expect(
        scheduleNamed('Rent', endDate: '2026-12-31').endDate,
        '2026-12-31',
      );
    });
  });

  group('repository end-date parameter', () {
    Future<Map<String, dynamic>> sent(
      Future<void> Function(SupabaseExpenseSchedulesRepository) call,
    ) async {
      Map<String, dynamic>? body;
      final client = SupabaseClient(
        'http://localhost:60421',
        'public-test-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient((request) async {
          body = jsonDecode(request.body) as Map<String, dynamic>;
          return http.Response(
            '{}',
            200,
            request: request,
            headers: {'content-type': 'application/json'},
          );
        }),
      );
      addTearDown(client.dispose);
      await call(SupabaseExpenseSchedulesRepository(client));
      return body!;
    }

    final ending = scheduleNamed('Rent', endDate: '2026-12-31');
    final base = {
      'p_name': 'Rent',
      'p_cadence': 'monthly',
      'p_anchor_date': '2026-01-31',
      'p_timezone': 'UTC',
      'p_enabled': true,
    };

    test(
      'an update without an end-date entry keeps the current end date',
      () async {
        final body = await sent(
          (repo) => repo.update(ending, base, cancel: true),
        );
        expect(body['p_end_date'], '2026-12-31');
        expect(body['p_cancel'], true);
      },
    );

    test('an explicit null clears the end date', () async {
      final body = await sent(
        (repo) => repo.update(ending, {...base, 'p_end_date': null}),
      );
      expect(body.containsKey('p_end_date'), isTrue);
      expect(body['p_end_date'], isNull);
    });

    test('an update can set a new end date', () async {
      final body = await sent(
        (repo) => repo.update(ending, {...base, 'p_end_date': '2027-06-30'}),
      );
      expect(body['p_end_date'], '2027-06-30');
    });

    test('create always names the end date, open-ended by default', () async {
      final open = await sent((repo) => repo.create('template', base));
      expect(open.containsKey('p_end_date'), isTrue);
      expect(open['p_end_date'], isNull);
      final ending = await sent(
        (repo) =>
            repo.create('template', {...base, 'p_end_date': '2026-12-31'}),
      );
      expect(ending['p_end_date'], '2026-12-31');
      expect(ending['p_template_id'], 'template');
    });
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

  Future<({FakeAuthRepository auth, FakeProfileRepository profiles})> openOn(
    WidgetTester tester,
    ScheduleFake schedules,
    Widget screen,
  ) async {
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

  Future<void> openEdit(WidgetTester tester, ScheduleFake schedules) async {
    await openOn(
      tester,
      schedules,
      ExpenseSchedulesScreen(groupId: testGroup.id),
    );
    await tester.tap(find.text('Edit / pause'));
    await tester.pumpAndSettle();
  }

  Finder endField() => find.widgetWithText(TextFormField, endDateLabel);

  Future<void> enterEnd(WidgetTester tester, String value) async {
    await tester.ensureVisible(endField());
    await tester.enterText(endField(), value);
  }

  Future<void> save(WidgetTester tester) async {
    await tester.tap(find.text('Save schedule'));
    await tester.pumpAndSettle();
  }

  testWidgets('the schedule list shows the end date or never', (tester) async {
    final schedules = ScheduleFake()..endDate = '2027-01-31';
    await openOn(
      tester,
      schedules,
      ExpenseSchedulesScreen(groupId: testGroup.id),
    );
    expect(find.textContaining('Ends: 2027-01-31'), findsOneWidget);
    schedules.endDate = null;
    await tester.tap(find.byTooltip('Refresh recurring drafts'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ends: never'), findsOneWidget);
    expect(find.textContaining('Ends: 2027-01-31'), findsNothing);
  });

  testWidgets('editing sets an end date on an open-ended schedule', (
    tester,
  ) async {
    final schedules = ScheduleFake();
    await openEdit(tester, schedules);
    await enterEnd(tester, '2027-03-31');
    await save(tester);
    expect(schedules.calls, ['update:null']);
    expect(schedules.configurations.single['p_end_date'], '2027-03-31');
  });

  testWidgets('editing keeps an untouched end date', (tester) async {
    final schedules = ScheduleFake()..endDate = '2027-01-31';
    await openEdit(tester, schedules);
    expect(find.text('2027-01-31'), findsOneWidget);
    await save(tester);
    expect(schedules.configurations.single['p_end_date'], '2027-01-31');
  });

  testWidgets('the end-date field explains past-date discovery', (
    tester,
  ) async {
    await openEdit(tester, ScheduleFake());
    await tester.ensureVisible(endField());
    expect(
      find.descendant(
        of: find.byType(ScheduleEndDateField),
        matching: find.textContaining(
          'Extending or clearing a past end date can add proposals for dates '
          'in the last 90 days; they still need your review before anything '
          'is posted.',
        ),
      ),
      findsOneWidget,
    );
  });

  testWidgets('the clear button sends an explicit null end date', (
    tester,
  ) async {
    final schedules = ScheduleFake()..endDate = '2027-01-31';
    await openEdit(tester, schedules);
    await tester.ensureVisible(find.byTooltip('Clear end date'));
    await tester.tap(find.byTooltip('Clear end date'));
    await tester.pump();
    expect(find.text('2027-01-31'), findsNothing);
    await save(tester);
    final config = schedules.configurations.single;
    expect(config.containsKey('p_end_date'), isTrue);
    expect(config['p_end_date'], isNull);
  });

  testWidgets('an end date before the anchor is refused before sending', (
    tester,
  ) async {
    final schedules = ScheduleFake();
    await openEdit(tester, schedules);
    // The fake schedule is anchored on 2026-01-31.
    await enterEnd(tester, '2026-01-30');
    await save(tester);
    expect(find.text(beforeAnchor), findsOneWidget);
    expect(schedules.updates, 0);
    await enterEnd(tester, '2026-01-31');
    await save(tester);
    expect(schedules.configurations.single['p_end_date'], '2026-01-31');
  });

  testWidgets('creating from a template can set an end date', (tester) async {
    final schedules = ScheduleFake();
    await openOn(
      tester,
      schedules,
      ExpenseTemplatesScreen(groupId: testGroup.id),
    );
    await tester.tap(find.text('Create schedule'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Schedule name'),
      'Lease',
    );
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Anchor date (YYYY-MM-DD)'),
      '2026-07-01',
    );
    await enterEnd(tester, '2027-06-30');
    await save(tester);
    expect(schedules.creates, 1);
    expect(schedules.configurations.single['p_end_date'], '2027-06-30');
    expect(schedules.configurations.single['p_anchor_date'], '2026-07-01');
  });

  testWidgets('creating without an end date sends an explicit null', (
    tester,
  ) async {
    final schedules = ScheduleFake();
    await openOn(
      tester,
      schedules,
      ExpenseTemplatesScreen(groupId: testGroup.id),
    );
    await tester.tap(find.text('Create schedule'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Schedule name'),
      'Open lease',
    );
    await save(tester);
    final config = schedules.configurations.single;
    expect(config.containsKey('p_end_date'), isTrue);
    expect(config['p_end_date'], isNull);
  });

  for (final create in [true, false]) {
    for (final returnToOriginal in [false, true]) {
      testWidgets('${create ? 'create' : 'edit'} dialog with an unsaved end '
          'date closes on ${returnToOriginal ? 'A to B to A' : 'A to B'}', (
        tester,
      ) async {
        final schedules = ScheduleFake();
        final session = await openOn(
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
        await enterEnd(tester, '2031-12-31');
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
        expect(find.text('2031-12-31'), findsNothing);
        expect(schedules.creates + schedules.updates, 0);
        expect(schedules.configurations, isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
