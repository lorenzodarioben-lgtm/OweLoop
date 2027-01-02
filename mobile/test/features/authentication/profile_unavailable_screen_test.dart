import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/app_bootstrap.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/presentation/profile_unavailable_screen.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/groups/state/groups_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/groups_fakes.dart';

// What PostgREST over package:http raises for an offline select.
final _offline = Exception(
  'ClientException with SocketException: Failed host lookup',
);

void main() {
  Future<FakeAuthRepository> pumpApp(
    WidgetTester tester,
    FakeProfileRepository profiles,
  ) async {
    final auth = FakeAuthRepository(restoredUser: testUser);
    addTearDown(auth.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authRepositoryProvider.overrideWithValue(auth),
          profileRepositoryProvider.overrideWithValue(profiles),
          groupsRepositoryProvider.overrideWithValue(FakeGroupsRepository()),
        ],
        child: const OweLoopBootstrap(),
      ),
    );
    await tester.pumpAndSettle();
    return auth;
  }

  final tryAgain = find.widgetWithText(FilledButton, 'Try again');
  final signOut = find.widgetWithText(OutlinedButton, 'Sign out');

  testWidgets('CONTROL: an incomplete profile shows display-name setup', (
    tester,
  ) async {
    await pumpApp(
      tester,
      FakeProfileRepository(currentProfile: incompleteTestProfile),
    );

    expect(find.text('Choose your display name'), findsOneWidget);
    expect(tryAgain, findsNothing);
  });

  testWidgets('an offline profile load never shows display-name setup and '
      'offers retry and sign-out', (tester) async {
    await pumpApp(tester, FakeProfileRepository()..loadError = _offline);

    expect(find.text('Choose your display name'), findsNothing);
    expect(find.text('We could not load your profile'), findsOneWidget);
    expect(
      find.text(
        'We could not reach OweLoop. Check your connection and try again.',
      ),
      findsOneWidget,
    );
    expect(tryAgain, findsOneWidget);
    expect(signOut, findsOneWidget);
  });

  testWidgets('Try again opens the group home once the profile loads', (
    tester,
  ) async {
    final profiles = FakeProfileRepository()..loadError = _offline;
    await pumpApp(tester, profiles);
    profiles
      ..loadError = null
      ..currentProfile = completedTestProfile;

    await tester.tap(tryAgain);
    await tester.pumpAndSettle();

    expect(find.text('Hi, Taylor'), findsOneWidget);
    expect(find.text('Choose your display name'), findsNothing);
  });

  testWidgets('Try again while the load still fails stays on the screen', (
    tester,
  ) async {
    await pumpApp(tester, FakeProfileRepository()..loadError = _offline);

    await tester.tap(tryAgain);
    await tester.pumpAndSettle();

    expect(find.text('We could not load your profile'), findsOneWidget);
    expect(find.text('Choose your display name'), findsNothing);
  });

  testWidgets('Sign out ends the session and shows sign-in', (tester) async {
    final auth = await pumpApp(
      tester,
      FakeProfileRepository()..loadError = _offline,
    );

    await tester.tap(signOut);
    await tester.pumpAndSettle();

    expect(auth.didSignOut, isTrue);
    expect(find.text('Welcome back'), findsOneWidget);
  });

  testWidgets('Try again and Sign out are both disabled while a retry is in '
      'flight', (tester) async {
    final auth = await pumpApp(
      tester,
      FakeProfileRepository()..loadError = _offline,
    );
    final gate = Completer<void>();
    auth.restoreSessionHandler = () async {
      await gate.future;
      return testUser;
    };

    await tester.tap(tryAgain);
    await tester.pump();

    final retryButton = find.byType(FilledButton);
    expect(retryButton, findsOneWidget);
    expect(tester.widget<FilledButton>(retryButton).onPressed, isNull);
    expect(tester.widget<OutlinedButton>(signOut).onPressed, isNull);
    await tester.tap(signOut);
    await tester.pump();
    expect(auth.didSignOut, isFalse);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('We could not load your profile'), findsOneWidget);
    expect(tester.widget<FilledButton>(tryAgain).onPressed, isNotNull);
    expect(tester.widget<OutlinedButton>(signOut).onPressed, isNotNull);
  });

  testWidgets('Sign out that fails after removing the session still ends it '
      'and shows sign-in', (tester) async {
    final auth = await pumpApp(
      tester,
      FakeProfileRepository()..loadError = _offline,
    );
    auth.signOutStorageError = StateError('storage unavailable');

    await tester.tap(signOut);
    await tester.pumpAndSettle();

    expect(find.text('Welcome back'), findsOneWidget);
    expect(find.text('We could not load your profile'), findsNothing);
  });

  group('a tap delivered after the session changed, before the next frame', () {
    const other = AuthenticatedUser(
      id: '22222222-2222-2222-2222-222222222222',
      email: 'other@example.test',
    );
    const changes = {
      'to another account': [other],
      'to another account and back': [other, testUser],
      'to a new session of the same account': [testUser],
    };

    for (final MapEntry(key: change, value: users) in changes.entries) {
      for (final button in ['Try again', 'Sign out']) {
        testWidgets('$button does nothing after a change $change', (
          tester,
        ) async {
          var loads = 0;
          final auth = await pumpApp(
            tester,
            FakeProfileRepository()
              ..loadHandler = () async {
                loads++;
                throw _offline;
              },
          );
          for (final user in users) {
            auth.emit(
              AuthSessionEvent(type: AuthSessionEventType.signedIn, user: user),
            );
            await tester.idle();
          }
          expect(loads, 1 + users.length);

          await tester.tap(button == 'Sign out' ? signOut : tryAgain);
          await tester.idle();

          expect(auth.didSignOut, isFalse);
          expect(auth.restoredUser?.id, users.last.id);
          expect(loads, 1 + users.length);

          // CONTROL: once rendered, the replacement's own button works.
          await tester.pumpAndSettle();
          await tester.tap(button == 'Sign out' ? signOut : tryAgain);
          await tester.pumpAndSettle();
          expect(auth.didSignOut, button == 'Sign out');
          expect(loads, (button == 'Sign out' ? 1 : 2) + users.length);
        });
      }
    }

    testWidgets('Sign out does nothing after the authentication controller '
        'is replaced', (tester) async {
      final auth = await pumpApp(
        tester,
        FakeProfileRepository()..loadError = _offline,
      );
      ProviderScope.containerOf(
        tester.element(signOut),
      ).invalidate(authenticationControllerProvider);

      await tester.tap(signOut);
      await tester.idle();

      expect(auth.didSignOut, isFalse);
      expect(auth.restoredUser?.id, testUser.id);
    });

    testWidgets('neither button acts on an account that is not '
        'profileUnavailable', (tester) async {
      final auth = FakeAuthRepository(restoredUser: other);
      addTearDown(auth.dispose);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authRepositoryProvider.overrideWithValue(auth),
            profileRepositoryProvider.overrideWithValue(
              FakeProfileRepository(currentProfile: null),
            ),
          ],
          child: const MaterialApp(home: ProfileUnavailableScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(tryAgain);
      await tester.tap(signOut);
      await tester.pumpAndSettle();

      expect(auth.didSignOut, isFalse);
      expect(auth.restoredUser?.id, other.id);
    });
  });
}
