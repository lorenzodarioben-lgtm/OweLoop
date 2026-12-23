import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/financial_operations_providers.dart';
import 'package:oweloop/core/operations/pending_financial_operations.dart';
import 'package:oweloop/core/operations/pending_operations_screen.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/session_fakes.dart';

class ScreenStore implements FinancialOperationStore {
  List<PendingFinancialOperation> records = [
    PendingFinancialOperation(
      id: '11111111-1111-4111-8111-111111111111',
      accountId: 'owner',
      type: 'expense',
      groupId: 'group',
      payload: {'p_description': 'Interrupted shared dinner'},
      status: FinancialOperationStatus.unknown,
      createdAt: DateTime.utc(2026),
    ),
  ];
  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async =>
      List.of(records);
  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {
    records = List.of(operations);
  }
}

/// A store whose saved list cannot be read, as an undecryptable record on
/// Android with resetOnError off; [readable] turns it into an empty store.
class UnreadableStore implements FinancialOperationStore {
  bool readable = false;
  @override
  Future<List<PendingFinancialOperation>> read(String accountId) async {
    if (readable) return [];
    throw PlatformException(
      code: 'Exception encountered',
      message: 'Decryption failed',
    );
  }

  @override
  Future<void> write(
    String accountId,
    List<PendingFinancialOperation> operations,
  ) async {}
}

class ScreenTransport implements FinancialOperationTransport {
  int lookups = 0;
  @override
  Future<Map<String, dynamic>?> lookup(String operationId) async {
    lookups++;
    return {
      'operation_type': 'expense',
      'group_id': 'group',
      'expense_id': 'expense',
    };
  }

  @override
  bool isDefinitiveRejection(Object error) => false;
  @override
  Future<Map<String, dynamic>> submit(
    String type,
    Map<String, dynamic> payload,
    String operationId,
  ) async => {'id': 'expense'};
}

/// The screen for a signed-in user, over [service].
Widget signedInScreen(PendingFinancialOperations service) {
  final session = Session();
  return ProviderScope(
    overrides: [
      authRepositoryProvider.overrideWithValue(session.auth),
      profileRepositoryProvider.overrideWithValue(session.profiles),
      pendingFinancialOperationsProvider.overrideWithValue(service),
    ],
    child: const MaterialApp(home: PendingOperationsScreen()),
  );
}

void main() {
  testWidgets(
    'phone-sized recovery remains readable and checks authoritative status',
    (tester) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final transport = ScreenTransport();
      final service = PendingFinancialOperations(
        store: ScreenStore(),
        transport: transport,
        currentAccountId: () => 'owner',
      );
      await tester.pumpWidget(signedInScreen(service));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final action = find.text('Check status');
      await tester.ensureVisible(action);
      await tester.pumpAndSettle();
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(transport.lookups, 1);
      expect(find.textContaining('server confirmed'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  // P1: an unreadable saved list may hold an unresolved request, so the
  // screen must not tell the user there is none.
  testWidgets('a saved list that cannot be read is not shown as empty; a '
      'refresh that reads it shows the empty state', (tester) async {
    final store = UnreadableStore();
    final service = PendingFinancialOperations(
      store: store,
      transport: ScreenTransport(),
      currentAccountId: () => 'owner',
    );
    await tester.pumpWidget(signedInScreen(service));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('Saved submissions could not be loaded'),
      findsOneWidget,
    );
    expect(find.text('No saved submissions for this account.'), findsNothing);

    // Control: the empty text still appears once a load succeeds.
    store.readable = true;
    await tester.tap(find.byTooltip('Refresh saved submissions'));
    await tester.pumpAndSettle();
    expect(find.text('No saved submissions for this account.'), findsOneWidget);
    expect(find.textContaining('could not be loaded'), findsNothing);
  });
}
