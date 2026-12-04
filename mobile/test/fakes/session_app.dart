import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/app_bootstrap.dart';
import 'package:oweloop/features/activity/state/expense_activity_providers.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/balances/state/balances_providers.dart';
import 'package:oweloop/features/expenses/data/expense_draft_store.dart';
import 'package:oweloop/features/expenses/data/expense_schedules_repository.dart';
import 'package:oweloop/features/expenses/data/expense_templates_repository.dart';
import 'package:oweloop/features/expenses/domain/expense_models.dart';
import 'package:oweloop/features/expenses/state/expenses_providers.dart';
import 'package:oweloop/features/groups/state/groups_providers.dart';
import 'package:oweloop/features/guest_claims/state/guest_claims_providers.dart';
import 'package:oweloop/features/invitations/state/invitations_providers.dart';
import 'package:oweloop/features/settlements/state/settlements_providers.dart';

import 'activity_fakes.dart';
import 'balances_fakes.dart';
import 'dialog_session_fakes.dart';
import 'expense_drafts_fakes.dart';
import 'expense_schedules_fakes.dart';
import 'expense_templates_fakes.dart';
import 'expenses_fakes.dart';
import 'groups_fakes.dart';
import 'session_fakes.dart';

/// The whole app over fakes for session-change regressions. Every mutating
/// fake records the account signed in when the request reaches it.
class SessionApp {
  final session = Session();
  final templates = rentTemplates();
  final schedules = ScheduleFake();

  /// Group, settlement, expense-void, claim and invitation mutations.
  final log = CallLog();
  late final FakeExpensesRepository expenses = RecordingExpensesRepository(log);
  late final groups = RecordingGroupsRepository(log, groups: [testGroup])
    ..groupsById[testGroup.id] = testGroup
    ..membersByGroupId[testGroup.id] = const [testOwnerMember, testGuestMember];
  late final settlements = RecordingSettlementsRepository(log);
  late final guestClaims = RecordingGuestClaimsRepository(log);
  late final invitations = RecordingInvitationsRepository(log);
  final drafts = MemoryExpenseDraftStore();

  /// Extra provider overrides, applied after the fakes above.
  final List<Override> overrides = [];

  /// `description:account` for each expense creation, in call order.
  final List<String> expenseCalls = [];
  late ProviderContainer container;

  String? get account =>
      container.read(authenticationControllerProvider).state.user?.id;

  /// Starts the app as account A on the home screen.
  Future<void> start(WidgetTester tester) async {
    expenses.createHandler = (input) async {
      expenseCalls.add('${input.description}:$account');
      return ExpenseRecord(
        id: 'created',
        groupId: testGroup.id,
        description: input.description,
        total: input.total,
        occurredAt: input.occurredAt,
        status: ExpenseStatus.posted,
        payers: const [],
        splits: const [],
      );
    };
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(session.auth),
          profileRepositoryProvider.overrideWithValue(session.profiles),
          groupsRepositoryProvider.overrideWithValue(groups),
          balancesRepositoryProvider.overrideWithValue(
            FakeBalancesRepository(),
          ),
          settlementsRepositoryProvider.overrideWithValue(settlements),
          guestClaimsRepositoryProvider.overrideWithValue(guestClaims),
          invitationsRepositoryProvider.overrideWithValue(invitations),
          expensesRepositoryProvider.overrideWithValue(expenses),
          expenseTemplatesRepositoryProvider.overrideWithValue(templates),
          expenseSchedulesRepositoryProvider.overrideWithValue(schedules),
          expenseDraftStoreProvider.overrideWithValue(drafts),
          expenseActivityRepositoryProvider.overrideWithValue(
            FakeExpenseActivityRepository(),
          ),
          ...overrides,
        ],
        child: const OweLoopBootstrap(),
      ),
    );
    container = ProviderScope.containerOf(
      tester.element(find.byType(OweLoopBootstrap)),
      listen: false,
    );
    templates.account = () => account;
    schedules.account = () => account;
    log.account = () => account;
    await tester.pumpAndSettle();
  }

  /// Opens the group, then the group screen behind [tooltip].
  Future<void> openGroupScreen(WidgetTester tester, String tooltip) async {
    await tester.tap(find.text('Weekend trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip(tooltip));
    await tester.pumpAndSettle();
  }
}
