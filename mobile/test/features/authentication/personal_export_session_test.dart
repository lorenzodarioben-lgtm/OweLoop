import 'dart:async';
import 'dart:io';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/authentication/data/account_repository.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:share_plus/share_plus.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// [SessionChange] plus a new session of the same account.
enum Change {
  signOut(SessionChange.signOut),
  switchAccount(SessionChange.switchAccount),
  switchAndReturn(SessionChange.switchAndReturn),
  replaceSameAccount(null);

  const Change(this.shared);
  final SessionChange? shared;
}

/// The changes after which someone is signed in.
final signedInChanges = Change.values.where((c) => c != Change.signOut);

const exportButton = 'Export personal data', pageTitle = 'Personal data export';
const share = 'Share JSON file', copy = 'Copy JSON export';
const loadFailure =
    'Personal data could not be exported. Check your connection and retry.';
const shareFailure = 'Sharing could not complete. No save is confirmed.';
const shareSuccess =
    'Share sheet completed. Check the destination to confirm saving.';
const copied = 'Export copied. Store it privately.';

/// Presses a key with Ctrl held, without a frame.
Future<void> _ctrl(
  WidgetTester tester,
  LogicalKeyboardKey key, {
  bool shift = false,
}) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  if (shift) await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyEvent(key);
  if (shift) await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
}

/// Has iOS ask for [direction], as its undo gesture does, then selects and
/// copies everything with a hardware keyboard, all without a frame.
Future<void> _systemUndoAndCopy(WidgetTester tester, String direction) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    SystemChannels.undoManager.name,
    SystemChannels.undoManager.codec.encodeMethodCall(
      MethodCall('UndoManagerClient.handleUndo', [direction]),
    ),
    (_) {},
  );
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
}

/// Selects text by dragging a mouse over it, without a frame.
Future<void> _drag(WidgetTester tester) async {
  final box = tester.getRect(find.byType(EditableText));
  final mouse = await tester.startGesture(
    box.topLeft + const Offset(2, 5),
    kind: PointerDeviceKind.mouse,
  );
  await mouse.moveTo(box.topLeft + const Offset(150, 5));
  await mouse.moveTo(box.bottomRight - const Offset(2, 5));
  await mouse.up();
}

typedef Take =
    Future<void> Function(JsonPage page, List<ContextMenuButtonItem> items);

/// Every way to take the selected JSON out of the page without its Copy and
/// Share buttons, each run without a frame. The JSON is selected and the
/// selection toolbar is open. `items` are the ones that toolbar shows.
final takes = <String, Take>{
  'the toolbar Copy button': (page, _) => page.tester.tap(find.text('Copy')),
  for (final type in [
    ContextMenuButtonType.copy,
    ContextMenuButtonType.share,
    ContextMenuButtonType.lookUp,
    ContextMenuButtonType.searchWeb,
    ContextMenuButtonType.custom,
  ])
    'the toolbar ${type.name} item': (_, items) async =>
        items.singleWhere((item) => item.type == type).onPressed!(),
  'Ctrl+C': (page, _) => _ctrl(page.tester, LogicalKeyboardKey.keyC),
  'Ctrl+A and Ctrl+C': (page, _) async {
    await _ctrl(page.tester, LogicalKeyboardKey.keyA);
    await _ctrl(page.tester, LogicalKeyboardKey.keyC);
  },
  'the accessibility copy action': (page, _) async =>
      page.act(find.byType(EditableText), SemanticsAction.copy),
  'a drag selection and Ctrl+C': (page, _) async {
    await _drag(page.tester);
    await _ctrl(page.tester, LogicalKeyboardKey.keyC);
  },
  for (final shift in [false, true])
    'Ctrl+${shift ? 'Shift+' : ''}Z, Ctrl+A and Ctrl+C': (page, _) async {
      await _ctrl(page.tester, LogicalKeyboardKey.keyZ, shift: shift);
      await _ctrl(page.tester, LogicalKeyboardKey.keyA);
      await _ctrl(page.tester, LogicalKeyboardKey.keyC);
    },
  // A field that only lost the focus would take it back from the drag, and
  // undo would then restore the text.
  'mouse focus, Ctrl+Z, Ctrl+A and Ctrl+C': (page, _) async {
    await _drag(page.tester);
    await _ctrl(page.tester, LogicalKeyboardKey.keyZ);
    await _ctrl(page.tester, LogicalKeyboardKey.keyA);
    await _ctrl(page.tester, LogicalKeyboardKey.keyC);
  },
  for (final direction in ['undo', 'redo'])
    'the iOS system $direction, Cmd+A and Cmd+C': (page, _) =>
        _systemUndoAndCopy(page.tester, direction),
};

