import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/expenses_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// A dialog opener rendered for A, the dialog it opens and that dialog's
/// confirm button. `update` opens the form from the saved template.
typedef Opener = ({
  String action,
  String screen,
  String button,
  String title,
  String confirm,
  bool update,
});

const openers = <Opener>[
  (
    action: 'update',
    screen: 'Recurring drafts',
    button: 'Edit / pause',
    title: 'Edit recurring drafts',
    confirm: 'Save schedule',
    update: false,
  ),
  (
    action: 'cancel',
    screen: 'Recurring drafts',
    button: 'Cancel schedule',
    title: 'Cancel this schedule?',
    confirm: 'Cancel schedule',
    update: false,
  ),
  (
    action: 'skip',
    screen: 'Recurring drafts',
    button: 'Skip occurrence',
    title: 'Skip this occurrence?',
    confirm: 'Skip occurrence',
    update: false,
  ),
  (
    action: 'create',
    screen: 'Expense templates',
    button: 'Create schedule',
    title: 'Create recurring drafts',
    confirm: 'Save schedule',
    update: false,
  ),
  (
    action: 'delete',
    screen: 'Expense templates',
    button: 'Delete',
    title: 'Delete template?',
    confirm: 'Delete',
    update: false,
  ),
  // The Add expense form's template menu items, reached from the list.
  (
    action: 'save',
    screen: 'Expense templates',
    button: 'Save group template',
    title: 'Save group template',
    confirm: 'Save template',
    update: false,
  ),
  (
    action: 'save',
    screen: 'Expense templates',
    button: 'Update this template',
    title: 'Update group template',
    confirm: 'Save template',
    update: true,
  ),
];

/// Every request that reached a repository, as `action:account`.
List<String> sent(SessionApp app) => [
  ...app.schedules.calls,
  for (final account in app.templates.deleteAccounts) 'delete:$account',
  for (final account in app.templates.saveAccounts) 'save:$account',
];

