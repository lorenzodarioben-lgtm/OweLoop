import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/presentation/authenticated_dialog.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/presentation/session_bound_dialog.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_fakes.dart';

/// A page pushed above a home route, which opens one authenticated dialog
/// whose actions pop through [popDialog].
class _Harness {
  final session = Session();
  final results = <bool?>[];
  late BuildContext dialogContext;
  late ProviderContainer container;

  /// Runs in the opener's turn, right after the dialog is requested.
  void Function()? afterAsk;

  /// Builder runs of the bound dialog.
  int builds = 0;

  String? get account =>
      container.read(authenticationControllerProvider).state.user?.id;

  Future<void> open(WidgetTester tester, {bool ask = true}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(session.auth),
          profileRepositoryProvider.overrideWithValue(session.profiles),
        ],
        child: MaterialApp(
          home: Consumer(
            builder: (context, ref, _) {
              // Keeps the auth controller alive and initialized, as the app
              // router does.
              ref.watch(authenticationControllerProvider);
              return TextButton(
                onPressed: () => Navigator.of(
                  context,
                ).push(MaterialPageRoute<void>(builder: (_) => _Page(this))),
                child: const Text('Open page'),
              );
            },
          ),
        ),
      ),
    );
    container = ProviderScope.containerOf(
      tester.element(find.byType(MaterialApp)),
      listen: false,
    );
    await tester.pumpAndSettle();
    expect(account, testUser.id);
    await tester.tap(find.text('Open page'));
    await tester.pumpAndSettle();
    if (!ask) return;
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(find.text('Bound dialog'), findsOneWidget);
  }
}

class _Page extends ConsumerWidget {
  const _Page(this.harness);
  final _Harness harness;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Column(
      children: [
        const Text('Page under dialog'),
        TextButton(
          onPressed: () async {
            final result = showAuthenticatedDialog<bool>(
              context: context,
              auth: ref.read(authenticationControllerProvider),
              builder: (dialogContext) {
                harness.builds++;
                harness.dialogContext = dialogContext;
                return const AlertDialog(title: Text('Bound dialog'));
              },
            );
            harness.afterAsk?.call();
            harness.results.add(await result);
          },
          child: const Text('Ask'),
        ),
      ],
    ),
  );
}

void main() {
  // Control: with no session change the chosen result is returned.
  testWidgets('a bound dialog returns the result chosen in its session', (
    tester,
  ) async {
    final harness = _Harness();
    await harness.open(tester);
    popDialog(harness.dialogContext, true);
    await tester.pumpAndSettle();
    expect(harness.results, [true]);
    expect(find.text('Page under dialog'), findsOneWidget);
  });

  final finalAccount = {
    SessionChange.signOut: null,
    SessionChange.switchAccount: otherUser.id,
    SessionChange.switchAndReturn: testUser.id,
  };
  for (final change in SessionChange.values) {
    // The result is chosen in the same turn the session change is queued, so
    // the dialog route pops with `true` before the change removes it. Only the
    // result guard can turn that `true` into null.
    testWidgets('a result chosen as the session changes is null after '
        '${change.name}', (tester) async {
      final harness = _Harness();
      await harness.open(tester);
      harness.session.emitNow(change);
      popDialog(harness.dialogContext, true);
      await tester.idle();
      expect(harness.account, finalAccount[change]);
      expect(harness.results, [null]);
      await tester.pumpAndSettle();
      expect(find.text('Bound dialog'), findsNothing);
      expect(find.text('Page under dialog'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // The session changes after the dialog is requested but before any frame
    // has built it, so no dialog context exists yet when the change lands.
    testWidgets('a dialog requested as ${change.name} lands never shows', (
      tester,
    ) async {
      final harness = _Harness();
      await harness.open(tester, ask: false);
      harness.afterAsk = () => harness.session.emitNow(change);
      await tester.tap(find.text('Ask'));
      await tester.idle();
      expect(harness.account, finalAccount[change]);
      await tester.pump();
      expect(find.text('Bound dialog'), findsNothing);
      await tester.pumpAndSettle();
      expect(find.text('Bound dialog'), findsNothing);
      expect(harness.builds, 0);
      expect(harness.results, [null]);
      expect(find.text('Page under dialog'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    // The change has removed the dialog route, but no frame has run, so its
    // context is still mounted. A late confirm must not pop the page beneath.
    testWidgets('a confirm after ${change.name} removed the dialog leaves the '
        'page beneath it', (tester) async {
      final harness = _Harness();
      await harness.open(tester);
      harness.session.emitNow(change);
      await tester.idle();
      expect(harness.account, finalAccount[change]);
      expect(harness.dialogContext.mounted, isTrue);
      popDialog(harness.dialogContext, true);
      await tester.pumpAndSettle();
      expect(harness.results, [null]);
      expect(find.text('Bound dialog'), findsNothing);
      expect(find.text('Page under dialog'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
