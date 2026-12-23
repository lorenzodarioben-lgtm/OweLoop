import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/data/receipts_repository.dart';
import 'package:oweloop/features/expenses/presentation/expense_receipts_section.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/receipts_fakes.dart';
import '../../fakes/session_fakes.dart';

/// A starts with one image and B with one PDF, so each account's list reads
/// differently. An upload adds an image to the list of the account sending it.
class AccountReceipts extends ReceiptFake {
  String? Function() account = () => null;

  /// `account:upload ID` for each upload, in call order.
  final uploads = <String>[];
  final _stored = <String, List<String>>{};

  /// The next upload, or the next list load, waits for these.
  Completer<void>? holdUpload, holdLoad;

  @override
  Future<ReceiptSnapshot> load(String expenseId) async {
    final who = account();
    final hold = holdLoad;
    holdLoad = null;
    if (hold != null) await hold.future;
    ExpenseReceipt receipt(String id, String mime) => ExpenseReceipt.fromMap({
      'id': id,
      'object_key': 'object of $id',
      'state': 'ready',
      'mime_type': mime,
      'can_delete': true,
    });
    return ReceiptSnapshot([
      if (who == testUser.id) receipt('first of A', 'image/png'),
      if (who == otherUser.id) receipt('first of B', 'application/pdf'),
      for (final id in _stored[who] ?? <String>[]) receipt(id, 'image/png'),
    ], canUpload: who != null);
  }

  @override
  Future<void> upload(String expenseId, ReceiptUpload upload) async {
    final who = account()!;
    uploads.add('$who:${upload.id}');
    final hold = holdUpload;
    holdUpload = null;
    if (hold != null) await hold.future;
    if (this.fail) throw StateError('response lost');
    (_stored[who] ??= []).add(upload.id);
  }
}

/// A valid image that counts the attempts to read it. The first read waits
/// for [hold].
class PickedFile extends XFile {
  PickedFile({this.hold})
    : super.fromData(receiptPng, path: 'receipt.png', mimeType: 'image/png');
  final Completer<void>? hold;
  int reads = 0;

  @override
  Future<int> length() async {
    reads++;
    await hold?.future;
    return receiptPng.length;
  }

  @override
  Stream<Uint8List> openRead([int? start, int? end]) =>
      Stream.value(receiptPng);
}

final attach = find.widgetWithText(TextButton, 'Attach receipt');
final retry = find.widgetWithText(TextButton, 'Retry same upload');

/// Any notice or error the section announces, whatever its text.
final announcement = find.byWidgetPredicate(
  (widget) => widget is Semantics && widget.properties.liveRegion == true,
);

class Section {
  Section(this.tester);
  final WidgetTester tester;
  final session = Session();
  final receipts = AccountReceipts();
  Future<XFile?> Function() pick = () async => PickedFile();
  late final AuthenticationController auth;

  String? get account => auth.state.user?.id;

  /// Shows the section alone, signed in as A. Without a router it stays on
  /// screen through every change.
  Future<void> open() async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(session.auth),
          profileRepositoryProvider.overrideWithValue(session.profiles),
          receiptsRepositoryProvider.overrideWithValue(receipts),
          receiptPickerProvider.overrideWithValue(() => pick()),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ExpenseReceiptsSection(expenseId: 'expense'),
            ),
          ),
        ),
      ),
    );
    auth = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    ).read(authenticationControllerProvider);
    receipts.account = () => account;
    await tester.pumpAndSettle();
    expect(account, testUser.id);
    await reload();
  }

  Future<void> reload() async {
    await tester.tap(find.text('Refresh receipts'));
    await tester.pumpAndSettle();
  }

  /// Runs [change], or replaces the session of the same account when null,
  /// without pumping a frame, and checks that the session really moved.
  Future<void> change(SessionChange? change) async {
    final before = auth.authenticatedSession;
    expect(auth.isCurrentSession(before), isTrue);
    if (change == null) {
      session.auth.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.userUpdated,
          user: testUser,
        ),
      );
      await tester.idle();
    } else {
      await session.change(tester, change, frame: false);
    }
    expect(account, change == null ? testUser.id : finalAccount[change]);
    expect(auth.isCurrentSession(before), isFalse);
  }

  /// Activates [button] as a screen reader does, which needs no frame. A
  /// missing node or action is ignored silently, so both are checked.
  void activate(Finder button) {
    final node = tester.getSemantics(button);
    expect(node.attached, isTrue, reason: 'no semantics node to activate');
    expect(
      node.getSemanticsData().hasAction(SemanticsAction.tap),
      isTrue,
      reason: 'the node cannot be activated',
    );
    tester.binding.performSemanticsAction(
      SemanticsActionEvent(
        type: SemanticsAction.tap,
        viewId: tester.view.viewId,
        nodeId: node.id,
      ),
    );
  }

  /// Expects an idle section showing [images] images and no selection, then
  /// attaches one more in the current session. Signed out, nothing remains.
  Future<void> expectReady({required int images}) async {
    expect(tester.takeException(), isNull);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(retry, findsNothing);
    expect(find.textContaining('unknown'), findsNothing);
    final viewers = find.textContaining('View receipt');
    final pdf = find.textContaining('Open PDF receipt');
    if (account == null) {
      expect(viewers, findsNothing);
      expect(pdf, findsNothing);
      expect(attach, findsNothing);
      return;
    }
    expect(viewers, findsNWidgets(images));
    expect(pdf, account == otherUser.id ? findsOneWidget : findsNothing);
    pick = () async => PickedFile();
    receipts.uploads.clear();
    activate(attach);
    await tester.pumpAndSettle();
    expect(receipts.uploads, [startsWith('$account:')]);
    expect(viewers, findsNWidgets(images + 1));
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(tester.takeException(), isNull);
  }
}

