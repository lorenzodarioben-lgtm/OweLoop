import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';

import 'authentication_fakes.dart';
import 'session_app.dart';
import 'session_fakes.dart';

/// A confirmation that authorizes one account-scoped mutation.
///
/// [path] is the page that shows the opener. [menu], when set, is tapped
/// first to reveal [opener]. [field] is filled with [input] before confirm.
/// [action] is what the mutation records in [SessionApp.log].
class DialogCase {
  const DialogCase({
    required this.name,
    required this.action,
    required this.path,
    required this.opener,
    required this.title,
    required this.confirm,
    this.menu,
    this.field,
    this.input,
    this.scroll = false,
    this.spinsWhileOpen = false,
    this.followedBy,
    this.arrange,
  });

  final String name;
  final String action;
  final String path;
  final Finder opener;
  final Finder? menu;
  final String title;
  final String confirm;
  final String? field;
  final String? input;

  /// The opener sits below the first screenful of a lazy list.
  final bool scroll;

  /// The page shows an indefinite progress indicator while the dialog is
  /// open, so opening it is driven by fixed frames instead of settling.
  final bool spinsWhileOpen;

  /// Calls a confirmed action records after its own, for [account].
  final List<String> Function(String account)? followedBy;

  /// Everything a confirm as [account] records, in order.
  List<String> recorded(String account) => [
    '$action:$account',
    ...?followedBy?.call(account),
  ];

  /// Runs before the app starts.
  final void Function(SessionApp app)? arrange;
}

/// The dialog's own confirm button, not a page button with the same label.
Finder dialogButton(String label) => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.widgetWithText(FilledButton, label),
);

/// The dialog's own text field, not a page field with the same label.
Finder dialogField(String label) => find.descendant(
  of: find.byType(AlertDialog),
  matching: find.widgetWithText(TextField, label),
);

/// Whether a pointer at the centre of [finder]'s widget would be delivered
/// to that widget or one of its descendants.
bool pointerReaches(WidgetTester tester, Finder finder) {
  final target = tester.renderObject(finder);
  final result = tester.hitTestOnBinding(tester.getCenter(finder));
  return result.path.any((entry) {
    for (
      var node = entry.target is RenderObject
          ? entry.target as RenderObject
          : null;
      node != null;
      node = node.parent
    ) {
      if (identical(node, target)) return true;
    }
    return false;
  });
}

final finalAccount = {
  SessionChange.signOut: null,
  SessionChange.switchAccount: otherUser.id,
  SessionChange.switchAndReturn: testUser.id,
};

