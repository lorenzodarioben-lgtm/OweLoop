import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/expenses/presentation/add_expense_screen.dart';

import '../../fakes/add_expense_form_fakes.dart' show pressPost;
import '../../fakes/authentication_fakes.dart';
import '../../fakes/expenses_fakes.dart';
import '../../fakes/groups_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

const aDescription = 'A private dinner';
const aAmount = '12.34';
const noDraft = 'No saved unsent draft for this account and group.';
const restored =
    'Draft restored. Review participants and allocations before posting.';

/// How A reached Add expense: a blank form A typed into, or a form prefilled
/// from route arguments rendered for A (a template, a recurring occurrence,
/// or a voided expense duplicated as a draft).
enum Entry { blank, template, occurrence, duplicate }

/// The description A's form shows when it is ready to post.
const shown = {
  Entry.blank: aDescription,
  Entry.template: 'Monthly rent',
  Entry.occurrence: 'Reviewed rent',
  Entry.duplicate: 'Dinner',
};

/// The title of the screen beneath A's form, which must be the top route
/// once the form closes. Blank and duplicate forms are reached with
/// `context.go`, so the group screen is beneath them.
const beneath = {
  Entry.blank: 'Group details',
  Entry.template: 'Expense templates',
  Entry.occurrence: 'Recurring drafts',
  Entry.duplicate: 'Group details',
};

/// A's description in a form field, so the history list beneath the form
/// cannot match it.
Finder inForm(String text) => find.widgetWithText(TextFormField, text);

