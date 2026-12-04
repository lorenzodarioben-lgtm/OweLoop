import 'dart:async';

import 'package:oweloop/features/expenses/data/expense_templates_repository.dart';
import 'package:oweloop/features/expenses/domain/expense_template.dart';

import 'groups_fakes.dart';

class FakeExpenseTemplatesRepository implements ExpenseTemplatesRepository {
  List<ExpenseTemplate> templates = [];
  Map<String, dynamic>? savedFields;
  String? savedName;

  /// Reports the signed-in account at call time, so a test can prove which
  /// session a request would have been sent under.
  String? Function()? account;

  /// The next load waits for this completer instead of returning [templates].
  Completer<List<ExpenseTemplate>>? delayedLoad;

  /// Each delete waits for this completer after it is recorded.
  Completer<void>? delayedDelete;

  /// Each save waits for this completer after it is recorded.
  Completer<void>? delayedSave;

  /// Account captured at each delete call, in call order.
  final List<String?> deleteAccounts = [];

  /// Account captured at each save call, in call order.
  final List<String?> saveAccounts = [];

  /// Number of list loads, so a test can detect a refresh after an await.
  int loads = 0;

  @override
  Future<List<ExpenseTemplate>> load(String groupId) async {
    loads++;
    final delayed = delayedLoad;
    if (delayed != null) {
      delayedLoad = null;
      return delayed.future;
    }
    return List.of(templates);
  }

  @override
  Future<void> save({
    required String groupId,
    required String name,
    required Map<String, dynamic> fields,
    ExpenseTemplate? previous,
  }) async {
    saveAccounts.add(account?.call());
    if (delayedSave != null) await delayedSave!.future;
    savedName = name;
    savedFields = Map.of(fields);
  }

  @override
  Future<void> delete(ExpenseTemplate template) async {
    deleteAccounts.add(account?.call());
    if (delayedDelete != null) await delayedDelete!.future;
    templates.removeWhere((value) => value.id == template.id);
  }
}

FakeExpenseTemplatesRepository rentTemplates() =>
    FakeExpenseTemplatesRepository()
      ..templates = [
        ExpenseTemplate(
          id: 'template',
          name: 'Rent template',
          fields: {
            'description': 'Monthly rent',
            'amount': '25.00',
            'single_payer': testOwnerMember.id,
            'participant_ids': [testOwnerMember.id],
          },
          updatedAt: DateTime.utc(2026),
          canEdit: true,
        ),
      ];