Future<void> showPage(
  WidgetTester tester,
  SessionApp app,
  DialogCase dialog,
) async {
  app.container.read(appRouterProvider).go(dialog.path);
  await tester.pumpAndSettle();
  if (dialog.scroll) {
    await tester.scrollUntilVisible(
      dialog.menu ?? dialog.opener,
      200,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
  }
  if (dialog.menu == null) {
    await tester.ensureVisible(dialog.opener);
    await tester.pumpAndSettle();
  }
}

Future<void> openDialog(WidgetTester tester, DialogCase dialog) async {
  if (dialog.menu case final menu?) {
    await tester.ensureVisible(menu);
    await tester.tap(menu);
    await tester.pumpAndSettle();
  }
  await tester.tap(dialog.opener);
  if (dialog.spinsWhileOpen) {
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
  } else {
    await tester.pumpAndSettle();
  }
}

/// Fills the dialog's field, then taps its confirm button and settles.
Future<void> confirmDialog(WidgetTester tester, DialogCase dialog) async {
  if (dialog.field case final field?) {
    await tester.enterText(dialogField(field), dialog.input!);
  }
  await tester.tap(dialogButton(dialog.confirm));
  await tester.pumpAndSettle();
}

Future<SessionApp> startApp(WidgetTester tester, DialogCase dialog) async {
  final app = SessionApp();
  dialog.arrange?.call(app);
  await app.start(tester);
  await showPage(tester, app, dialog);
  return app;
}

/// After a change, the next session's own confirm reaches the repository as
/// that session, so busy state recovered and an empty record is not a broken
/// harness.
Future<void> expectUsableAs(
  WidgetTester tester,
  SessionApp app,
  DialogCase dialog,
  String account,
) async {
  app.log.calls.clear();
  await showPage(tester, app, dialog);
  await openDialog(tester, dialog);
  expect(find.text(dialog.title), findsOneWidget);
  await confirmDialog(tester, dialog);
  expect(app.log.calls, dialog.recorded(account));
}

void dialogSessionTests(List<DialogCase> cases) {
  for (final dialog in cases) {
    // Control: in A's own session the confirm reaches the repository as A.
    testWidgets('${dialog.name} confirms as A in its own session', (
      tester,
    ) async {
      final app = await startApp(tester, dialog);
      await openDialog(tester, dialog);
      expect(find.text(dialog.title), findsOneWidget);
      // Shows pointerReaches can report a hit, so its false below is not a
      // broken probe.
      expect(pointerReaches(tester, dialogButton(dialog.confirm)), isTrue);
      await confirmDialog(tester, dialog);
      expect(app.log.calls, dialog.recorded(testUser.id));
      expect(find.text(dialog.title), findsNothing);
      expect(tester.takeException(), isNull);
    });

    for (final change in SessionChange.values) {
      // stale: the change has run (microtasks, no frame), so A's dialog is
      // still mounted and found, but its route was removed. A pointer at its
      // confirm button no longer reaches it, and a tap there sends nothing.
      // This does not exercise popDialog: the tap never reaches the button.
      for (final stale in [false, true]) {
        final how = stale
            ? 'is unreachable by a tap before the next frame'
            : 'left open';
        testWidgets('${dialog.name} dialog $how and never confirms after '
            '${change.name}', (tester) async {
          final app = await startApp(tester, dialog);
          await openDialog(tester, dialog);
          expect(find.text(dialog.title), findsOneWidget);
          if (dialog.field case final field?) {
            await tester.enterText(dialogField(field), dialog.input!);
          }
          final now = await app.session.change(tester, change, frame: !stale);
          expect(app.account, finalAccount[change]);
          if (stale) {
            final confirm = dialogButton(dialog.confirm);
            expect(confirm, findsOneWidget);
            expect(
              pointerReaches(tester, confirm),
              isFalse,
              reason: 'a tap after the change reached the confirm button',
            );
            await tester.tap(confirm, warnIfMissed: false);
          }
          await tester.pumpAndSettle();
          expect(app.log.calls, isEmpty);
          expect(find.text(dialog.title), findsNothing);
          expect(tester.takeException(), isNull);
          if (now == null) {
            expect(find.text('Sign in'), findsWidgets);
          } else {
            await expectUsableAs(tester, app, dialog, now);
          }
        });
      }

      // The opener was built for A and is tapped after the change, before
      // the next frame rebuilds it. A menu is opened while A is current.
      testWidgets('a stale ${dialog.name} opener after ${change.name} '
          'confirms nothing', (tester) async {
        final app = await startApp(tester, dialog);
        if (dialog.menu case final menu?) {
          await tester.tap(menu);
          await tester.pumpAndSettle();
        }
        final now = await app.session.change(tester, change, frame: false);
        expect(app.account, now);
        await tester.tap(dialog.opener, warnIfMissed: false);
        await tester.pumpAndSettle();
        final opened = find.text(dialog.title).evaluate().isNotEmpty;
        if (opened) await confirmDialog(tester, dialog);
        expect(app.log.calls, isEmpty, reason: 'sent as $now');
        expect(opened, isFalse, reason: 'A dialog opened under $now');
        expect(tester.takeException(), isNull);
      });
    }
  }
}
