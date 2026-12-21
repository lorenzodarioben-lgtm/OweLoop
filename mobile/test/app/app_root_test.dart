import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/app_root.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_notice.dart';

import '../fakes/account_delete_fakes.dart';
import '../fakes/deleted_account_cleanup_fakes.dart';
import '../fakes/dialog_session_fakes.dart';
import '../fakes/expense_drafts_fakes.dart';

void main() {
  testWidgets('the root shows the deleted-account notice over the app', (
    tester,
  ) async {
    final log = CallLog();
    final preferences = RecordingDevicePreferences(log)
      ..deleteError = StateError('storage unavailable');
    final container = createAppContainer(
      overrides: [
        deletedAccountCleanupProvider.overrideWithValue(
          DeletedAccountCleanup(
            records: MemoryDeletedAccountCleanupStore(),
            operations: RecordingOperationStore(log),
            drafts: MemoryExpenseDraftStore(),
            exports: RecordingExportSharing(log),
            preferences: preferences,
          ),
        ),
      ],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      appRoot(
        container: container,
        app: const MaterialApp(home: Text('Home')),
      ),
    );
    await container
        .read(deletedAccountCleanupNoticeProvider)
        .cleanUp('account-a', recorded: false);
    await tester.pump();

    expect(find.text('Home'), findsOneWidget);
    expect(find.text(deletedAccountCleanupNoticeText), findsOneWidget);
  });

  // main.dart needs a .env asset and Supabase, so it is not run here; this
  // checks that it runs the root above rather than building its own.
  test('main runs the app through appRoot', () {
    final source = File('lib/main.dart').readAsStringSync();
    expect(
      RegExp(
        r'runApp\(\s*appRoot\(\s*container:\s*createAppContainer\(\)\s*\)',
      ).allMatches(source),
      hasLength(1),
    );
    expect(source, isNot(contains('DeletedAccountCleanupNoticeHost')));
    expect(source, isNot(contains('UncontrolledProviderScope')));
  });
}
