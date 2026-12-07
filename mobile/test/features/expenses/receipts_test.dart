import 'dart:async';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/data/receipts_repository.dart';
import 'package:oweloop/features/expenses/presentation/expense_receipts_section.dart';
import 'package:share_plus/share_plus.dart' show ShareResultStatus;
import 'package:supabase_flutter/supabase_flutter.dart' show FunctionException;
import '../../fakes/authentication_fakes.dart';
import '../../fakes/receipts_fakes.dart';
import '../../fakes/session_fakes.dart';

final png = receiptPng;
XFile file() => XFile.fromData(png, path: 'receipt.png', mimeType: 'image/png');

void main() {
  test(
    'bounded file selection verifies extension/content and never creates a financial ID',
    () async {
      final upload = await ReceiptUpload.read(file());
      expect(upload.mime, 'image/png');
      expect(upload.bytes, png);
      await expectLater(
        ReceiptUpload.read(XFile.fromData(png, path: 'receipt.svg')),
        throwsFormatException,
      );
      await expectLater(
        ReceiptUpload.read(
          XFile.fromData(Uint8List(maxReceiptBytes + 1), path: 'receipt.png'),
        ),
        throwsFormatException,
      );
      await expectLater(
        ReceiptUpload.read(
          XFile.fromData(Uint8List.fromList([1, 2, 3]), path: 'receipt.png'),
        ),
        throwsFormatException,
      );
    },
  );
  Future<AuthenticationController> open(
    WidgetTester tester,
    ReceiptFake repo,
    Future<XFile?> Function() picker,
  ) async {
    final auth = AuthenticationController(
      authRepository: FakeAuthRepository(restoredUser: testUser),
      profileRepository: FakeProfileRepository(
        currentProfile: completedTestProfile,
      ),
    );
    await auth.initialize();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authenticationControllerProvider.overrideWith((ref) => auth),
          receiptsRepositoryProvider.overrideWithValue(repo),
          receiptPickerProvider.overrideWithValue(picker),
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
    await tester.pumpAndSettle();
    return auth;
  }

  testWidgets('picker cancellation makes no upload', (tester) async {
    final repo = ReceiptFake();
    await open(tester, repo, () async => null);
    await tester.tap(find.text('Attach receipt'));
    await tester.pumpAndSettle();
    expect(repo.ids, isEmpty);
    expect(find.text('No receipts attached.'), findsOneWidget);
  });
  testWidgets(
    'uncertain upload explicitly retries the same selected identity',
    (tester) async {
      final repo = ReceiptFake()..fail = true;
      await open(tester, repo, () async => file());
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Upload outcome is unknown'), findsOneWidget);
      repo.fail = false;
      await tester.tap(find.text('Retry same upload'));
      await tester.pumpAndSettle();
      expect(repo.ids, hasLength(2));
      expect(repo.ids.toSet(), hasLength(1));
      expect(find.text('View receipt 1'), findsOneWidget);
    },
  );
  group('a gateway rejection', () {
    const rejected =
        'This file can\'t be attached. Choose a PNG, JPEG, WebP or PDF up to 4 MiB.';
    const unknown =
        'Upload outcome is unknown. Refresh or retry the same selected file. No expense was posted.';
    bool enabled(WidgetTester tester, String label) =>
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, label))
            .onPressed !=
        null;
    testWidgets('of a first attempt drops the selection without blocking', (
      tester,
    ) async {
      final repo = ReceiptFake()
        ..ready = true
        ..uploadError = const ReceiptRejectedException();
      await open(tester, repo, () async => file());
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(find.text(rejected), findsOneWidget);
      expect(find.text('Retry same upload'), findsNothing);
      expect(repo.ids, hasLength(1));
      // Nothing was reserved, so no refresh is needed before the next action.
      expect(enabled(tester, 'Attach receipt'), isTrue);
      expect(enabled(tester, 'View receipt 1'), isTrue);
      expect(enabled(tester, 'Delete receipt 1'), isTrue);
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(repo.ids, hasLength(2));
      expect(repo.ids.toSet(), hasLength(2), reason: 'a new selection ID');
      expect(find.text(rejected), findsNothing);
    });
    testWidgets('of a retry keeps the earlier uncertainty', (tester) async {
      final repo = ReceiptFake()..fail = true;
      await open(tester, repo, () async => file());
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(find.text(unknown), findsOneWidget);
      repo.uploadError = const ReceiptRejectedException();
      await tester.tap(find.text('Retry same upload'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'This file can\'t be attached. An earlier attempt may still have been stored; refresh to check.',
        ),
        findsOneWidget,
      );
      expect(find.text('Retry same upload'), findsOneWidget);
      expect(find.text('Attach receipt'), findsNothing);
      expect(repo.ids.toSet(), hasLength(1));
    });
    testWidgets('of a local file is a notice before any upload', (
      tester,
    ) async {
      final repo = ReceiptFake()..ready = true;
      await open(
        tester,
        repo,
        () async => XFile.fromData(png, path: 'receipt.svg'),
      );
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(repo.ids, isEmpty);
      expect(
        find.text('Choose a PNG, JPEG, WebP or PDF up to 4 MiB.'),
        findsOneWidget,
      );
      expect(find.text('Retry same upload'), findsNothing);
      expect(enabled(tester, 'Attach receipt'), isTrue);
      expect(enabled(tester, 'View receipt 1'), isTrue);
    });
    testWidgets('an unreadable reply to an upload stays an unknown outcome', (
      tester,
    ) async {
      // functions_client rethrows FormatException for an unparsable 2xx body.
      final repo = ReceiptFake()
        ..uploadError = const FormatException('Unexpected character');
      await open(tester, repo, () async => file());
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(find.text(unknown), findsOneWidget);
      expect(find.text('Unexpected character'), findsNothing);
      expect(find.text('Attach receipt'), findsNothing);
      await tester.tap(find.text('Retry same upload'));
      await tester.pumpAndSettle();
      expect(repo.ids, hasLength(2));
      expect(repo.ids.toSet(), hasLength(1), reason: 'same ID resent');
      expect(find.text('View receipt 1'), findsOneWidget);
    });
    testWidgets('without the marker stays an unknown outcome', (tester) async {
      final repo = ReceiptFake()
        ..uploadError = const FunctionException(
          status: 400,
          details: {'error': 'Bad request'},
        );
      await open(tester, repo, () async => file());
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(find.text(unknown), findsOneWidget);
      expect(find.text('Retry same upload'), findsOneWidget);
      expect(find.text('Attach receipt'), findsNothing);
    });
  });
  testWidgets(
    'account change while picker is open discards selected bytes without sending',
    (tester) async {
      final picker = Completer<XFile?>();
      final repo = ReceiptFake();
      final auth = await open(tester, repo, () => picker.future);
      await tester.tap(find.text('Attach receipt'));
      await tester.pump();
      await auth.signOut();
      await tester.pumpAndSettle();
      picker.complete(file());
      await tester.pumpAndSettle();
      expect(repo.ids, isEmpty);
      expect(find.text('Attach receipt'), findsNothing);
    },
  );
  testWidgets('delete is confirmed and large receipt text fits a small phone', (
    tester,
  ) async {
    final repo = ReceiptFake()..ready = true;
    await open(tester, repo, () async => null);
    tester.view.physicalSize = const Size(375, 667);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final action = find.text('Delete receipt 1');
    await tester.ensureVisible(action);
    await tester.tap(action);
    await tester.pumpAndSettle();
    expect(repo.deleted, 0);
    await tester.tap(find.widgetWithText(FilledButton, 'Delete receipt'));
    await tester.pumpAndSettle();
    expect(repo.deleted, 1);
  });
  testWidgets(
    'a receipt download completing after sign-out cannot show private pixels',
    (tester) async {
      final repo = ReceiptFake()
        ..ready = true
        ..downloading = Completer<Uint8List>();
      final auth = await open(tester, repo, () async => null);
      await tester.tap(find.text('View receipt 1'));
      await tester.pump();
      await auth.signOut();
      await tester.pumpAndSettle();
      repo.downloading!.complete(png);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNothing);
      expect(find.text('Close receipt image'), findsNothing);
    },
  );
  Future<Session> openWithSession(
    WidgetTester tester,
    ReceiptFake repo, {
    Future<XFile?> Function()? picker,
    ExportSharing? sharing,
  }) async {
    final session = Session();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(session.auth),
          profileRepositoryProvider.overrideWithValue(session.profiles),
          receiptsRepositoryProvider.overrideWithValue(repo),
          receiptPickerProvider.overrideWithValue(picker ?? () async => null),
          if (sharing != null) exportSharingProvider.overrideWithValue(sharing),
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
    await tester.pumpAndSettle();
    return session;
  }

  // The opener was drawn for A. The tap lands after the change but before the
  // redraw, when a fresh read of the account would already give B (or A
  // again, in a new session).
  group('an opener tapped after a session change, before the redraw', () {
    for (final change in SessionChange.values) {
      for (final label in [
        'Attach receipt',
        'View receipt 1',
        'Delete receipt 1',
      ]) {
        testWidgets('$label does nothing after ${change.name}', (tester) async {
          var picks = 0;
          final repo = ReceiptFake()..ready = true;
          final session = await openWithSession(
            tester,
            repo,
            picker: () async {
              picks++;
              return file();
            },
          );
          final opener = find.widgetWithText(TextButton, label);
          expect(tester.widget<TextButton>(opener).onPressed, isNotNull);
          await session.change(tester, change, frame: false);
          expect(opener, findsOneWidget, reason: 'still drawn for A');
          await tester.tap(opener);
          await tester.pumpAndSettle();
          expect(picks, 0);
          expect(repo.ids, isEmpty);
          expect(repo.downloads, 0);
          expect(find.byType(Image), findsNothing);
          expect(find.text('Delete this receipt?'), findsNothing);
          expect(repo.deleted, 0);
          expect(tester.takeException(), isNull);
        });
      }
    }
  });

  // A new session for the same account: the user ID never changes, so only
  // the session token tells the old PDF handoff apart from the new one.
  group('a PDF opened before a same-account session reload', () {
    const opened =
        'Receipt could not be opened. Refresh to check current access.';
    void reload(Session session) => session.auth.emit(
      AuthSessionEvent(type: AuthSessionEventType.signedIn, user: testUser),
    );
    testWidgets('is not handed off when its download completes after', (
      tester,
    ) async {
      final repo = ReceiptFake(mimes: ['application/pdf'])
        ..ready = true
        ..downloading = Completer<Uint8List>();
      final sharing = ShareFake();
      final session = await openWithSession(tester, repo, sharing: sharing);
      await tester.tap(find.text('Open PDF receipt 1'));
      await tester.pump();
      reload(session);
      // The progress bar animates while the request is open.
      await tester.idle();
      await tester.pump();
      repo.downloading!.complete(receiptPdf);
      await tester.pumpAndSettle();
      expect(repo.downloads, 1);
      expect(sharing.calls, isEmpty);
      expect(find.text(opened), findsNothing);
      expect(find.textContaining('PDF handed'), findsNothing);
      expect(find.text('Open PDF receipt 1'), findsOneWidget);
    });
    for (final fail in [false, true]) {
      testWidgets('becomes stale while the share sheet is open (fail=$fail)', (
        tester,
      ) async {
        final repo = ReceiptFake(mimes: ['application/pdf'])..ready = true;
        final sharing = ShareFake()..pending = Completer<ShareResultStatus>();
        final session = await openWithSession(tester, repo, sharing: sharing);
        await tester.tap(find.text('Open PDF receipt 1'));
        await tester.pump();
        await tester.pump();
        final isCurrent = sharing.calls.single.isCurrent!;
        expect(isCurrent(), isTrue);
        reload(session);
        await tester.idle();
        await tester.pump();
        expect(isCurrent(), isFalse);
        if (fail) {
          sharing.pending!.completeError(StateError('handoff failed'));
        } else {
          sharing.pending!.complete(ShareResultStatus.success);
        }
        await tester.pumpAndSettle();
        expect(find.textContaining('PDF handed'), findsNothing);
        expect(find.text(opened), findsNothing);
      });
    }
  });

  group('delete confirmation is bound to the session that opened it', () {
    for (final change in SessionChange.values) {
      testWidgets('${change.name} closes the dialog and deletes nothing', (
        tester,
      ) async {
        final repo = ReceiptFake()..ready = true;
        final session = await openWithSession(tester, repo);
        await tester.tap(find.text('Delete receipt 1'));
        await tester.pumpAndSettle();
        expect(find.text('Delete this receipt?'), findsOneWidget);
        await session.change(tester, change);
        expect(find.text('Delete this receipt?'), findsNothing);
        expect(repo.deleted, 0);
        if (change != SessionChange.signOut) {
          // The new session reloads and may start its own deletion.
          await tester.tap(find.text('Delete receipt 1'));
          await tester.pumpAndSettle();
          await tester.tap(find.widgetWithText(FilledButton, 'Delete receipt'));
          await tester.pumpAndSettle();
          expect(repo.deleted, 1);
        }
      });
    }

    testWidgets('a confirm tap delivered after a switch deletes nothing', (
      tester,
    ) async {
      final repo = ReceiptFake()..ready = true;
      final session = await openWithSession(tester, repo);
      await tester.tap(find.text('Delete receipt 1'));
      await tester.pumpAndSettle();
      await session.change(tester, SessionChange.switchAccount, frame: false);
      await tester.tap(
        find.widgetWithText(FilledButton, 'Delete receipt'),
        warnIfMissed: false,
      );
      await tester.pumpAndSettle();
      expect(repo.deleted, 0);
      expect(find.text('Delete this receipt?'), findsNothing);
    });
  });
}
