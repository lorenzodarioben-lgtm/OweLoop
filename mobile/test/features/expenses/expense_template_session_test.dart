import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/expenses/domain/expense_template.dart';
import 'package:oweloop/features/expenses/presentation/add_expense_screen.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const templateFailure =
    'The template could not be loaded or changed. Check your connection and group permissions, then retry.';
const templateSaved = 'Template saved. No expense was posted.';

/// Starts the app as A on the template list.
Future<SessionApp> openTemplates(WidgetTester tester) async {
  final app = SessionApp();
  await app.start(tester);
  await reopenTemplates(tester);
  return app;
}

Future<void> reopenTemplates(WidgetTester tester) async {
  await tester.tap(find.text('Weekend trip'));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Expense templates'));
  await tester.pumpAndSettle();
}

/// Opens the Add expense form above the template list, blank or from the
/// saved template, so the list provider stays alive under the form.
Future<void> openForm(WidgetTester tester, {required bool update}) async {
  await tester.tap(
    find.text(update ? 'Review / use' : 'Create an expense template'),
  );
  await tester.pumpAndSettle();
  expect(find.byType(AddExpenseScreen), findsOneWidget);
}

Future<void> openTemplateDialog(
  WidgetTester tester, {
  required bool update,
}) async {
  await tester.tap(find.byTooltip('Unsent draft'));
  await tester.pumpAndSettle();
  await tester.tap(
    find.text(update ? 'Update this template' : 'Save group template'),
  );
  await tester.pumpAndSettle();
}

/// The change closed A's form; the template list it was opened from is the
/// top route, and the form the later session opens accepts a template action.
Future<void> expectFormUsable(WidgetTester tester, bool update) async {
  expect(find.byType(AddExpenseScreen), findsNothing);
  expect(find.widgetWithText(AppBar, 'Expense templates'), findsOneWidget);
  await openForm(tester, update: update);
  final menu = tester.widget<PopupMenuButton<String>>(
    find.byType(PopupMenuButton<String>),
  );
  expect(menu.enabled, isTrue);
}

Future<void> expectListUsable(WidgetTester tester) async {
  expect(find.widgetWithText(AppBar, 'Expense templates'), findsOneWidget);
  final create = tester.widget<TextButton>(
    find.widgetWithText(TextButton, 'Create an expense template'),
  );
  expect(create.onPressed, isNotNull);
}

