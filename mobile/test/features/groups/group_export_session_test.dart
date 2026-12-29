import 'dart:async';
import 'dart:io';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/expenses/domain/exact_money.dart';
import 'package:oweloop/features/expenses/domain/expense_models.dart';
import 'package:oweloop/features/groups/presentation/group_export_screen.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';
import 'package:share_plus/share_plus.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/groups_fakes.dart';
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

const expenseButton = 'Expense CSV', settlementButton = 'Settlement CSV';
const shareButton = 'Share CSV file', copyButton = 'Copy CSV';
const loadFailure =
    'The complete export could not be loaded. No partial export is shown. Check your access and connection, then retry.';
const shareFailure =
    'Sharing could not complete. No destination save is confirmed.';
const shareSuccess =
    'Share sheet completed. Check the destination to confirm saving.';
const copied = 'CSV copied. Store the exported financial data privately.';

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

/// Has iOS ask for [direction], as its undo gesture does, without a frame.
Future<void> _systemUndo(WidgetTester tester, String direction) =>
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.undoManager.name,
      SystemChannels.undoManager.codec.encodeMethodCall(
        MethodCall('UndoManagerClient.handleUndo', [direction]),
      ),
      (_) {},
    );

/// Selects and copies everything with an iOS hardware keyboard, without a
/// frame.
Future<void> _cmdCopyAll(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
}

/// Selects the CSV by dragging a mouse over it, without a frame.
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