/// Shows [opener]'s button as A. Menu items need their menu open first.
Future<void> showOpener(
  WidgetTester tester,
  SessionApp app,
  Opener opener,
) async {
  await app.start(tester);
  await app.openGroupScreen(tester, opener.screen);
  if (opener.action != 'save') return;
  await tester.tap(
    find.text(opener.update ? 'Review / use' : 'Create an expense template'),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Unsent draft'));
  await tester.pumpAndSettle();
}

Finder openerButton(Opener opener) => opener.action == 'save'
    ? find.text(opener.button)
    : find.widgetWithText(TextButton, opener.button);

/// Confirms the open dialog, filling the one field a confirm needs.
Future<void> confirm(WidgetTester tester, Opener opener) async {
  if (opener.action == 'create' || opener.button == 'Save group template') {
    final label = opener.action == 'create' ? 'Schedule name' : 'Template name';
    await tester.enterText(find.widgetWithText(TextFormField, label), 'Late');
  }
  await tester.tap(find.widgetWithText(FilledButton, opener.confirm));
  await tester.pumpAndSettle();
}

/// Left-open dialog cases expense_schedules_test.dart already covers: create
/// and edit across either account switch, and delete across a switch to B.
bool coveredElsewhere(Opener opener, SessionChange change) =>
    switch (opener.action) {
      'create' || 'update' => change != SessionChange.signOut,
      'delete' => change == SessionChange.switchAccount,
      _ => false,
    };

/// Busy state recovers: the screen the new session sees accepts new intent.
Future<void> expectUsable(
  WidgetTester tester,
  SessionApp app,
  Opener opener,
) async {
  if (find.widgetWithText(AppBar, opener.screen).evaluate().isEmpty) {
    await app.openGroupScreen(tester, opener.screen);
  }
  expect(find.byType(LinearProgressIndicator), findsNothing);
  expect(tester.widget<TextButton>(openerButton(opener)).onPressed, isNotNull);
}

void main() {
  // Each dialog is opened by A, then the session changes while it is still
  // open.
  for (final opener in openers.where((o) => o.action != 'save')) {
    for (final change in SessionChange.values) {
      // stale: a confirm tap is attempted after the session changed but before
      // the next frame. The page-pop guard behind it is driven directly in
      // session_bound_dialog_test.dart.
      for (final stale in [false, true]) {
        if (!stale && coveredElsewhere(opener, change)) continue;
        final how = stale ? 'tapped before the next frame' : 'left open';
        testWidgets('a ${opener.button} dialog $how never submits after '
            '${change.name}', (tester) async {
          final app = SessionApp();
          await showOpener(tester, app, opener);
          await tester.tap(openerButton(opener));
          await tester.pumpAndSettle();
          expect(find.text(opener.title), findsOneWidget);
          final content = switch (opener.action) {
            'update' => find.widgetWithText(TextFormField, 'Rent reminder'),
            'create' => find.widgetWithText(TextFormField, 'A rent'),
            _ => null,
          };
          if (opener.action == 'create') {
            await tester.enterText(
              find.widgetWithText(TextFormField, 'Schedule name'),
              'A rent',
            );
          }
          if (content != null) expect(content, findsOneWidget);
          final now = await app.session.change(tester, change, frame: !stale);
          if (stale) {
            final confirm = find.widgetWithText(FilledButton, opener.confirm);
            expect(confirm, findsOneWidget);
            await tester.tap(confirm, warnIfMissed: false);
          }
          await tester.pumpAndSettle();
          expect(sent(app), isEmpty);
          expect(find.text(opener.title), findsNothing);
          if (content != null) expect(content, findsNothing);
          expect(tester.takeException(), isNull);
          if (now == null) {
            expect(find.text('Sign in'), findsWidgets);
            expect(find.text(opener.screen), findsNothing);
          } else {
            await expectUsable(tester, app, opener);
          }
        });
      }
    }
  }

  for (final opener in openers) {
    final name = '${opener.button} (${opener.title})';

    // Control: in A's own session the opener and confirm reach the
    // repository as A, so an empty record below is not a broken harness.
    testWidgets('$name submits as A in its own session', (tester) async {
      final app = SessionApp();
      await showOpener(tester, app, opener);
      await tester.tap(openerButton(opener));
      await tester.pumpAndSettle();
      expect(find.text(opener.title), findsOneWidget);
      await confirm(tester, opener);
      expect(sent(app), ['${opener.action}:${testUser.id}']);
    });

    // The opener tap is delivered after the session changed but before the
    // next frame, so the button and the item it captured were built for A.
    // Whatever opens, nothing may reach a repository for the later session,
    // including A's own later session after A to B to A.
    for (final change in SessionChange.values) {
      testWidgets('a stale $name tap after ${change.name} submits nothing', (
        tester,
      ) async {
        final app = SessionApp();
        await showOpener(tester, app, opener);
        final now = await app.session.change(tester, change, frame: false);
        expect(app.account, now);
        expect(openerButton(opener), findsOneWidget);
        await tester.tap(openerButton(opener));
        await tester.pumpAndSettle();
        final opened = find.text(opener.title).evaluate().isNotEmpty;
        if (opened) await confirm(tester, opener);
        expect(sent(app), isEmpty, reason: 'sent as $now');
        expect(opened, isFalse, reason: 'A item opened under $now');
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Control for the stale taps above: once a frame has run after the switch,
  // the button B sees was built for B, so B's own tap opens the dialog and
  // submits as B.
  testWidgets('after switchAccount B opens Edit / pause and submits as B', (
    tester,
  ) async {
    final opener = openers.first;
    final app = SessionApp();
    await showOpener(tester, app, opener);
    final now = await app.session.change(tester, SessionChange.switchAccount);
    expect(now, otherUser.id);
    await expectUsable(tester, app, opener);
    await tester.tap(openerButton(opener));
    await tester.pumpAndSettle();
    expect(find.text(opener.title), findsOneWidget);
    await confirm(tester, opener);
    expect(sent(app), ['update:${otherUser.id}']);
  });

  // The template menu on A's form is open when the session changes and a
  // frame runs. The menu must not outlive the change, and choosing from it
  // must save nothing.
  for (final opener in openers.where((o) => o.action == 'save')) {
    for (final change in SessionChange.values) {
      testWidgets('an open ${opener.button} menu saves nothing after '
          '${change.name}', (tester) async {
        final app = SessionApp();
        await showOpener(tester, app, opener);
        expect(openerButton(opener), findsOneWidget);
        final now = await app.session.change(tester, change);
        expect(app.account, now);
        final menuLeft = openerButton(opener).evaluate().isNotEmpty;
        if (menuLeft) {
          await tester.tap(openerButton(opener));
          await tester.pumpAndSettle();
          if (find.text(opener.title).evaluate().isNotEmpty) {
            await confirm(tester, opener);
          }
        }
        expect(sent(app), isEmpty, reason: 'saved as $now');
        expect(menuLeft, isFalse, reason: 'menu survived ${change.name}');
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Openers that push a screen for an item rendered for A: a form prefilled
  // from it, or the expense an occurrence confirmed. A tap delivered after
  // the change but before the next frame must not open it in the later
  // session.
  final reviews = [
    (
      'Recurring drafts',
      'Review expense',
      'Add expense',
      find.widgetWithText(TextFormField, 'Reviewed rent'),
    ),
    (
      'Expense templates',
      'Review / use',
      'Add expense',
      find.widgetWithText(TextFormField, 'Monthly rent'),
    ),
    (
      'Recurring drafts',
      'View confirmed expense',
      'Expense details',
      find.text(testExpense.description),
    ),
  ];
  Future<SessionApp> openReviews(WidgetTester tester, String screen) async {
    final app = SessionApp();
    app.schedules.confirmedExpenseId = testExpense.id;
    app.expenses.expensesById[testExpense.id] = testExpense;
    await app.start(tester);
    await app.openGroupScreen(tester, screen);
    return app;
  }

  for (final (screen, button, title, content) in reviews) {
    final review = find.widgetWithText(TextButton, button);
    testWidgets('$button opens A item in its own session', (tester) async {
      await openReviews(tester, screen);
      await tester.tap(review);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(AppBar, title), findsOneWidget);
      expect(content, findsWidgets);
    });
    for (final change in SessionChange.values) {
      testWidgets('a stale $button tap after ${change.name} opens nothing', (
        tester,
      ) async {
        final app = await openReviews(tester, screen);
        final now = await app.session.change(tester, change, frame: false);
        expect(app.account, now);
        expect(review, findsOneWidget);
        await tester.tap(review);
        await tester.pumpAndSettle();
        expect(content, findsNothing);
        expect(find.widgetWithText(AppBar, title), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  }

  // Create schedule awaits the configuration dialog, then calls create. The
  // change is queued just before the confirm, or [hops] microtasks after it,
  // so it lands before the dialog result is read, between the read and
  // create, or after create. A create recorded after the change is the
  // defect; one recorded before it was sent as A and is allowed.
  for (final change in SessionChange.values) {
    testWidgets('Create schedule never sends after ${change.name} lands '
        'between the dialog and create', (tester) async {
      const create = (
        action: 'create',
        screen: 'Expense templates',
        button: 'Create schedule',
        title: 'Create recurring drafts',
        confirm: 'Save schedule',
        update: false,
      );
      final outcomes = <String>[];
      // hops -1 queues the change just before the confirm.
      for (var hops = -1; hops <= 6; hops++) {
        final app = SessionApp();
        await showOpener(tester, app, create);
        app.container.listen<String?>(
          authenticationControllerProvider.select((s) => s.state.user?.id),
          (previous, next) {
            if (previous != next) app.schedules.calls.add('auth:$next');
          },
        );
        await tester.tap(openerButton(create));
        await tester.pumpAndSettle();
        await tester.enterText(
          find.widgetWithText(TextFormField, 'Schedule name'),
          'Late',
        );
        final save = tester.widget<FilledButton>(
          find.widgetWithText(FilledButton, 'Save schedule'),
        );
        void queue(int left) => left == 0
            ? app.session.emitNow(change)
            : scheduleMicrotask(() => queue(left - 1));
        if (hops < 0) app.session.emitNow(change);
        save.onPressed!();
        if (hops >= 0) queue(hops);
        await tester.pumpAndSettle();
        final calls = app.schedules.calls;
        final firstAuth = calls.indexWhere((c) => c.startsWith('auth:'));
        expect(firstAuth, isNot(-1), reason: 'change never landed at $hops');
        final creates = calls.indexWhere((c) => c.startsWith('create:'));
        outcomes.add(
          creates == -1
              ? 'none'
              : creates < firstAuth
              ? 'before'
              : 'after:$hops',
        );
        await tester.pumpWidget(const SizedBox());
      }
      expect(
        outcomes.where((o) => o.startsWith('after')),
        isEmpty,
        reason: '$outcomes',
      );
      // The sweep spans both sides: the earliest change suppresses create and
      // the latest lands after create was already sent as A.
      expect(outcomes.first, 'none', reason: '$outcomes');
      expect(outcomes.last, 'before', reason: '$outcomes');
    });
  }
}