/// Opens Add expense as A through [entry], leaving it valid to post.
Future<void> openAsA(WidgetTester tester, SessionApp app, Entry entry) async {
  if (entry == Entry.duplicate) {
    app.expenses
      ..expenses = [testExpense]
      ..expensesById[testExpense.id] = testExpense;
  }
  await app.start(tester);
  switch (entry) {
    case Entry.blank:
      return typeAsA(tester);
    case Entry.template:
      await app.openGroupScreen(tester, 'Expense templates');
      await tester.tap(find.text('Review / use'));
      await tester.pumpAndSettle();
    case Entry.occurrence:
      await app.openGroupScreen(tester, 'Recurring drafts');
      await tester.tap(find.widgetWithText(TextButton, 'Review expense'));
      await tester.pumpAndSettle();
    case Entry.duplicate:
      await tester.tap(find.text('Weekend trip'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('Dinner'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(find.text('Dinner'));
      await tester.pumpAndSettle();
      final duplicate = find.text('Void and duplicate');
      await tester.scrollUntilVisible(
        duplicate,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      await tester.tap(duplicate);
      await tester.pumpAndSettle();
  }
  expect(find.byType(AddExpenseScreen), findsOneWidget);
  expect(inForm(shown[entry]!), findsOneWidget);
}

/// Types A's unsaved input into a blank form: a description, an amount and
/// the guest deselected as a participant.
Future<void> typeAsA(WidgetTester tester) async {
  await tester.tap(find.text('Weekend trip'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Add expense').first);
  await tester.pumpAndSettle();
  await tester.enterText(
    find.widgetWithText(TextFormField, 'Description'),
    aDescription,
  );
  await tester.enterText(find.widgetWithText(TextFormField, 'Amount'), aAmount);
  final guest = find.widgetWithText(
    CheckboxListTile,
    testGuestMember.displayName,
  );
  await tester.scrollUntilVisible(
    guest,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.tap(guest);
  await tester.pumpAndSettle();
  expect(tester.widget<CheckboxListTile>(guest).value, isFalse);
  expect(find.byType(AddExpenseScreen), findsOneWidget);
  expect(inForm(aDescription), findsOneWidget);
}

final postButton = find.widgetWithText(FilledButton, 'Post expense');

Future<void> tapPost(WidgetTester tester) async {
  await showPost(tester);
  await tester.tap(postButton);
  await tester.pumpAndSettle();
}

Future<void> showPost(WidgetTester tester) => tester.scrollUntilVisible(
  postButton,
  200,
  scrollable: find.byType(Scrollable).first,
);

void main() {
  for (final entry in Entry.values) {
    // Controls for the session cases: in its own session each form posts as
    // A, carrying the occurrence it was opened for, so an empty record below
    // is not a broken harness or an invalid form.
    testWidgets('a ${entry.name} form posts as A in its own session', (
      tester,
    ) async {
      final app = SessionApp();
      await openAsA(tester, app, entry);
      await tapPost(tester);
      expect(app.expenseCalls, ['${shown[entry]}:${testUser.id}']);
      expect(
        app.expenses.creationInputs.single.scheduledOccurrenceId,
        entry == Entry.occurrence ? 'occurrence' : isNull,
      );
    });

    for (final change in SessionChange.values) {
      // The form opened for A closes on the change: an in-place reset would
      // re-apply A's route arguments, including the occurrence it posts for.
      testWidgets('a ${entry.name} form opened by A closes on ${change.name}', (
        tester,
      ) async {
        final app = SessionApp();
        await openAsA(tester, app, entry);
        final now = await app.session.change(tester, change);
        expect(app.account, now);
        if (find.byType(AddExpenseScreen).evaluate().isNotEmpty) {
          await tapPost(tester);
        }
        expect(app.expenseCalls, isEmpty, reason: 'A form posted as $now');
        expect(inForm(shown[entry]!), findsNothing);
        expect(find.byType(AddExpenseScreen), findsNothing);
        expect(tester.takeException(), isNull);
        if (now == null) {
          expect(find.text('Sign in'), findsWidgets);
        } else {
          expect(find.widgetWithText(AppBar, beneath[entry]!), findsOneWidget);
        }
      });

      // The Post tap reaches the form after the change but before the next
      // frame, so the button and its closure are still the ones built for A.
      testWidgets('a ${entry.name} form Post tap before the next frame after '
          '${change.name} sends nothing', (tester) async {
        final app = SessionApp();
        await openAsA(tester, app, entry);
        await showPost(tester);
        final now = await app.session.change(tester, change, frame: false);
        expect(app.account, now);
        expect(postButton, findsOneWidget);
        await tester.tap(postButton);
        await tester.pumpAndSettle();
        expect(app.expenseCalls, isEmpty, reason: 'A form posted as $now');
        expect(app.expenses.creationInputs, isEmpty);
        expect(find.byType(AddExpenseScreen), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // B's sign-in and A's are both queued before any microtask or frame runs,
  // so the account seen between frames is A before and A after. The form
  // still closes, and no Post press from it after the first frame sends a
  // request. An account-id selector also passes this, because the switch
  // passes through loading with B; the same-account userUpdated tests are
  // what distinguish the session token from an account id.
  testWidgets('a blank form closes on back-to-back A to B to A sign-ins '
      'queued before a frame', (tester) async {
    final app = SessionApp();
    await openAsA(tester, app, Entry.blank);
    await showPost(tester);
    app.session.emitNow(SessionChange.switchAndReturn);
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
      if (frame == 0) expect(app.account, testUser.id);
      pressPost(tester);
    }
    await tester.pumpAndSettle();
    expect(app.account, testUser.id);
    expect(find.byType(AddExpenseScreen, skipOffstage: false), findsNothing);
    expect(app.expenseCalls, isEmpty);
    expect(app.expenses.creationInputs, isEmpty);
    expect(find.text(aDescription, skipOffstage: false), findsNothing);
    expect(find.text(aAmount, skipOffstage: false), findsNothing);
    expect(find.widgetWithText(AppBar, beneath[Entry.blank]!), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // Unsent drafts are restored only explicitly and only for the account that
  // saved them. A's saved draft is A's own account-scoped storage, so A may
  // restore it after A to B to A; B may not.
  for (final change in SessionChange.values.skip(1)) {
    testWidgets('only A can restore the draft A saved, after ${change.name}', (
      tester,
    ) async {
      final app = SessionApp();
      await app.start(tester);
      await typeAsA(tester);
      await tester.tap(find.byTooltip('Unsent draft'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save unsent draft'));
      await tester.pumpAndSettle();
      expect(app.drafts.records.keys, [(testUser.id, testGroup.id)]);
      // Let the save confirmation expire so a later message is not queued.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      final now = await app.session.change(tester, change);
      // The change closed the form onto the group screen; open a fresh one.
      expect(find.byType(AddExpenseScreen), findsNothing);
      expect(find.widgetWithText(AppBar, 'Group details'), findsOneWidget);
      await tester.tap(find.text('Add expense').first);
      await tester.pumpAndSettle();
      expect(find.text(aDescription), findsNothing);
      await tester.tap(find.byTooltip('Unsent draft'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore saved draft'));
      await tester.pumpAndSettle();
      if (now == testUser.id) {
        expect(find.text(aDescription), findsOneWidget);
        expect(find.text(noDraft), findsNothing);
      } else {
        expect(find.text(aDescription), findsNothing);
        expect(find.text(noDraft), findsOneWidget);
      }
      expect(app.expenseCalls, isEmpty);
    });
  }

  // Saved drafts for both accounts, so a write, delete or restore under
  // either account is visible.
  Future<void> seedDrafts(SessionApp app) async {
    await app.drafts.write(testUser.id, testGroup.id, {
      'description': 'A kept',
    });
    await app.drafts.write(otherUser.id, testGroup.id, {
      'description': 'B kept',
    });
  }

  const draftItems = [
    'Save unsent draft',
    'Restore saved draft',
    'Discard saved draft',
  ];
  for (final item in draftItems) {
    // Control: in A's own session the item acts on A's draft only, so an
    // unchanged store below is not a broken harness.
    testWidgets('$item acts on A draft in its own session', (tester) async {
      final app = SessionApp();
      await seedDrafts(app);
      await app.start(tester);
      await typeAsA(tester);
      await tester.tap(find.byTooltip('Unsent draft'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(item));
      await tester.pumpAndSettle();
      final a = app.drafts.records[(testUser.id, testGroup.id)];
      expect(
        app.drafts.records[(otherUser.id, testGroup.id)],
        contains('B kept'),
      );
      switch (item) {
        case 'Save unsent draft':
          expect(a, contains(aDescription));
        case 'Restore saved draft':
          expect(inForm('A kept'), findsOneWidget);
        default:
          expect(a, isNull);
      }
    });

    // The menu is open when the session changes; the item tap arrives before
    // the next frame, while A's form and menu are still on screen.
    for (final change in SessionChange.values) {
      testWidgets('a stale $item tap after ${change.name} touches no draft', (
        tester,
      ) async {
        final app = SessionApp();
        await seedDrafts(app);
        await app.start(tester);
        await typeAsA(tester);
        await tester.tap(find.byTooltip('Unsent draft'));
        await tester.pumpAndSettle();
        final before = Map.of(app.drafts.records);
        final now = await app.session.change(tester, change, frame: false);
        expect(app.account, now);
        expect(find.text(item), findsOneWidget);
        await tester.tap(find.text(item));
        await tester.idle();
        // Before any frame closes the form, no saved draft was restored into
        // the controllers it still holds.
        final texts = find
            .byType(EditableText)
            .evaluate()
            .map((e) => (e.widget as EditableText).controller.text);
        expect(texts, isNot(anyElement(endsWith(' kept'))));
        await tester.pumpAndSettle();
        expect(app.drafts.records, before, reason: 'draft changed as $now');
        expect(inForm('A kept'), findsNothing);
        expect(inForm('B kept'), findsNothing);
        expect(find.byType(AddExpenseScreen), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // A's restore is reading storage when the session changes, and the read
  // completes before the next frame closes the form. Even when the account
  // is A again (A to B to A), nothing may be applied to the closing form.
  for (final change in SessionChange.values) {
    testWidgets('a restore read in flight across ${change.name} applies '
        'nothing', (tester) async {
      final app = SessionApp();
      await seedDrafts(app);
      await app.start(tester);
      await typeAsA(tester);
      final read = app.drafts.delayedRead = Completer<void>();
      await tester.tap(find.byTooltip('Unsent draft'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore saved draft'));
      await tester.pumpAndSettle();
      expect(inForm(aDescription), findsOneWidget);
      final now = await app.session.change(tester, change, frame: false);
      expect(app.account, now);
      read.complete();
      await tester.idle();
      final texts = find
          .byType(EditableText)
          .evaluate()
          .map((e) => (e.widget as EditableText).controller.text);
      expect(texts, isNot(anyElement(endsWith(' kept'))));
      await tester.pumpAndSettle();
      expect(find.text(restored), findsNothing);
      expect(find.byType(AddExpenseScreen), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
