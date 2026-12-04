import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';

import '../../fakes/dialog_session_cases.dart';
import '../../fakes/expenses_fakes.dart';
import '../../fakes/groups_fakes.dart';

void main() {
  dialogSessionTests([
    DialogCase(
      name: 'Void expense',
      action: 'void-expense',
      path: AppRoutes.expenseDetailPath(testGroup.id, testExpense.id),
      opener: find.widgetWithText(FilledButton, 'Void expense').first,
      title: 'Void this expense?',
      confirm: 'Void expense',
      arrange: (app) => app.expenses.expensesById[testExpense.id] = testExpense,
    ),
  ]);
}
