import 'dart:async';

import 'package:oweloop/features/expenses/data/expense_schedules_repository.dart';
import 'package:oweloop/features/expenses/domain/expense_schedule.dart';

import 'groups_fakes.dart';

ExpenseSchedule scheduleNamed(String name, {String? endDate}) =>
    ExpenseSchedule.fromMap({
      'id': 'schedule',
      'name': name,
      'template_name': 'Pinned rent',
      'cadence': 'monthly',
      'anchor_date': '2026-01-31',
      'timezone': 'Australia/Sydney',
      'enabled': true,
      'can_edit': true,
      'revision': 1,
      'next_due_date': '2026-11-30',
      'end_date': endDate,
    });

class ScheduleFake implements ExpenseSchedulesRepository {
  bool fail = false;
  int creates = 0;
  int updates = 0;
  int loads = 0;
  int skips = 0;
  Completer<ExpenseSchedulePage>? delayed;

  /// End date of the schedule each load lists; null is open-ended.
  String? endDate;

  /// The configuration map each create or update received, in order.
  final List<Map<String, dynamic>> configurations = [];

  /// Create and update also wait for this, after [pendingAction].
  Completer<void>? delayedWrite;

  /// When set, each load also lists a completed occurrence confirmed as
  /// this expense.
  String? confirmedExpenseId;

  /// Consumed by the next load only.
  Completer<ExpenseSchedulePage>? delayedOnce;

  /// Create, update and skip wait for this after recording their call;
  /// completing it with an error fails the call.
  Completer<void>? pendingAction;
  String? Function()? account;

  /// `action:account`, captured when each mutation reaches the repository.
  final List<String> calls = [];
  @override
  Future<ExpenseSchedulePage> load(
    String groupId, {
    String? beforeDate,
    String? beforeId,
  }) async {
    loads++;
    if (fail) throw StateError('offline');
    if (delayed != null) return delayed!.future;
    final once = delayedOnce;
    if (once != null) {
      delayedOnce = null;
      return once.future;
    }
    return ExpenseSchedulePage(
      [scheduleNamed('Rent reminder', endDate: endDate)],
      [
        ExpenseOccurrence.fromMap({
          'id': 'occurrence',
          'name': 'Rent reminder',
          'template_name': 'Pinned rent',
          'due_date': '2026-10-24',
          'state': 'pending',
          'can_review': true,
          'created_at': '2026-10-24T00:00:00Z',
          'payload': {
            'description': 'Reviewed rent',
            'amount': '10.00',
            'split_method': 'equal',
            'single_payer': testOwnerMember.id,
            'participant_ids': [testOwnerMember.id],
          },
        }),
        if (confirmedExpenseId != null)
          ExpenseOccurrence.fromMap({
            'id': 'confirmed-occurrence',
            'name': 'Rent reminder',
            'template_name': 'Pinned rent',
            'due_date': '2026-09-24',
            'state': 'completed',
            'can_review': false,
            'expense_id': confirmedExpenseId,
            'created_at': '2026-09-24T00:00:00Z',
            'payload': const <String, dynamic>{},
          }),
      ],
    );
  }

  Future<void> _record(String action) async {
    calls.add('$action:${account?.call()}');
    if (pendingAction != null) await pendingAction!.future;
  }

  @override
  Future<void> create(
    String templateId,
    Map<String, dynamic> configuration,
  ) async {
    creates++;
    configurations.add(Map.of(configuration));
    await _record('create');
    await delayedWrite?.future;
  }

  @override
  Future<void> update(
    ExpenseSchedule schedule,
    Map<String, dynamic> configuration, {
    bool cancel = false,
  }) async {
    updates++;
    configurations.add(Map.of(configuration));
    await _record(cancel ? 'cancel' : 'update');
    await delayedWrite?.future;
  }

  @override
  Future<void> skip(String occurrenceId) {
    skips++;
    return _record('skip');
  }
}
