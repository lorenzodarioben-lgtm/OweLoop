import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/presentation/loading_screen.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import 'package:oweloop/features/expenses/presentation/add_expense_screen.dart';
import 'package:oweloop/features/expenses/presentation/expense_detail_screen.dart';

import '../../fakes/add_expense_form_fakes.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_app.dart';

const sameAccountReload = AuthSessionEvent(
  type: AuthSessionEventType.userUpdated,
  user: testUser,
);

String location(SessionApp app) => app.container
    .read(appRouterProvider)
    .routerDelegate
    .currentConfiguration
    .uri
    .path;

/// Holds each expense create until [release] completes, counting requests.
Completer<void> holdCreates(SessionApp app, void Function() onRequest) {
  final release = Completer<void>();
  final send = app.expenses.createHandler!;
  app.expenses.createHandler = (input) async {
    onRequest();
    await release.future;
    return send(input);
  };
  return release;
}

/// Holds the next profile loads until the returned completer completes.
Completer<void> holdProfileLoad(SessionApp app) {
  final release = Completer<void>();
  final load = app.session.profiles.loadHandler!;
  app.session.profiles.loadHandler = () async {
    await release.future;
    return load();
  };
  return release;
}

void main() {
  // A same-account userUpdated reloads A's profile and replaces the
  // authenticated session object, so an open Add expense closes even though
  // the account is unchanged. With the profile load completing at once the
  // router never shows the loading route, so the form's own session listener
  // is what closes it; the slow variant also passes through the loading
  // route. A Post already in flight must not lead to a second request or to
  // the created expense's details.
  for (final slow in [false, true]) {
    testWidgets('a same-account userUpdated with a Post in flight and '
        '${slow ? 'a slow' : 'an immediate'} profile load closes the form '
        'and sends no further request', (tester) async {
      final refreshes = Refreshes();
      final app = await openBlankForm(tester, refreshes);
      final auth = app.container.read(authenticationControllerProvider);
      var requests = 0;
      final create = holdCreates(app, () => requests++);
      final profile = slow ? holdProfileLoad(app) : null;
      await tester.ensureVisible(postButton);
      await tester.tap(postButton);
      await tester.idle();
      expect(requests, 1);
      final before = auth.authenticatedSession;
      app.session.auth.emit(sameAccountReload);
      await tester.idle();
      expect(auth.isCurrentSession(before), isFalse);
      expect(
        auth.state.status,
        slow
            ? AuthenticationStatus.loading
            : AuthenticationStatus.authenticated,
      );
      final locations = <String>{};
      for (var frame = 0; frame < 20; frame++) {
        pressPost(tester);
        await tester.pump(frame == 0 ? null : const Duration(milliseconds: 50));
        locations.add(location(app));
      }
      expect(find.byType(AddExpenseScreen, skipOffstage: false), findsNothing);
      expect(locations.contains(AppRoutes.loading), slow);
      create.complete();
      await tester.idle();
      profile?.complete();
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(refreshes.count, 0);
      expect(
        find.byType(ExpenseDetailScreen, skipOffstage: false),
        findsNothing,
      );
      expect(find.byType(AddExpenseScreen, skipOffstage: false), findsNothing);
      expect(app.account, testUser.id);
      if (!slow) {
        expect(find.widgetWithText(AppBar, 'Group details'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }

  // Control for the held create: with no session event, releasing it posts
  // once, refreshes and opens the created expense.
  testWidgets('a held Post released in its own session navigates', (
    tester,
  ) async {
    final refreshes = Refreshes();
    final app = await openBlankForm(tester, refreshes);
    var requests = 0;
    final create = holdCreates(app, () => requests++);
    await tester.ensureVisible(postButton);
    await tester.tap(postButton);
    await tester.idle();
    create.complete();
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(refreshes.count, 1);
    expect(find.byType(ExpenseDetailScreen), findsOneWidget);
  });

  // authenticationRedirect sends a loading status to the loading route. This
  // records what is on screen while a same-account profile reload is held and
  // after it completes; it does not separate the redirect from the form's
  // own session listener as the cause of the form leaving.
  testWidgets('records the loading route and no form during and after a '
      'slow same-account profile load', (tester) async {
    final app = await openBlankForm(tester);
    final drafts = Map.of(app.drafts.records);
    final profile = holdProfileLoad(app);
    app.session.auth.emit(sameAccountReload);
    for (var frame = 0; frame < 20; frame++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    final auth = app.container.read(authenticationControllerProvider);
    expect(auth.state.status, AuthenticationStatus.loading);
    expect(location(app), AppRoutes.loading);
    expect(find.byType(AuthenticationLoadingScreen), findsOneWidget);
    expect(find.byType(AddExpenseScreen, skipOffstage: false), findsNothing);
    profile.complete();
    await tester.pumpAndSettle();
    expect(auth.state.status, AuthenticationStatus.authenticated);
    expect(app.account, testUser.id);
    expect(location(app), AppRoutes.home);
    expect(find.byType(AddExpenseScreen, skipOffstage: false), findsNothing);
    expect(find.text(unsentDescription, skipOffstage: false), findsNothing);
    expect(find.text('5.00', skipOffstage: false), findsNothing);
    expect(app.expenseCalls, isEmpty);
    expect(app.drafts.records, drafts);
    expect(tester.takeException(), isNull);
  });
}