/// Toolbar items that only one of the two mobile platforms offers.
TargetPlatform platformOf(String take) =>
    ['iOS', 'lookUp', 'searchWeb', 'share'].any(take.contains)
    ? TargetPlatform.iOS
    : TargetPlatform.android;

/// The real service, which also records each request that reaches it.
class RecordingSharing extends ExportSharing {
  RecordingSharing({
    required super.currentAccountId,
    required super.temporaryDirectory,
    required super.transport,
  });

  int requests = 0, finished = 0;

  @override
  Future<ShareResultStatus> share({
    required String accountId,
    required ExportDocument document,
    required Rect origin,
    bool Function()? isCurrent,
  }) async {
    requests++;
    try {
      return await super.share(
        accountId: accountId,
        document: document,
        origin: origin,
        isCurrent: isCurrent,
      );
    } finally {
      finished++;
    }
  }
}

/// Numbers each export: a later session of A must not show the text of an
/// earlier one either.
class _Exports implements AccountRepository {
  late String? Function() account;
  int calls = 0;

  /// What the next export waits for.
  Completer<void>? hold;

  @override
  Future<Map<String, dynamic>> exportPersonalData() async {
    final text = 'export ${++calls} of ${account()}';
    final waiting = hold;
    hold = null;
    if (waiting != null) await waiting.future;
    return {'profile': text, 'total_minor': 9223372036854775807};
  }

  @override
  Future<List<String>> deletionBlockers() => throw UnimplementedError();

  @override
  Future<void> deleteAccount(
    String password, {
    required String accountId,
    required Future<void> Function() onDeletionConfirmed,
  }) => throw UnimplementedError();
}

/// The account page and the personal export it opens, as account A.
class JsonPage {
  JsonPage(this.tester);

  final WidgetTester tester;
  final app = SessionApp();
  final exports = _Exports();
  final root = Directory.systemTemp.createTempSync('oweloop-json-page-');
  late final RecordingSharing sharing;

  /// The texts sent to the clipboard, and what its replies wait for.
  final clipboard = <String>[];
  Completer<void>? holdClipboard;

  /// The texts sent out of the page by any platform call.
  final sent = <String>[];

  /// The text of each file handed to the share sheet.
  final sheets = <String>[];

  /// What the next file preparation or share sheet waits for.
  Completer<void>? holdPreparation;
  Completer<ShareResult>? holdSheet;