String changeName(SessionChange? change) =>
    change?.name ?? 'a same-account session replacement';

/// Images listed for whoever is signed in after [change], when A has [ofA].
int imagesAfter(SessionChange? change, {required int ofA}) =>
    change == SessionChange.switchAccount ? 0 : ofA;

void main() {
  testWidgets('Attach in its own session uploads the picked file once', (
    tester,
  ) async {
    final section = Section(tester);
    await section.open();
    await section.expectReady(images: 1);
  });

  for (final change in [
    SessionChange.switchAccount,
    SessionChange.switchAndReturn,
  ]) {
    testWidgets('an upload finishing after ${change.name} leaves a newer '
        'upload busy', (tester) async {
      final section = Section(tester);
      await section.open();
      final old = section.receipts.holdUpload = Completer<void>();
      section.activate(attach);
      await tester.pump();
      await section.change(change);
      await tester.pumpAndSettle();
      final newer = section.receipts.holdUpload = Completer<void>();
      section.activate(attach);
      await tester.pump();
      expect(section.receipts.uploads, hasLength(2));
      void expectBusy() {
        expect(find.byType(LinearProgressIndicator), findsOneWidget);
        expect(tester.widget<TextButton>(retry).onPressed, isNull);
      }

      expectBusy();
      old.complete();
      await tester.idle();
      await tester.pump();
      expectBusy();

      newer.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(section.receipts.uploads, hasLength(2));
      await section.expectReady(
        images: change == SessionChange.switchAccount ? 1 : 3,
      );
    });

    testWidgets('an upload finishing after ${change.name} keeps the selection '
        'made since', (tester) async {
      final section = Section(tester);
      await section.open();
      final hold = section.receipts.holdUpload = Completer<void>();
      section.activate(attach);
      await tester.pump();
      await section.change(change);
      await tester.pumpAndSettle();
      section.receipts.fail = true;
      section.activate(attach);
      await tester.pumpAndSettle();
      final since = section.receipts.uploads.last;
      expect(retry, findsOneWidget);

      section.receipts.fail = false;
      hold.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(section.receipts.uploads, hasLength(2));
      section.activate(retry);
      await tester.pumpAndSettle();
      expect(section.receipts.uploads.last, since);
      expect(section.receipts.uploads, hasLength(3));
      expect(tester.takeException(), isNull);
    });
  }

  for (final change in [...SessionChange.values, null]) {
    final name = changeName(change);

    // The picker is another screen, so the page under it may or may not draw
    // again before the picker returns.
    for (final drawn in [false, true]) {
      testWidgets('$name with the picker open uploads nothing, '
          '${drawn ? 'after' : 'before'} a redraw', (tester) async {
        final section = Section(tester);
        await section.open();
        final picker = Completer<XFile?>();
        section.pick = () => picker.future;
        section.activate(attach);
        await tester.pump();
        expect(find.byType(LinearProgressIndicator), findsOneWidget);

        await section.change(change);
        if (drawn) {
          await tester.pump();
          await tester.pump();
        }
        final file = PickedFile();
        picker.complete(file);
        await tester.idle();
        await tester.pumpAndSettle();
        expect(section.receipts.uploads, isEmpty);
        expect(file.reads, 0, reason: 'the old selection was read');
        expect(announcement, findsNothing);
        await section.expectReady(images: imagesAfter(change, ofA: 1));
      });
    }

    testWidgets('$name while the picked file is read uploads nothing', (
      tester,
    ) async {
      final section = Section(tester);
      await section.open();
      final hold = Completer<void>();
      final file = PickedFile(hold: hold);
      section.pick = () async => file;
      section.activate(attach);
      await tester.pump();
      expect(file.reads, 1);

      await section.change(change);
      hold.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(section.receipts.uploads, isEmpty);
      expect(announcement, findsNothing);
      await section.expectReady(images: imagesAfter(change, ofA: 1));
    });

    testWidgets('Attach activated before the next frame after $name opens no '
        'picker', (tester) async {
      final section = Section(tester);
      await section.open();
      var opened = 0;
      section.pick = () async {
        opened++;
        return PickedFile();
      };
      await section.change(change);
      section.activate(attach);
      await tester.idle();
      expect(opened, 0);
      await tester.pumpAndSettle();
      expect(section.receipts.uploads, isEmpty);
      await section.expectReady(images: imagesAfter(change, ofA: 1));
    });

    testWidgets('Retry activated before the next frame after $name sends '
        'nothing', (tester) async {
      final section = Section(tester);
      await section.open();
      section.receipts.fail = true;
      section.activate(attach);
      await tester.pumpAndSettle();
      final first = section.receipts.uploads.single;
      section.receipts.fail = false;

      await section.change(change);
      section.activate(retry);
      await tester.idle();
      expect(section.receipts.uploads, [first]);
      await tester.pumpAndSettle();
      if (change == null) {
        // The same account keeps its uncertain upload and its original ID.
        section.activate(retry);
        await tester.pumpAndSettle();
        expect(section.receipts.uploads, [first, first]);
      }
      await section.expectReady(
        images: imagesAfter(change, ofA: change == null ? 2 : 1),
      );
    });

    testWidgets('$name while the upload is sent leaves the section usable', (
      tester,
    ) async {
      final section = Section(tester);
      await section.open();
      final hold = section.receipts.holdUpload = Completer<void>();
      section.activate(attach);
      await tester.pump();
      expect(section.receipts.uploads, [startsWith('${testUser.id}:')]);

      await section.change(change);
      hold.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(section.receipts.uploads, hasLength(1));
      // The list loaded on the way back predates the upload. Otherwise the
      // section must already be right without help.
      if (change == SessionChange.switchAndReturn) await section.reload();
      await section.expectReady(images: imagesAfter(change, ofA: 2));
    });

    testWidgets('$name while an upload that fails is sent offers the retry '
        'only in a session that kept the account', (tester) async {
      final section = Section(tester);
      await section.open();
      final hold = section.receipts.holdUpload = Completer<void>();
      section.receipts.fail = true;
      section.activate(attach);
      await tester.pump();
      final first = section.receipts.uploads.single;

      await section.change(change);
      hold.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      section.receipts.fail = false;
      if (change == null) {
        expect(
          find.textContaining('Upload outcome is unknown'),
          findsOneWidget,
        );
        expect(announcement, findsOneWidget);
        section.activate(retry);
        await tester.pumpAndSettle();
        expect(section.receipts.uploads, [first, first]);
      }
      await section.expectReady(
        images: imagesAfter(change, ofA: change == null ? 2 : 1),
      );
    });

    testWidgets('$name during the reload after an upload leaves the section '
        'usable', (tester) async {
      final section = Section(tester);
      await section.open();
      final hold = section.receipts.holdLoad = Completer<void>();
      section.activate(attach);
      await tester.pump();
      expect(section.receipts.uploads, hasLength(1));
      expect(find.byType(LinearProgressIndicator), findsOneWidget);

      await section.change(change);
      hold.complete();
      await tester.idle();
      await tester.pumpAndSettle();
      expect(section.receipts.uploads, hasLength(1));
      await section.expectReady(images: imagesAfter(change, ofA: 2));
    });
  }
}