void main() {
  for (final change in SessionChange.values.skip(1)) {
    testWidgets(
      'a delayed A template refresh never renders after ${change.name}',
      (tester) async {
        final app = await openTemplates(tester);
        final session = app.session, templates = app.templates;
        final late = templates.delayedLoad = Completer();
        await tester.tap(find.byTooltip('Refresh templates'));
        await tester.pump();
        await session.change(tester, change);
        late.complete([
          ExpenseTemplate(
            id: 'private',
            name: 'A private template',
            fields: const {},
            updatedAt: DateTime.utc(2026),
            canEdit: true,
          ),
        ]);
        await tester.pumpAndSettle();
        expect(find.text('A private template'), findsNothing);
        expect(find.text('Rent template'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  // A's delete is still in flight when the session changes. Its completion,
  // success or failure, belongs to A: no list refresh and no message may
  // reach the session that follows.
  for (final change in SessionChange.values) {
    for (final fails in [false, true]) {
      final outcome = fails ? 'failing' : 'succeeding';
      testWidgets(
        'an in-flight $outcome delete sent as A stays silent after ${change.name}',
        (tester) async {
          final app = await openTemplates(tester);
          final session = app.session, templates = app.templates;
          final pending = templates.delayedDelete = Completer<void>();
          await tester.tap(find.widgetWithText(TextButton, 'Delete'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
          await tester.pump();
          final now = await session.change(tester, change);
          final loads = templates.loads;
          fails
              ? pending.completeError(StateError('offline'))
              : pending.complete();
          await tester.pumpAndSettle();
          expect(templates.deleteAccounts, [testUser.id]);
          expect(templates.loads, loads, reason: 'refreshed after the change');
          expect(find.text(templateFailure), findsNothing);
          expect(tester.takeException(), isNull);
          if (now == null) {
            expect(find.text('Sign in'), findsWidgets);
          } else {
            await expectListUsable(tester);
          }
        },
      );
    }
  }

  // The Save and Update group template dialogs on the Add expense form.
  for (final update in [false, true]) {
    final title = update ? 'Update group template' : 'Save group template';
    for (final change in SessionChange.values) {
      // stale: a confirm tap is attempted after the session changed but before
      // the next frame. The change has already dismissed the dialog, so the
      // tap misses; the result guard behind it is driven directly in
      // session_bound_dialog_test.dart.
      for (final stale in [false, true]) {
        final how = stale ? 'tapped before the next frame' : 'left open';
        testWidgets('a $title dialog $how never saves after ${change.name}', (
          tester,
        ) async {
          final app = await openTemplates(tester);
          final session = app.session, templates = app.templates;
          await openForm(tester, update: update);
          await openTemplateDialog(tester, update: update);
          expect(find.text(title), findsOneWidget);
          final name = update ? 'Rent template' : 'A dinner';
          if (!update) {
            await tester.enterText(
              find.widgetWithText(TextFormField, 'Template name'),
              name,
            );
          }
          final content = find.widgetWithText(TextFormField, name);
          expect(content, findsOneWidget);
          final now = await session.change(tester, change, frame: !stale);
          if (stale) {
            final confirm = find.widgetWithText(FilledButton, 'Save template');
            expect(confirm, findsOneWidget);
            await tester.tap(confirm, warnIfMissed: false);
          }
          await tester.pumpAndSettle();
          expect(templates.saveAccounts, isEmpty);
          expect(find.text(title), findsNothing);
          expect(content, findsNothing);
          expect(find.text(templateSaved), findsNothing);
          expect(tester.takeException(), isNull);
          if (now == null) {
            expect(find.text('Sign in'), findsWidgets);
            expect(find.byType(AddExpenseScreen), findsNothing);
          } else {
            await expectFormUsable(tester, update);
          }
        });
      }
    }
  }

  // A's save is still in flight when the session changes. With frame false
  // the save completes before the frame that closes the form, so the form is
  // still mounted and only the save's own session check keeps it silent.
  for (final update in [false, true]) {
    final action = update ? 'update' : 'save';
    for (final change in SessionChange.values) {
      for (final (fails, frame) in [
        for (final fails in [false, true])
          for (final frame in [true, false]) (fails, frame),
      ]) {
        final outcome = fails ? 'failing' : 'succeeding';
        final when = frame ? '' : ' before the closing frame';
        testWidgets(
          'an in-flight $outcome template $action sent as A stays silent after ${change.name}$when',
          (tester) async {
            final app = await openTemplates(tester);
            final session = app.session, templates = app.templates;
            await openForm(tester, update: update);
            await openTemplateDialog(tester, update: update);
            if (!update) {
              await tester.enterText(
                find.widgetWithText(TextFormField, 'Template name'),
                'A dinner',
              );
            }
            final pending = templates.delayedSave = Completer<void>();
            await tester.tap(
              find.widgetWithText(FilledButton, 'Save template'),
            );
            await tester.pump();
            final now = await session.change(tester, change, frame: frame);
            final loads = templates.loads;
            if (!frame) expect(find.byType(AddExpenseScreen), findsOneWidget);
            fails
                ? pending.completeError(StateError('offline'))
                : pending.complete();
            await tester.pumpAndSettle();
            expect(templates.saveAccounts, [testUser.id]);
            expect(find.text(templateSaved), findsNothing);
            expect(find.text(templateFailure), findsNothing);
            expect(tester.takeException(), isNull);
            if (now == null) {
              expect(find.text('Sign in'), findsWidgets);
              return;
            }
            expect(find.byType(AddExpenseScreen), findsNothing);
            expect(
              find.widgetWithText(AppBar, 'Expense templates'),
              findsOneWidget,
            );
            expect(find.text('Rent template'), findsOneWidget);
            // Without a frame the new session's own reload is still to come.
            if (frame) {
              expect(templates.loads, loads, reason: 'refreshed after change');
            }
            await expectFormUsable(tester, update);
          },
        );
      }
    }
  }

  // Controls for the silent cases above: in an unchanged session A's own
  // completion refreshes the list.
  testWidgets('a delete in its own session reloads the template list', (
    tester,
  ) async {
    final templates = (await openTemplates(tester)).templates;
    final loads = templates.loads;
    await tester.tap(find.widgetWithText(TextButton, 'Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(templates.deleteAccounts, [testUser.id]);
    expect(templates.loads, loads + 1);
    expect(find.text('Rent template'), findsNothing);
    expect(find.text('No group templates yet.'), findsOneWidget);
  });
  for (final update in [false, true]) {
    final action = update ? 'update' : 'save';
    testWidgets('a template $action in its own session reloads the list', (
      tester,
    ) async {
      final templates = (await openTemplates(tester)).templates;
      await openForm(tester, update: update);
      await openTemplateDialog(tester, update: update);
      if (!update) {
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Template name'),
          'A dinner',
        );
      }
      final loads = templates.loads;
      await tester.tap(find.widgetWithText(FilledButton, 'Save template'));
      await tester.pumpAndSettle();
      expect(templates.saveAccounts, [testUser.id]);
      expect(find.text(templateSaved), findsOneWidget);
      // The list under the form reloads on return only if it was invalidated.
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(templates.loads, loads + 1);
    });
  }
}