/// Every way to take the selected CSV out of the page without its Copy and
/// Share buttons, each run without a frame. The CSV is selected and the
/// selection toolbar is open. `items` are the ones that toolbar shows.
final takes =
    <
      String,
      Future<void> Function(ExportPage page, List<ContextMenuButtonItem> items)
    >{
      'the toolbar Copy button': (page, _) =>
          page.tester.tap(find.text('Copy')),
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
      'Ctrl+Z, Ctrl+A and Ctrl+C': (page, _) async {
        await _ctrl(page.tester, LogicalKeyboardKey.keyZ);
        await _ctrl(page.tester, LogicalKeyboardKey.keyA);
        await _ctrl(page.tester, LogicalKeyboardKey.keyC);
      },
      'the accessibility copy action': (page, _) async =>
          page.act(find.byType(EditableText), SemanticsAction.copy),
      'a drag selection and Ctrl+C': (page, _) async {
        await _drag(page.tester);
        await _ctrl(page.tester, LogicalKeyboardKey.keyC);
      },
      'Ctrl+Shift+Z, Ctrl+A and Ctrl+C': (page, _) async {
        await _ctrl(page.tester, LogicalKeyboardKey.keyZ, shift: true);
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
        'the iOS system $direction, Cmd+A and Cmd+C': (page, _) async {
          await _systemUndo(page.tester, direction);
          await _cmdCopyAll(page.tester);
        },
    };

/// Toolbar items that only one of the two mobile platforms offers.
TargetPlatform platformOf(String take) =>
    take.contains('iOS') ||
        take.contains('lookUp') ||
        take.contains('searchWeb') ||
        take.contains('share')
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

class _HeldSettlements extends RecordingSettlementsRepository {
  _HeldSettlements(super.log);

  Completer<void>? hold;

  @override
  Future<List<SettlementRecord>> loadGroupSettlements({
    required String groupId,
    required String currencyCode,
  }) async {
    await hold?.future;
    return super.loadGroupSettlements(
      groupId: groupId,
      currencyCode: currencyCode,
    );
  }
}

class _ExportApp extends SessionApp {
  late final _settlements = _HeldSettlements(log);

  @override
  _HeldSettlements get settlements => _settlements;
}

/// The export page of one group, opened as account A.
class ExportPage {
  ExportPage(this.tester);

  final WidgetTester tester;
  final app = _ExportApp();
  final root = Directory.systemTemp.createTempSync('oweloop-export-page-');
  late final RecordingSharing sharing;

  /// The texts sent to the clipboard, and what its replies wait for.
  final clipboard = <String>[];
  Completer<void>? holdClipboard;

  /// The texts sent out of the page by any platform call.
  final sent = <String>[];

  /// `file name: text` for each file handed to the share sheet.
  final sheets = <String>[];

  /// What the next expense load, file preparation or share sheet waits for.
  Completer<void>? holdLoad, holdPreparation;
  Completer<ShareResult>? holdSheet;
  var _loads = 0;

  Future<void> open() async {
    addTearDown(() => root.deleteSync(recursive: true));
    // Each load is numbered: a later session of A must not show the text of an
    // earlier one either.
    app.expenses.loadExpensesHandler = () async {
      final text = 'ledger ${++_loads} of ${app.account}';
      final hold = holdLoad;
      holdLoad = null;
      if (hold != null) await hold.future;
      return [_expense(text)];
    };
    app.settlements.settlements = [_settlement];
    sharing = RecordingSharing(
      currentAccountId: () => app.account,
      temporaryDirectory: () async {
        final hold = holdPreparation;
        holdPreparation = null;
        if (hold != null) await hold.future;
        return root;
      },
      transport: (params) async {
        final file = File(params.files!.single.path);
        sheets.add('${file.uri.pathSegments.last}: ${file.readAsStringSync()}');
        final hold = holdSheet;
        holdSheet = null;
        return hold == null
            ? const ShareResult('', ShareResultStatus.success)
            : await hold.future;
      },
    );
    app.overrides.add(exportSharingProvider.overrideWithValue(sharing));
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
    addTearDown(
      () =>
          messenger.setMockMethodCallHandler(SystemChannels.processText, null),
    );
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    await app.start(tester);
    app.container
        .read(appRouterProvider)
        .go(AppRoutes.groupExportPath(testGroup.id));
    await tester.pumpAndSettle();
    expect(app.account, testUser.id);
  }

  /// Opens the page and shows an expense CSV loaded by A, and returns it.
  Future<String> openWithText() async {
    await open();
    await tester.tap(find.text(expenseButton));
    await tester.pumpAndSettle();
    final text = shown!;
    expect(text, contains('of ${testUser.id}'));
    return text;
  }

  /// The CSV painted in the last frame, also on a page that is leaving.
  String? get shown {
    final texts = tester.stateList<EditableTextState>(
      find.descendant(
        of: find.byType(GroupExportScreen, skipOffstage: false),
        matching: find.byType(EditableText, skipOffstage: false),
        skipOffstage: false,
      ),
    );
    return texts.isEmpty ? null : texts.single.renderEditable.plainText;
  }

  /// Selects the whole CSV, opens its toolbar and returns its items.
  Future<List<ContextMenuButtonItem>> selectAll() async {
    // Tall enough that showing the end of the selection scrolls nothing away.
    tester.view.physicalSize = const Size(2400, 4800);
    addTearDown(tester.view.resetPhysicalSize);
    await tester.pumpAndSettle();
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

  bool get busy =>
      tester
          .widget<OutlinedButton>(
            find.widgetWithText(OutlinedButton, expenseButton),
          )
          .onPressed ==
      null;

  /// Activates the button labelled [label] as a screen reader does, without a
  /// frame. The binding ignores an action for a missing node, so this checks
  /// the node and its action first.
  void activate(String label) => act(find.text(label), SemanticsAction.tap);

  /// [activate] for any [action] on the node of [target].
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

  /// Runs [change] to its end without a frame, so A's page is still mounted,
  /// out of sight when another page is [covering] it.
  Future<void> change(Change change, {bool covering = false}) async {
    final session = app.container
        .read(authenticationControllerProvider)
        .authenticatedSession;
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
    final auth = app.container.read(authenticationControllerProvider);
    expect(auth.isCurrentSession(session), isFalse);
    expect(auth.state.user?.id, switch (change) {
      Change.signOut => null,
      Change.switchAccount => otherUser.id,
      Change.switchAndReturn || Change.replaceSameAccount => testUser.id,
    });
    expect(
      find.text(expenseButton, skipOffstage: !covering),
      findsOneWidget,
      reason: 'still mounted',
    );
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

  /// `account/text` for each exported file on the device.
  List<String> get files => [
    for (final file in root.listSync(recursive: true).whereType<File>())
      '${file.parent.uri.pathSegments.lastWhere((s) => s.isNotEmpty)}/'
          '${file.readAsStringSync()}',
  ];

  void expectNoMessage() {
    for (final message in [loadFailure, shareFailure, shareSuccess, copied]) {
      expect(find.text(message, skipOffstage: false), findsNothing);
    }
    expect(tester.takeException(), isNull);
  }
}

ExpenseRecord _expense(String description) => ExpenseRecord(
  id: 'expense-1',
  groupId: testGroup.id,
  description: description,
  total: const ExactMoney(currencyCode: 'AUD', minorUnits: 1000),
  occurredAt: DateTime.utc(2026, 7, 29, 12),
  status: ExpenseStatus.posted,
  payers: const [],
  splits: const [],
);

final _settlement = SettlementRecord(
  id: 'settlement-1',
  groupId: testGroup.id,
  payingMemberId: 'member-a',
  payingMemberName: 'Payer of ${testUser.id}',
  receivingMemberId: 'member-b',
  receivingMemberName: 'Morgan',
  amount: const ExactMoney(currencyCode: 'AUD', minorUnits: 1250),
  settledAt: DateTime.utc(2026, 8, 1, 12),
  isVoided: false,
);

void main() {
  group('in one session', () {
    testWidgets('each Generate button shows its own ledger', (tester) async {
      final page = ExportPage(tester);
      await page.open();
      page.activate(expenseButton);
      await tester.pumpAndSettle();
      expect(page.shown, contains('of ${testUser.id}'));
      page.activate(settlementButton);
      await tester.pumpAndSettle();
      expect(page.shown, contains('Payer of ${testUser.id}'));
      expect(page.busy, isFalse);
      page.expectNoMessage();
    });

    testWidgets('a failed load says so and can be retried', (tester) async {
      final page = ExportPage(tester);
      await page.open();
      final hold = page.holdLoad = Completer();
      page.activate(expenseButton);
      await tester.pump();
      expect(page.busy, isTrue);
      hold.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.text(loadFailure), findsOneWidget);
      expect(page.shown, isNull);
      page.activate(expenseButton);
      await tester.pumpAndSettle();
      expect(page.shown, isNotNull);
      expect(find.text(loadFailure), findsNothing);
    });

    testWidgets('a load of the other ledger that fails leaves no CSV to share '
        'or copy', (tester) async {
      final page = ExportPage(tester);
      await page.openWithText();
      final hold = page.app.settlements.hold = Completer();
      void expectNoCsv() {
        expect(page.shown, isNull);
        expect(find.text(shareButton), findsNothing);
        expect(find.text(copyButton), findsNothing);
      }

      page.activate(settlementButton);
      await tester.pump();
      expect(page.busy, isTrue);
      expectNoCsv();
      hold.completeError(StateError('offline'));
      await tester.pumpAndSettle();
      expect(find.text(loadFailure), findsOneWidget);
      expectNoCsv();
    });

    testWidgets('Copy still works while a share is open', (tester) async {
      final page = ExportPage(tester);
      final text = await page.openWithText();
      final hold = page.holdSheet = Completer();
      page.activate(shareButton);
      await page.until(() => page.sheets.length == 1);
      await tester.pump();
      expect(page.busy, isTrue);
      page.activate(copyButton);
      await tester.idle();
      expect(page.clipboard, [text]);
      hold.complete(const ShareResult('', ShareResultStatus.success));
      await page.until(() => page.sharing.finished == 1);
    });

    testWidgets('Share hands off the CSV from the account folder', (
      tester,
    ) async {
      final page = ExportPage(tester);
      final text = await page.openWithText();
      page.activate(shareButton);
      await page.until(() => page.sharing.finished == 1);
      await tester.pumpAndSettle();
      expect(page.sheets.single, startsWith('oweloop-expenses-'));
      expect(page.sheets.single, endsWith(': $text'));
      expect(page.files, ['${testUser.id}/$text']);
      expect(find.text(shareSuccess), findsOneWidget);
      expect(page.busy, isFalse);
    });

    testWidgets('a share that fails says so', (tester) async {
      final page = ExportPage(tester);
      await page.openWithText();
      final hold = page.holdSheet = Completer();
      page.activate(shareButton);
      await page.until(() => page.sheets.length == 1);
      hold.completeError(StateError('no sheet'));
      await page.until(() => page.sharing.finished == 1);
      await tester.pumpAndSettle();
      expect(find.text(shareFailure), findsOneWidget);
      expect(page.busy, isFalse);
    });

    testWidgets('a share while another is open says so and opens no second '
        'sheet', (tester) async {
      final page = ExportPage(tester);
      await page.openWithText();
      final hold = page.holdSheet = Completer();
      final other = page.sharing.share(
        accountId: page.app.account!,
        document: ExportDocument(kind: 'other', text: 'other', isJson: true),
        origin: Rect.zero,
      );
      await page.until(() => page.sheets.length == 1);
      page.activate(shareButton);
      await page.until(() => page.sharing.finished == 1);
      await tester.pumpAndSettle();
      expect(find.text(shareInProgressMessage), findsOneWidget);
      expect(page.busy, isFalse);
      hold.complete(const ShareResult('', ShareResultStatus.success));
      await page.until(() => page.sharing.finished == 2);
      await other;
      expect(page.sheets, hasLength(1), reason: 'the second is not queued');
    });

    testWidgets('Copy puts the CSV on the clipboard and says so', (
      tester,
    ) async {
      final page = ExportPage(tester);
      final text = await page.openWithText();
      page.activate(copyButton);
      await tester.pumpAndSettle();
      expect(page.clipboard, [text]);
      expect(find.text(copied), findsOneWidget);
    });

    for (final MapEntry(key: name, value: take) in takes.entries) {
      testWidgets(
        '$name takes the selected CSV',
        (tester) async {
          final page = ExportPage(tester);
          final text = await page.openWithText();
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

    for (final how in ['Ctrl+Z', 'iOS system undo']) {
      testWidgets(
        '$how after a load that ended before a frame keeps the '
        'ledger that Share and Copy send',
        (tester) async {
          final page = ExportPage(tester);
          final first = await page.openWithText();
          await page.selectAll();
          page.activate(settlementButton);
          await tester.idle();
          expect(page.shown, first, reason: 'no frame yet');
          await tester.pumpAndSettle();
          final second = page.shown!;
          expect(second, contains('Payer of ${testUser.id}'));
          // Past the delay with which a field records its text for undo.
          await tester.pump(const Duration(seconds: 1));
          if (how == 'Ctrl+Z') {
            await _ctrl(tester, LogicalKeyboardKey.keyZ);
          } else {
            await _systemUndo(tester, 'undo');
          }
          await tester.pumpAndSettle();
          expect(page.shown, second);
          await page.selectAll();
          await _ctrl(tester, LogicalKeyboardKey.keyC);
          await _cmdCopyAll(tester);
          await tester.idle();
          expect(page.sent, [second]);
        },
        variant: TargetPlatformVariant.only(
          how == 'Ctrl+Z' ? TargetPlatform.android : TargetPlatform.iOS,
        ),
      );
    }

    testWidgets('the CSV looks like the page\'s other text', (tester) async {
      final page = ExportPage(tester);
      await page.openWithText();
      final intro = tester.renderObject<RenderParagraph>(
        find.textContaining('Each export reads one complete'),
      );
      final csv = tester.state<EditableTextState>(find.byType(EditableText));
      expect(csv.renderEditable.text!.style, intro.text.style);
    });

    testWidgets('the CSV cannot be edited, cut or pasted over', (tester) async {
      final page = ExportPage(tester);
      final text = await page.openWithText();
      final items = await page.selectAll();
      expect(
        items.map((item) => item.type),
        isNot(contains(ContextMenuButtonType.cut)),
      );
      expect(
        items.map((item) => item.type),
        isNot(contains(ContextMenuButtonType.paste)),
      );
      await _ctrl(tester, LogicalKeyboardKey.keyX);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
      await tester.pumpAndSettle();
      expect(page.shown, text);
      expect(tester.testTextInput.isVisible, isFalse);
    });

    testWidgets('two Share taps in one frame hand off once', (tester) async {
      final page = ExportPage(tester);
      await page.openWithText();
      page.activate(shareButton);
      page.activate(shareButton);
      await page.until(() => page.sharing.finished == page.sharing.requests);
      expect(page.sharing.requests, 1);
      expect(page.sheets, hasLength(1));
    });

    testWidgets('two Generate taps in one frame load once', (tester) async {
      final page = ExportPage(tester);
      await page.open();
      final loads = page.app.expenses.loadExpensesCalls;
      page.activate(expenseButton);
      page.activate(expenseButton);
      await tester.idle();
      expect(page.app.expenses.loadExpensesCalls, loads + 1);
    });

    testWidgets('Share and Copy use the text and kind on screen, not a later '
        'load', (tester) async {
      final page = ExportPage(tester);
      final text = await page.openWithText();
      page.activate(settlementButton);
      await tester.idle();
      expect(page.shown, text, reason: 'no frame has shown the settlements');
      page.activate(copyButton);
      page.activate(shareButton);
      await page.until(() => page.sharing.finished == 1);
      expect(page.clipboard, [text]);
      expect(page.sheets.single, startsWith('oweloop-expenses-'));
      expect(page.sheets.single, endsWith(': $text'));
      await tester.pumpAndSettle();
      expect(page.shown, contains('Payer of ${testUser.id}'));
    });

    testWidgets('leaving the page while the file is prepared stops the '
        'handoff', (tester) async {
      final page = ExportPage(tester);
      await page.openWithText();
      final hold = page.holdPreparation = Completer();
      page.activate(shareButton);
      await tester.idle();
      page.app.container.read(appRouterProvider).go(AppRoutes.home);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(expenseButton, skipOffstage: false), findsNothing);
      hold.complete();
      await page.until(() => page.sharing.finished == 1);
      await tester.pumpAndSettle();
      expect([...page.sheets, ...page.files], isEmpty);
      page.expectNoMessage();
    });
  });

  for (final change in Change.values) {
    group('after ${change.name}', () {
      for (final button in [expenseButton, settlementButton]) {
        testWidgets('a stale $button tap loads nothing', (tester) async {
          final page = ExportPage(tester);
          await page.openWithText();
          await page.change(change);
          final loads = (
            page.app.expenses.loadExpensesCalls,
            page.app.settlements.loadCalls,
          );
          page.activate(button);
          await tester.idle();
          expect((
            page.app.expenses.loadExpensesCalls,
            page.app.settlements.loadCalls,
          ), loads);
          await tester.pumpAndSettle();
          expect(page.shown, isNull);
          page.expectNoMessage();
        });
      }

      testWidgets('a stale Share tap shares nothing', (tester) async {
        final page = ExportPage(tester);
        await page.openWithText();
        await page.change(change);
        page.activate(shareButton);
        await page.until(() => page.sharing.finished == page.sharing.requests);
        expect(page.sharing.requests, 0);
        expect([...page.sheets, ...page.files], isEmpty);
        await tester.pumpAndSettle();
        page.expectNoMessage();
      });

      testWidgets('a stale Copy tap copies nothing', (tester) async {
        final page = ExportPage(tester);
        await page.openWithText();
        await page.change(change);
        page.activate(copyButton);
        await tester.idle();
        expect(page.clipboard, isEmpty);
        await tester.pumpAndSettle();
        page.expectNoMessage();
      });

      for (final MapEntry(key: name, value: take) in takes.entries) {
        testWidgets(
          '$name takes nothing from the selected CSV',
          (tester) async {
            final page = ExportPage(tester);
            final text = await page.openWithText();
            final items = await page.selectAll();
            await page.change(change);
            expect(page.shown, text, reason: 'no frame yet');
            await take(page, items);
            await tester.idle();
            expect(page.sent, isEmpty);
            await tester.pumpAndSettle();
            expect(page.sent, isEmpty);
            expect(page.shown, isNull);
            page.expectNoMessage();
          },
          variant: TargetPlatformVariant.only(platformOf(name)),
        );
      }

      testWidgets('a CSV that had lost the focus gives nothing to mouse focus, '
          'Ctrl+Z, Ctrl+A and Ctrl+C', (tester) async {
        final page = ExportPage(tester);
        await page.openWithText();
        await page.selectAll();
        final field = tester.widget<EditableText>(find.byType(EditableText));
        field.focusNode.unfocus();
        await tester.pumpAndSettle();
        expect(field.focusNode.hasFocus, isFalse);
        await page.change(change);
        await _drag(tester);
        await _ctrl(tester, LogicalKeyboardKey.keyZ);
        await _ctrl(tester, LogicalKeyboardKey.keyA);
        await _ctrl(tester, LogicalKeyboardKey.keyC);
        await tester.idle();
        expect(page.sent, isEmpty);
      });

      testWidgets('the CSV is gone after one frame', (tester) async {
        final page = ExportPage(tester);
        final text = await page.openWithText();
        await page.change(change);
        expect(page.shown, text, reason: 'no frame yet');
        await tester.pump();
        expect(page.shown, isNull);
        expect(find.text(shareButton, skipOffstage: false), findsNothing);
        expect(find.text(copyButton, skipOffstage: false), findsNothing);
      });

      testWidgets('a message is gone after one frame', (tester) async {
        final page = ExportPage(tester);
        await page.open();
        final hold = page.holdLoad = Completer();
        page.activate(expenseButton);
        await tester.idle();
        hold.completeError(StateError('offline'));
        await tester.pumpAndSettle();
        expect(find.text(loadFailure), findsOneWidget);
        await page.change(change);
        await tester.pump();
        page.expectNoMessage();
      });

      for (final fails in [false, true]) {
        testWidgets('a load that then ${fails ? 'fails' : 'succeeds'} shows '
            'nothing', (tester) async {
          final page = ExportPage(tester);
          await page.open();
          final hold = page.holdLoad = Completer();
          page.activate(expenseButton);
          await tester.idle();
          expect(page.holdLoad, isNull, reason: 'the export is waiting');
          await page.change(change);
          fails ? hold.completeError(StateError('offline')) : hold.complete();
          await tester.idle();
          await tester.pump();
          expect(page.shown, isNull);
          page.expectNoMessage();
        });
      }

      testWidgets('a file being prepared is neither written nor handed '
          'off', (tester) async {
        final page = ExportPage(tester);
        await page.openWithText();
        final hold = page.holdPreparation = Completer();
        page.activate(shareButton);
        await tester.idle();
        expect(page.holdPreparation, isNull, reason: 'the share is waiting');
        await page.change(change);
        hold.complete();
        await page.until(() => page.sharing.finished == 1);
        expect([...page.sheets, ...page.files], isEmpty);
        await tester.pump();
        page.expectNoMessage();
      });

      testWidgets('a copy that then completes says nothing', (tester) async {
        final page = ExportPage(tester);
        final text = await page.openWithText();
        final hold = page.holdClipboard = Completer();
        page.activate(copyButton);
        await tester.idle();
        expect(page.clipboard, [text]);
        await page.change(change);
        hold.complete();
        await tester.idle();
        await tester.pump();
        page.expectNoMessage();
      });
    });
  }

  for (final change in signedInChanges) {
    group('the session after ${change.name}', () {
      testWidgets('can generate, copy and share its own CSV', (tester) async {
        final page = ExportPage(tester);
        final old = await page.openWithText();
        await page.change(change);
        await tester.pumpAndSettle();
        page.activate(expenseButton);
        await tester.pumpAndSettle();
        final text = page.shown!;
        expect(text, contains('of ${page.app.account}'));
        expect(text, isNot(old));
        page.activate(copyButton);
        page.activate(shareButton);
        await page.until(() => page.sharing.finished == 1);
        expect(page.clipboard, [text]);
        expect(page.sheets.single, endsWith(': $text'));
        expect(page.files, ['${page.app.account}/$text']);
      });

      testWidgets('is told that A\'s share sheet is still open', (
        tester,
      ) async {
        final page = ExportPage(tester);
        await page.openWithText();
        final hold = page.holdSheet = Completer();
        page.activate(shareButton);
        await page.until(() => page.sheets.length == 1);
        await page.change(change);
        await tester.pumpAndSettle();
        page.activate(expenseButton);
        await tester.pumpAndSettle();
        page.activate(shareButton);
        await page.until(() => page.sharing.finished == 1);
        await tester.pumpAndSettle();
        expect(find.text(shareInProgressMessage), findsOneWidget);
        hold.complete(const ShareResult('', ShareResultStatus.success));
        await page.until(() => page.sharing.finished == 2);
        expect(page.sheets, hasLength(1), reason: 'it is not shared later');
      });

      testWidgets('can select and copy its own CSV', (tester) async {
        final page = ExportPage(tester);
        await page.openWithText();
        await page.selectAll();
        await page.change(change);
        await tester.pumpAndSettle();
        page.activate(expenseButton);
        await tester.pumpAndSettle();
        final text = page.shown!;
        expect(text, contains('of ${page.app.account}'));
        await page.selectAll();
        await _ctrl(tester, LogicalKeyboardKey.keyC);
        await tester.idle();
        expect(page.sent, [text]);
      });

      testWidgets('keeps the focus and undo of a field on a page that covers '
          'the CSV', (tester) async {
        final page = ExportPage(tester);
        await page.openWithText();
        await page.selectAll();
        final csv = tester
            .widget<EditableText>(find.byType(EditableText))
            .controller;
        final other = TextEditingController(text: 'one');
        final focus = FocusNode();
        addTearDown(other.dispose);
        addTearDown(focus.dispose);
        final navigator = Navigator.of(tester.element(find.text(copyButton)));
        unawaited(
          navigator.push(
            MaterialPageRoute<void>(
              builder: (_) => Scaffold(
                body: TextField(
                  controller: other,
                  focusNode: focus,
                  autofocus: true,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        await tester.enterText(find.byType(EditableText), 'two');
        await tester.pump(const Duration(seconds: 1));
        expect(csv.text, isNotEmpty);
        await page.change(change, covering: true);
        expect(csv.text, isEmpty, reason: 'emptied while covered');
        await tester.pumpAndSettle();
        expect(focus.hasFocus, isTrue);
        await _systemUndo(tester, 'undo');
        expect(other.text, 'one');
      }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

      testWidgets('keeps its CSV on screen when A\'s load ends late', (
        tester,
      ) async {
        final page = ExportPage(tester);
        await page.open();
        final hold = page.holdLoad = Completer();
        page.activate(expenseButton);
        await tester.pump();
        expect(page.holdLoad, isNull, reason: 'A\'s load is waiting');
        await page.change(change);
        await tester.pump();
        page.activate(expenseButton);
        await tester.pumpAndSettle();
        final own = page.shown!;
        expect(own, contains('of ${page.app.account}'));
        hold.complete();
        await tester.pumpAndSettle();
        expect(page.shown, own);
      });

      // How A's request ends while the next session's own load is running.
      Future<void> lateEnd(
        WidgetTester tester,
        ExportPage page,
        Future<void> Function() end,
      ) async {
        await page.change(change);
        await tester.pump();
        expect(page.busy, isFalse, reason: 'not kept busy by A');
        final own = page.holdLoad = Completer();
        page.activate(expenseButton);
        await tester.pump();
        expect((page.holdLoad, page.busy), (null, true));
        await end();
        await tester.pump();
        expect(page.busy, isTrue, reason: 'its own load is still running');
        expect(page.shown, isNull);
        page.expectNoMessage();
        own.complete();
        await tester.pumpAndSettle();
        expect(page.shown, contains('of ${page.app.account}'));
        expect(page.busy, isFalse);
      }

      for (final fails in [false, true]) {
        final how = fails ? 'fails' : 'succeeds';
        testWidgets('exports while A\'s load hangs, and is not disturbed when '
            'that $how', (tester) async {
          final page = ExportPage(tester);
          await page.open();
          final hold = page.holdLoad = Completer();
          page.activate(expenseButton);
          await tester.pump();
          expect((page.holdLoad, page.busy), (null, true));
          await lateEnd(tester, page, () async {
            fails ? hold.completeError(StateError('offline')) : hold.complete();
            await tester.idle();
          });
        });

        testWidgets('exports while A\'s share sheet is open, and is not '
            'disturbed when that $how', (tester) async {
          final page = ExportPage(tester);
          await page.openWithText();
          final hold = page.holdSheet = Completer();
          page.activate(shareButton);
          await page.until(() => page.sheets.length == 1);
          await tester.pump();
          expect(page.busy, isTrue);
          await lateEnd(tester, page, () async {
            fails
                ? hold.completeError(StateError('no sheet'))
                : hold.complete(
                    const ShareResult('', ShareResultStatus.success),
                  );
            await page.until(() => page.sharing.finished == 1);
          });
        });
      }
    });
  }
}