  Future<void> openAccount() async {
    addTearDown(() => root.deleteSync(recursive: true));
    exports.account = () => app.account;
    sharing = RecordingSharing(
      currentAccountId: () => app.account,
      temporaryDirectory: () async {
        final hold = holdPreparation;
        holdPreparation = null;
        if (hold != null) await hold.future;
        return root;
      },
      transport: (params) async {
        sheets.add(File(params.files!.single.path).readAsStringSync());
        final hold = holdSheet;
        holdSheet = null;
        return hold == null
            ? const ShareResult('', ShareResultStatus.success)
            : await hold.future;
      },
    );
    app.overrides.addAll([
      exportSharingProvider.overrideWithValue(sharing),
      accountRepositoryProvider.overrideWithValue(exports),
    ]);
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        clipboard.add((call.arguments as Map)['text'] as String);
        sent.add(clipboard.last);
        await holdClipboard?.future;
      }
      if (const [
        'Share.invoke',
        'LookUp.invoke',
        'SearchWeb.invoke',
      ].contains(call.method)) {
        sent.add(call.arguments as String);
      }
      return null;
    });
    // An Android app that offers an action for selected text.
    messenger.setMockMethodCallHandler(SystemChannels.processText, (
      call,
    ) async {
      if (call.method == 'ProcessText.queryTextActions') {
        return {'translate': 'Translate'};
      }
      sent.add((call.arguments as List)[1] as String);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(SystemChannels.processText, null);
      messenger.setMockMethodCallHandler(SystemChannels.platform, null);
    });
    await app.start(tester);
    await goToAccount();
    expect(app.account, testUser.id);
  }

  Future<void> goToAccount() async {
    app.container.read(appRouterProvider).go(AppRoutes.account);
    await tester.pumpAndSettle();
  }

  /// Taps the export button of the account page without a frame.
  void export() => activate(find.text(exportButton));

  /// Opens the export of whoever is signed in and returns its text.
  Future<String> open() async {
    await tester.ensureVisible(find.text(exportButton));
    await tester.pumpAndSettle();
    export();
    await tester.pumpAndSettle();
    final text = shown!;
    expect(text, contains('of ${app.account}'));
    return text;
  }

  Future<String> openAsA() async {
    await openAccount();
    return open();
  }

  /// The JSON painted in the last frame, also on a page that is leaving.
  String? get shown {
    final texts = tester.stateList<EditableTextState>(
      find.byWidgetPredicate(
        (widget) => widget is EditableText && widget.maxLines == null,
        skipOffstage: false,
      ),
    );
    return texts.isEmpty ? null : texts.single.renderEditable.plainText;
  }

  /// Selects the whole JSON, opens its toolbar and returns its items.
  Future<List<ContextMenuButtonItem>> selectAll() async {
    await tester.longPressAt(
      tester.getTopLeft(find.byType(EditableText)) + const Offset(20, 5),
    );
    await tester.pumpAndSettle();
    final field = tester.state<EditableTextState>(find.byType(EditableText));
    field.selectAll(SelectionChangedCause.toolbar);
    await tester.pumpAndSettle();
    field.showToolbar();
    await tester.pumpAndSettle();
    // The field records its text for undo after half a second.
    await tester.pump(const Duration(seconds: 1));
    final selection = field.textEditingValue.selection;
    expect(selection.textInside(field.textEditingValue.text), shown);
    expect(field.widget.focusNode.hasFocus, isTrue);
    return tester
        .widget<AdaptiveTextSelectionToolbar>(
          find.byType(AdaptiveTextSelectionToolbar),
        )
        .buttonItems!;
  }

  /// Whether the account page is waiting for its own action.
  bool get busy =>
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(
              OutlinedButton,
              exportButton,
              skipOffstage: false,
            ),
          )
          .onPressed ==
      null;

  /// Whether the account page's name field, Save profile and Delete account
  /// are enabled, in that order.
  (bool, bool, bool) get otherActions {
    ButtonStyleButton button(Type type, String label) =>
        tester.widget(find.widgetWithText(type, label, skipOffstage: false));
    return (
      tester
          .widget<TextField>(
            find.widgetWithText(TextField, 'Display name', skipOffstage: false),
          )
          .enabled!,
      button(FilledButton, 'Save profile').enabled,
      button(OutlinedButton, 'Delete account').enabled,
    );
  }

  void activate(Finder button) => act(button, SemanticsAction.tap);

  /// Performs [action] on [target] as a screen reader does, without a frame.
  /// The binding ignores an action for a missing node, so this checks the node
  /// and its action first.
  void act(Finder target, SemanticsAction action) {
    final node = tester.getSemantics(target);
    expect(node.attached, isTrue, reason: '$target has a semantics node');
    expect(node.getSemanticsData().hasAction(action), isTrue);
    tester.binding.performSemanticsAction(
      SemanticsActionEvent(
        type: action,
        viewId: tester.view.viewId,
        nodeId: node.id,
      ),
    );
  }

  /// Runs [change] to its end without a frame, so A's page is still mounted.
  Future<void> change(Change change) async {
    final auth = app.container.read(authenticationControllerProvider);
    final session = auth.authenticatedSession;
    if (change.shared case final shared?) {
      await app.session.change(tester, shared, frame: false);
    } else {
      app.session.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: testUser,
        ),
      );
      await tester.idle();
    }
    expect(auth.isCurrentSession(session), isFalse);
    expect(auth.state.user?.id, switch (change) {
      Change.signOut => null,
      Change.switchAccount => otherUser.id,
      Change.switchAndReturn || Change.replaceSameAccount => testUser.id,
    });
  }

  /// Lets real file work run, without a frame, until [done].
  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      await tester.idle();
    }
    expect(done(), isTrue, reason: 'the file work ended');
  }

  List<File> get files =>
      root.listSync(recursive: true).whereType<File>().toList();

  /// Draws frames until everything has settled and expects no JSON and no
  /// message in any of them, and no export page at the end.
  Future<void> expectNothingShown() async {
    for (var frame = 0; frame < 60; frame++) {
      await tester.pump(const Duration(milliseconds: 16));
      expect(shown ?? '', isEmpty, reason: 'frame $frame');
      for (final message in [loadFailure, shareFailure, shareSuccess, copied]) {
        expect(find.text(message, skipOffstage: false), findsNothing);
      }
    }
    await tester.pumpAndSettle();
    expect(find.text(pageTitle, skipOffstage: false), findsNothing);
    expect(tester.takeException(), isNull);
  }
}

