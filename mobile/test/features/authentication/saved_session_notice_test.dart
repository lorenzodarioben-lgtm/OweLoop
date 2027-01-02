import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/app_bootstrap.dart';
import 'package:oweloop/features/authentication/data/auth_repository.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/groups/state/groups_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/groups_fakes.dart';

void main() {
  final notice = find.text(
    'You are signed out, but the saved sign-in could not be removed from this '
    'device. The account may be signed in again the next time OweLoop starts.',
  );
  final remove = find.widgetWithText(OutlinedButton, 'Remove saved sign-in');

  Future<FakeAuthRepository> signOutOf(
    WidgetTester tester, {
    required bool removalFails,
    Completer<void>? signOutGate,
  }) async {
    final auth = FakeAuthRepository(restoredUser: testUser)
      ..signOutGate = signOutGate;
    if (removalFails) {
      auth.savedSessionError = const SavedSessionNotClearedException();
    }
    addTearDown(auth.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(auth),
          profileRepositoryProvider.overrideWithValue(
            FakeProfileRepository(currentProfile: completedTestProfile),
          ),
          groupsRepositoryProvider.overrideWithValue(FakeGroupsRepository()),
        ],
        child: const OweLoopBootstrap(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out'));
    await tester.pumpAndSettle();
    expect(find.text('Welcome back'), findsOneWidget);
    return auth;
  }

  testWidgets('CONTROL: a sign-out that works shows no notice', (tester) async {
    await signOutOf(tester, removalFails: false);

    expect(notice, findsNothing);
    expect(remove, findsNothing);
  });

  testWidgets('a sign-out the device storage holds up leaves the signed-in '
      'pages at once', (tester) async {
    final gate = Completer<void>();
    await signOutOf(tester, removalFails: false, signOutGate: gate);

    expect(find.text('Hi, Taylor'), findsNothing);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('Welcome back'), findsOneWidget);
  });

  testWidgets('the notice stays until the saved sign-in is removed', (
    tester,
  ) async {
    final auth = await signOutOf(tester, removalFails: true);
    expect(notice, findsOneWidget);

    final clears = auth.savedSessionClears;
    await tester.tap(remove);
    await tester.pumpAndSettle();
    expect(auth.savedSessionClears, clears + 1);
    expect(notice, findsOneWidget);

    auth.savedSessionError = null;
    final gate = auth.clearSavedSessionGate = Completer<void>();
    await tester.tap(remove);
    await tester.tap(remove);
    await tester.pump();
    expect(auth.savedSessionClears, clears + 2);
    expect(tester.widget<OutlinedButton>(remove).onPressed, isNull);
    gate.complete();
    await tester.pumpAndSettle();
    expect(notice, findsNothing);
    expect(remove, findsNothing);
  });

  testWidgets('a failed sign-in does not hide the notice', (tester) async {
    final auth = await signOutOf(tester, removalFails: true);
    auth.signInError = Exception('Invalid login credentials');

    await tester.enterText(find.byType(TextFormField).first, 'a@example.test');
    await tester.enterText(find.byType(TextFormField).last, 'long-enough');
    await tester.ensureVisible(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.tap(find.widgetWithText(FilledButton, 'Sign in'));
    await tester.pumpAndSettle();

    expect(
      find.text('Check your email address and password, then try again.'),
      findsOneWidget,
    );
    expect(notice, findsOneWidget);
  });
}
