import 'dart:async';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/data/receipts_repository.dart';
import 'package:oweloop/features/expenses/presentation/expense_receipts_section.dart';
import '../../fakes/receipts_fakes.dart';
import '../../fakes/session_fakes.dart';

const unreadable =
    'The selected file couldn\'t be read. Nothing was uploaded; choose the file again.';
const unknown =
    'Upload outcome is unknown. Refresh or retry the same selected file. No expense was posted.';

XFile readable() =>
    XFile.fromData(receiptPng, path: 'receipt.png', mimeType: 'image/png');

bool enabled(WidgetTester tester, String label) =>
    tester
        .widget<TextButton>(find.widgetWithText(TextButton, label))
        .onPressed !=
    null;

/// Shows the section as A, with each pick answered by [picks] in turn.
Future<Session> open(
  WidgetTester tester,
  ReceiptFake repo,
  List<Future<XFile?> Function()> picks,
) async {
  final session = Session();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(session.auth),
        profileRepositoryProvider.overrideWithValue(session.profiles),
        receiptsRepositoryProvider.overrideWithValue(repo),
        receiptPickerProvider.overrideWithValue(() => picks.removeAt(0)()),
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

void main() {
  // Nothing reaches the network before the upload call, so a failure there
  // is local: a notice, no kept selection, and Attach stays usable.
  final failures = <String, Future<XFile?> Function()>{
    'the picker fails': () async =>
        throw PlatformException(code: 'picker', message: 'picker failed'),
    'the picker throws synchronously': () =>
        throw StateError('picker unavailable'),
    'the size check fails': () async => UnreadableReceiptFile(atLength: true),
    'the read fails part way': () async => UnreadableReceiptFile(),
  };
  for (final MapEntry(key: how, value: pick) in failures.entries) {
    testWidgets('when $how, a local notice and nothing uploaded', (
      tester,
    ) async {
      final repo = ReceiptFake()..ready = true;
      await open(tester, repo, [pick, () async => readable()]);
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(repo.ids, isEmpty);
      expect(find.text(unreadable), findsOneWidget);
      expect(find.text(unknown), findsNothing);
      expect(find.text('Retry same upload'), findsNothing);
      expect(find.text('Discard local selection'), findsNothing);
      expect(enabled(tester, 'Attach receipt'), isTrue);
      expect(enabled(tester, 'View receipt 1'), isTrue);
      expect(enabled(tester, 'Delete receipt 1'), isTrue);
      // Choosing again uploads a fresh selection and clears the notice.
      await tester.tap(find.text('Attach receipt'));
      await tester.pumpAndSettle();
      expect(repo.ids, hasLength(1));
      expect(find.text(unreadable), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('a failure from the upload call itself stays unknown', (
    tester,
  ) async {
    final repo = ReceiptFake()..uploadError = StateError('response lost');
    await open(tester, repo, [() async => readable()]);
    await tester.tap(find.text('Attach receipt'));
    await tester.pumpAndSettle();
    expect(find.text(unknown), findsOneWidget);
    expect(find.text(unreadable), findsNothing);
    expect(find.text('Retry same upload'), findsOneWidget);
    expect(find.text('Attach receipt'), findsNothing);
    await tester.tap(find.text('Retry same upload'));
    await tester.pumpAndSettle();
    expect(repo.ids, hasLength(2));
    expect(repo.ids.toSet(), hasLength(1), reason: 'same ID resent');
  });

  // A pick that fails after the session changed shows nothing to the next
  // session and sends nothing.
  for (final change in SessionChange.values) {
    testWidgets('a picker failing after ${change.name} shows nothing', (
      tester,
    ) async {
      final picker = Completer<XFile?>();
      final repo = ReceiptFake()..ready = true;
      final session = await open(tester, repo, [() => picker.future]);
      await tester.tap(find.text('Attach receipt'));
      await tester.pump();
      await session.change(tester, change);
      picker.completeError(PlatformException(code: 'picker'));
      await tester.pumpAndSettle();
      expect(repo.ids, isEmpty);
      expect(find.text(unreadable), findsNothing);
      expect(find.text(unknown), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