void main() {
  group('in one session', () {
    testWidgets('Copy puts the JSON on the clipboard and says so', (
      tester,
    ) async {
      final page = JsonPage(tester);
      final text = await page.openAsA();
      expect(text, contains('"total_minor": "9223372036854775807"'));
      page.activate(find.byTooltip(copy));
      await tester.pumpAndSettle();
      expect(page.clipboard, [text]);
      expect(find.text(copied), findsOneWidget);
    });

    testWidgets('Share hands off the JSON and reports the result', (
      tester,
    ) async {
      final page = JsonPage(tester);
      final text = await page.openAsA();
      page.activate(find.byTooltip(share));
      await page.until(() => page.sharing.finished == 1);
      await tester.pumpAndSettle();
      expect(page.sheets, [text]);
      expect(page.files.single.parent.path, endsWith(testUser.id));
      expect(find.text(shareSuccess), findsOneWidget);
    });

    testWidgets('a share that fails says so', (tester) async {
      final page = JsonPage(tester);
      await page.openAsA();
      final hold = page.holdSheet = Completer();
      page.activate(find.byTooltip(share));
      await page.until(() => page.sheets.length == 1);
      hold.completeError(StateError('no sheet'));
      await page.until(() => page.sharing.finished == 1);
      await tester.pumpAndSettle();
      expect(find.text(shareFailure), findsOneWidget);
    });

    testWidgets('an export that fails says so and can be retried', (
      tester,
    ) async {
      final page = JsonPage(tester);
      await page.openAccount();
      final hold = page.exports.hold = Completer();
      page.export();
      await tester.pump();
      expect(page.busy, isTrue);
      hold.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.text(loadFailure), findsOneWidget);
      expect(page.busy, isFalse);
      await page.open();
    });

    testWidgets('two export taps in one frame open one page', (tester) async {
      final page = JsonPage(tester);
      await page.openAccount();
      page.export();
      page.export();
      await tester.pumpAndSettle();
      expect(page.exports.calls, 1);
      expect(find.text(pageTitle), findsOneWidget);
    });

    testWidgets('an export tap after the answer, but before its page is drawn, '
        'opens no second page', (tester) async {
      final page = JsonPage(tester);
      await page.openAccount();
      page.export();
      await tester.idle();
      expect(page.exports.calls, 1);
      expect(find.text(pageTitle), findsNothing, reason: 'not drawn yet');
      page.export();
      await tester.pumpAndSettle();
      expect(page.exports.calls, 1);
      expect(find.text(pageTitle, skipOffstage: false), findsOneWidget);
    });

    testWidgets('the export button stays disabled while the page comes in', (
      tester,
    ) async {
      final page = JsonPage(tester);
      await page.openAccount();
      page.export();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      final route = ModalRoute.of(tester.element(find.byTooltip(copy)))!;
      expect(route.animation!.status, AnimationStatus.forward);
      expect(page.busy, isTrue);
      await tester.pumpAndSettle();
    });

    for (final fails in [false, true]) {
      testWidgets('the name, Save profile and Delete account wait for an '
          'export that ${fails ? 'fails' : 'succeeds'}', (tester) async {
        final page = JsonPage(tester);
        await page.openAccount();
        expect(page.otherActions, (true, true, true));
        final hold = page.exports.hold = Completer();
        page.export();
        await tester.pump();
        expect(page.exports.calls, 1);
        expect(page.otherActions, (false, false, false));
        fails ? hold.completeError(StateError('offline')) : hold.complete();
        await tester.pumpAndSettle();
        if (!fails) {
          await tester.pageBack();
          await tester.pumpAndSettle();
        }
        expect(page.otherActions, (true, true, true));
      });
    }

    testWidgets('closing the page leaves the account page ready', (
      tester,
    ) async {
      final page = JsonPage(tester);
      final first = await page.openAsA();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(page.shown, isNull);
      expect(page.busy, isFalse);
      expect(await page.open(), isNot(first));
    });

    for (final MapEntry(key: name, value: take) in takes.entries) {
      testWidgets(
        '$name takes the selected JSON',
        (tester) async {
          final page = JsonPage(tester);
          final text = await page.openAsA();
          await take(page, await page.selectAll());
          await tester.idle();
          if (name.startsWith('a drag')) {
            expect(page.sent.single, isNotEmpty);
            expect(text, contains(page.sent.single));
          } else {
            expect(page.sent, [text]);
          }
          await tester.pumpAndSettle();
        },
        variant: TargetPlatformVariant.only(platformOf(name)),
      );
    }

    testWidgets('the JSON cannot be edited, cut or pasted over', (
      tester,
    ) async {
      final page = JsonPage(tester);
      final text = await page.openAsA();
      final types = (await page.selectAll()).map((item) => item.type);
      expect(types, isNot(contains(ContextMenuButtonType.cut)));
      expect(types, isNot(contains(ContextMenuButtonType.paste)));
      await _ctrl(tester, LogicalKeyboardKey.keyX);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(page.shown, text);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('the JSON is drawn in the page\'s body text style', (
      tester,
    ) async {
      final page = JsonPage(tester);
      await page.openAsA();
      final json = find.byType(EditableText);
      final style = tester
          .state<EditableTextState>(json)
          .renderEditable
          .text!
          .style!;
      final body = Theme.of(tester.element(json)).textTheme.bodyMedium!;
      expect(
        (style.fontSize, style.color, style.height, style.decoration),
        (body.fontSize, body.color, body.height, body.decoration),
      );
    });

    testWidgets('an answer after the account page was left opens nothing', (
      tester,
    ) async {
      final page = JsonPage(tester);
      await page.openAccount();
      final hold = page.exports.hold = Completer();
      page.export();
      await tester.pump();
      page.app.container.read(appRouterProvider).go(AppRoutes.home);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));
      expect(
        find.text(exportButton, skipOffstage: false),
        findsOneWidget,
        reason: 'the account page is still leaving',
      );
      hold.complete();
      await page.expectNothingShown();
    });

    for (final leaving in [true, false]) {
      testWidgets(
        'a file prepared ${leaving ? 'while the page is leaving' : 'after the page left'} is not handed '
        'off',
        (tester) async {
          final page = JsonPage(tester);
          await page.openAsA();
          final hold = page.holdPreparation = Completer();
          page.activate(find.byTooltip(share));
          await tester.idle();
          expect(page.holdPreparation, isNull, reason: 'the share is waiting');
          await tester.pageBack();
          await tester.pump();
          if (!leaving) await tester.pumpAndSettle();
          expect(page.shown, leaving ? isNotEmpty : isNull);
          hold.complete();
          await page.until(() => page.sharing.finished == 1);
          expect([...page.sheets, ...page.files], isEmpty);
          await tester.pumpAndSettle();
          await page.expectNothingShown();
        },
      );
    }

    testWidgets('a copy that completes while the page is leaving says '
        'nothing', (tester) async {
      final page = JsonPage(tester);
      await page.openAsA();
      final hold = page.holdClipboard = Completer();
      page.activate(find.byTooltip(copy));
      await tester.idle();
      await tester.pageBack();
      await tester.pump();
      hold.complete();
      await tester.pump();
      expect(find.text(copied, skipOffstage: false), findsNothing);
      await tester.pumpAndSettle();
      await page.expectNothingShown();
    });
  });

  for (final change in Change.values) {
    group('after ${change.name}', () {
      testWidgets('the JSON page shows nothing and closes', (tester) async {
        final page = JsonPage(tester);
        final text = await page.openAsA();
        await page.change(change);
        expect(page.shown, text, reason: 'no frame yet');
        await page.expectNothingShown();
        expect(
          find.text(exportButton),
          change == Change.signOut ? findsNothing : findsOneWidget,
          reason: 'the page beneath stays while someone is signed in',
        );
      });

      testWidgets('a stale export tap requests nothing', (tester) async {
        final page = JsonPage(tester);
        await page.openAccount();
        await page.change(change);
        page.export();
        await tester.idle();
        expect(page.exports.calls, 0);
        await page.expectNothingShown();
      });

      for (final fails in [false, true]) {
        testWidgets('an answer that ${fails ? 'fails' : 'succeeds'} opens and '
            'says nothing', (tester) async {
          final page = JsonPage(tester);
          await page.openAccount();
          final hold = page.exports.hold = Completer();
          page.export();
          await tester.pump();
          expect(page.exports.calls, 1);
          await page.change(change);
          fails ? hold.completeError(StateError('offline')) : hold.complete();
          await tester.idle();
          await page.expectNothingShown();
        });
      }

      testWidgets('a page opened just before never shows its JSON', (
        tester,
      ) async {
        final page = JsonPage(tester);
        await page.openAccount();
        page.export();
        await tester.idle();
        expect(page.exports.calls, 1);
        expect(page.shown, isNull, reason: 'opened, but not built yet');
        await page.change(change);
        await page.expectNothingShown();
      });

      testWidgets('a page still coming in shows nothing more', (tester) async {
        final page = JsonPage(tester);
        await page.openAccount();
        page.export();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        final route = ModalRoute.of(tester.element(find.byTooltip(copy)))!;
        expect(route.animation!.status, AnimationStatus.forward);
        expect(page.shown, isNotEmpty);
        await page.change(change);
        await page.expectNothingShown();
      });

      testWidgets('a page still going out shows and gives nothing more', (
        tester,
      ) async {
        final page = JsonPage(tester);
        await page.openAsA();
        await page.selectAll();
        final route = ModalRoute.of(tester.element(find.byTooltip(copy)))!;
        await tester.pageBack();
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));
        expect(route.animation!.status, AnimationStatus.reverse);
        expect(page.shown, isNotEmpty);
        await page.change(change);
        await _ctrl(tester, LogicalKeyboardKey.keyA);
        await _ctrl(tester, LogicalKeyboardKey.keyC);
        await tester.idle();
        await page.expectNothingShown();
        expect(page.sent, isEmpty);
      });

      testWidgets('a page under another one is emptied and closed with it', (
        tester,
      ) async {
        final page = JsonPage(tester);
        await page.openAsA();
        final json = tester
            .widget<EditableText>(find.byType(EditableText))
            .controller;
        unawaited(
          Navigator.of(
            tester.element(find.byTooltip(copy)),
          ).push(MaterialPageRoute<void>(builder: (_) => const Text('on top'))),
        );
        await tester.pumpAndSettle();
        await page.change(change);
        expect(json.text, isEmpty, reason: 'emptied while covered');
        await page.expectNothingShown();
        expect(find.text('on top', skipOffstage: false), findsNothing);
      });

      testWidgets('a stale Share tap shares nothing', (tester) async {
        final page = JsonPage(tester);
        await page.openAsA();
        await page.change(change);
        page.activate(find.byTooltip(share));
        await page.until(() => page.sharing.finished == page.sharing.requests);
        expect(page.sharing.requests, 0);
        expect([...page.sheets, ...page.files], isEmpty);
        await page.expectNothingShown();
      });

      testWidgets('a stale Copy tap copies nothing', (tester) async {
        final page = JsonPage(tester);
        await page.openAsA();
        await page.change(change);
        page.activate(find.byTooltip(copy));
        await tester.idle();
        expect(page.clipboard, isEmpty);
        await page.expectNothingShown();
      });

      for (final MapEntry(key: name, value: take) in takes.entries) {
        testWidgets(
          '$name takes nothing from the selected JSON',
          (tester) async {
            final page = JsonPage(tester);
            final text = await page.openAsA();
            final items = await page.selectAll();
            await page.change(change);
            expect(page.shown, text, reason: 'no frame yet');
            await take(page, items);
            await tester.idle();
            expect(page.sent, isEmpty);
            await page.expectNothingShown();
            expect(page.sent, isEmpty);
          },
          variant: TargetPlatformVariant.only(platformOf(name)),
        );
      }

      testWidgets('a file being prepared is neither written nor handed off', (
        tester,
      ) async {
        final page = JsonPage(tester);
        await page.openAsA();
        final hold = page.holdPreparation = Completer();
        page.activate(find.byTooltip(share));
        await tester.idle();
        expect(page.holdPreparation, isNull, reason: 'the share is waiting');
        await page.change(change);
        hold.complete();
        await page.until(() => page.sharing.finished == 1);
        expect([...page.sheets, ...page.files], isEmpty);
        await page.expectNothingShown();
      });

      for (final fails in [false, true]) {
        testWidgets('a share that then ${fails ? 'fails' : 'succeeds'} says '
            'nothing', (tester) async {
          final page = JsonPage(tester);
          await page.openAsA();
          final hold = page.holdSheet = Completer();
          page.activate(find.byTooltip(share));
          await page.until(() => page.sheets.length == 1);
          await page.change(change);
          fails
              ? hold.completeError(StateError('no sheet'))
              : hold.complete(const ShareResult('', ShareResultStatus.success));
          await page.until(() => page.sharing.finished == 1);
          await page.expectNothingShown();
        });
      }

      testWidgets('a share refused for another open one says nothing', (
        tester,
      ) async {
        final page = JsonPage(tester);
        await page.openAsA();
        final hold = page.holdSheet = Completer();
        page.activate(find.byTooltip(share));
        await page.until(() => page.sheets.length == 1);
        page.activate(find.byTooltip(share));
        await page.change(change);
        await page.expectNothingShown();
        expect(find.text(shareInProgressMessage), findsNothing);
        hold.complete(const ShareResult('', ShareResultStatus.success));
        await page.until(() => page.sharing.finished == 2);
      });

      testWidgets('a message already on screen is gone after one frame', (
        tester,
      ) async {
        final page = JsonPage(tester);
        await page.openAsA();
        page.activate(find.byTooltip(copy));
        await tester.pumpAndSettle();
        expect(find.text(copied), findsOneWidget);
        await page.change(change);
        await page.expectNothingShown();
      });

      testWidgets('a copy that then completes says nothing', (tester) async {
        final page = JsonPage(tester);
        final text = await page.openAsA();
        final hold = page.holdClipboard = Completer();
        page.activate(find.byTooltip(copy));
        await tester.idle();
        expect(page.clipboard, [text]);
        await page.change(change);
        hold.complete();
        await tester.idle();
        await page.expectNothingShown();
      });
    });
  }

  for (final change in signedInChanges) {
    group('the session after ${change.name}', () {
      testWidgets('can export, select, copy and share its own JSON', (
        tester,
      ) async {
        final page = JsonPage(tester);
        final old = await page.openAsA();
        await page.selectAll();
        await page.change(change);
        await tester.pumpAndSettle();
        await page.goToAccount();
        final text = await page.open();
        expect(text, isNot(old));
        await page.selectAll();
        await _ctrl(tester, LogicalKeyboardKey.keyC);
        await tester.idle();
        page.activate(find.byTooltip(copy));
        page.activate(find.byTooltip(share));
        await page.until(() => page.sharing.finished == 1);
        expect(page.sent, [text, text]);
        expect(page.sheets, [text]);
        expect(page.files.single.parent.path, endsWith(page.app.account!));
      });

      testWidgets('can edit the name, save and delete while an export of A '
          'hangs', (tester) async {
        final page = JsonPage(tester);
        await page.openAccount();
        final hold = page.exports.hold = Completer();
        page.export();
        await tester.pump();
        expect(page.otherActions, (false, false, false));
        await page.change(change);
        await tester.pump();
        expect(page.otherActions, (true, true, true));
        hold.complete();
        await tester.pumpAndSettle();
        expect(page.otherActions, (true, true, true));
      });

      for (final fails in [false, true]) {
        testWidgets('is not kept busy by an export of A, nor disturbed when '
            'that ${fails ? 'fails' : 'succeeds'}', (tester) async {
          final page = JsonPage(tester);
          await page.openAccount();
          final hold = page.exports.hold = Completer();
          page.export();
          await tester.pump();
          expect(page.busy, isTrue);
          await page.change(change);
          await tester.pump();
          expect(page.busy, isFalse, reason: 'not kept busy by A');
          final own = page.exports.hold = Completer();
          page.export();
          await tester.pump();
          expect((page.exports.calls, page.busy), (2, true));
          fails ? hold.completeError(StateError('offline')) : hold.complete();
          await tester.idle();
          await tester.pump();
          expect(page.busy, isTrue, reason: 'its own export is still running');
          expect(page.shown, isNull);
          expect(find.text(loadFailure), findsNothing);
          own.complete();
          await tester.pumpAndSettle();
          expect(page.shown, contains('export 2 of ${page.app.account}'));
        });
      }
    });
  }
}
