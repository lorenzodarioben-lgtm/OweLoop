import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/expenses/presentation/add_expense_screen.dart';
import 'package:oweloop/features/groups/state/group_data_refresh_coordinator.dart';

import 'session_app.dart';

/// Every string rendered or held for editing inside Add expense, including
/// the offstage build a pushed page gets on its first frame.
List<String> formStrings(WidgetTester tester) => find
    .descendant(
      of: find.byType(AddExpenseScreen, skipOffstage: false),
      matching: find.byWidgetPredicate(
        (widget) => widget is EditableText || widget is RichText,
        skipOffstage: false,
      ),
      skipOffstage: false,
    )
    .evaluate()
    .map(
      (element) => switch (element.widget) {
        EditableText(:final controller) => controller.text,
        RichText(:final text) => text.toPlainText(),
        _ => '',
      },
    )
    .toList();

final postButton = find.widgetWithText(FilledButton, 'Post expense');
final draftMenu = find.byTooltip('Unsent draft');
const unsentDescription = 'A unsent';

/// Calls the press handler of every Post button still mounted, on stage or
/// off, as a tap that reaches each would. A disabled button has none.
void pressPost(WidgetTester tester) {
  final buttons = find.widgetWithText(
    FilledButton,
    'Post expense',
    skipOffstage: false,
  );
  for (final element in buttons.evaluate()) {
    (element.widget as FilledButton).onPressed?.call();
  }
}

/// Counts the group refreshes Add expense requests after posting; each
/// waits for [gate] when it is set.
class Refreshes {
  int count = 0;
  Completer<void>? gate;

  Override get override =>
      groupDataRefreshCoordinatorProvider.overrideWith((ref, request) {
        Future<void> refresh() async {
          count++;
          await gate?.future;
        }

        Future<void> none() async {}
        return GroupDataRefreshCoordinator(
          refreshGroups: refresh,
          refreshGroup: none,
          refreshBalances: none,
          refreshExpenses: none,
          refreshSettlements: none,
        );
      });
}

/// Opens a blank Add expense as A, valid to post.
Future<SessionApp> openBlankForm(
  WidgetTester tester, [
  Refreshes? refreshes,
]) async {
  final app = SessionApp();
  if (refreshes != null) app.overrides.add(refreshes.override);
  await app.start(tester);
  await tester.tap(find.text('Weekend trip'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Add expense').first);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Description'),
    unsentDescription,
  );
  await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), '5.00');
  await tester.pumpAndSettle();
  return app;
}
