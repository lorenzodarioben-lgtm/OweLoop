import 'dart:async';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/guest_claims/domain/guest_claim_models.dart';
import 'package:oweloop/features/guest_claims/state/guest_claims_controller.dart';
import 'package:oweloop/features/guest_claims/state/guest_claims_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// Two claim requests per account, with no text shared between the accounts. Every
/// load, accept and decline is logged with the account signed in at the time.
class Inbox extends RecordingGuestClaimsRepository {
  Inbox(super.log);

  /// The next accept, or the next inbox load, waits for these.
  Completer<void>? holdAccept, holdLoad;
  final _handled = <String>{};

  @override
  Future<List<GuestClaimRequest>> loadPendingClaimRequests() async {
    log.record('load');
    final account = log.account?.call();
    final hold = holdLoad;
    holdLoad = null;
    if (hold != null) await hold.future;
    if (loadPendingError != null) throw loadPendingError!;
    return [
      for (final name in namesOf(account))
        if (!_handled.contains(name)) request(name),
    ];
  }

  @override
  Future<void> acceptClaimRequest(String id) async {
    log.record('accept $id');
    final hold = holdAccept;
    holdAccept = null;
    if (hold != null) await hold.future;
    _handled.add(id);
  }

  @override
  Future<void> declineClaimRequest(String id) async {
    log.record('decline $id');
    _handled.add(id);
  }
}

class InboxApp extends SessionApp {
  late final inbox = Inbox(log);

  @override
  RecordingGuestClaimsRepository get guestClaims => inbox;
}

List<String> namesOf(String? account) => account == testUser.id
    ? ['Ash', 'Avery']
    : account == otherUser.id
    ? ['Blake', 'Bailey']
    : [];

/// A claim on the guest [name], which also serves as its ID.
GuestClaimRequest request(String name) => GuestClaimRequest(
  id: name,
  groupId: 'group of $name',
  groupName: 'Group of $name',
  currencyCode: 'AUD',
  guestMemberId: 'guest $name',
  guestDisplayName: name,
  initiatedByDisplayName: 'Requester',
  expiresAt: DateTime.utc(2026, 9, 1),
);

final acceptButton = find.widgetWithText(FilledButton, 'Accept claim');
final declineButton = find.widgetWithText(OutlinedButton, 'Decline');
final refreshButton = find.widgetWithIcon(IconButton, Icons.refresh);
final retryButton = find.widgetWithText(OutlinedButton, 'Try again');

/// Starts as A on the inbox. With [failing] the inbox shows its error page.
Future<(SessionApp, Inbox)> openInbox(
  WidgetTester tester, {
  bool failing = false,
}) async {
  final app = InboxApp();
  if (failing) app.inbox.loadPendingError = StateError('offline');
  await app.start(tester);
  app.container.read(appRouterProvider).go(AppRoutes.guestClaims);
  await tester.pumpAndSettle();
  return (app, app.inbox);
}

/// Activates [button] as a screen reader does, which needs no frame. A missing
/// node or action is ignored silently, so both are checked.
void activate(WidgetTester tester, Finder button) {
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

/// Runs [change], or replaces the session of the same account when null,
/// without pumping a frame, and checks that the session really moved.
Future<void> changeWithoutFrame(
  WidgetTester tester,
  SessionApp app,
  SessionChange? change,
) async {
  final auth = app.container.read(authenticationControllerProvider);
  final before = auth.authenticatedSession;
  expect(auth.isCurrentSession(before), isTrue);
  if (change == null) {
    app.session.auth.emit(
      const AuthSessionEvent(
        type: AuthSessionEventType.userUpdated,
        user: testUser,
      ),
    );
    await tester.idle();
  } else {
    await app.session.change(tester, change, frame: false);
  }
  expect(app.account, change == null ? testUser.id : finalAccount[change]);
  expect(auth.isCurrentSession(before), isFalse);
}

const changes = [...SessionChange.values, null];

String changeName(SessionChange? change) =>
    change?.name ?? 'a same-account session replacement';

String accepted(String name) => '$name is now linked to your account.';

/// Accepts the first request shown and expects the full same-session effect:
/// one send, a group reload and the confirmation naming that request.
Future<void> expectAcceptWorks(
  WidgetTester tester,
  SessionApp app,
  String name,
) async {
  expect(find.text(name), findsOneWidget);
  app.log.calls.clear();
  final groupLoads = app.groups.loadGroupsCalls;
  activate(tester, acceptButton.first);
  await tester.pumpAndSettle();
  expect(app.log.calls, ['accept $name:${app.account}', 'load:${app.account}']);
  expect(app.groups.loadGroupsCalls, groupLoads + 1);
  expect(find.text(accepted(name)), findsOneWidget);
  expect(find.text(name), findsNothing);
}

/// Flings the list down and lets go. The indicator then calls its refresh
/// from the first frame past its snap animation, before that frame builds.
Future<void> releasePull(WidgetTester tester) async {
  await tester.fling(find.byType(ListView), const Offset(0, 400), 1000);
  await tester.pump();
}

void main() {
  group('in its own session', () {
    testWidgets('Accept links the guest, reloads the groups and confirms', (
      tester,
    ) async {
      final (app, _) = await openInbox(tester);
      await expectAcceptWorks(tester, app, 'Ash');
      expect(tester.takeException(), isNull);
    });

    testWidgets('Decline declines the request', (tester) async {
      final (app, _) = await openInbox(tester);
      app.log.calls.clear();
      activate(tester, declineButton.first);
      await tester.pumpAndSettle();
      expect(app.log.calls, [
        'decline Ash:${testUser.id}',
        'load:${testUser.id}',
      ]);
      expect(find.text('Ash'), findsNothing);
      expect(find.text('Avery'), findsOneWidget);
    });

    testWidgets('Refresh, Try again and a pull each reload once', (
      tester,
    ) async {
      final (app, inbox) = await openInbox(tester, failing: true);
      app.log.calls.clear();
      activate(tester, retryButton);
      await tester.pumpAndSettle();
      expect(app.log.calls, ['load:${testUser.id}']);

      inbox.loadPendingError = null;
      app.log.calls.clear();
      activate(tester, refreshButton.first);
      await tester.pumpAndSettle();
      expect(app.log.calls, ['load:${testUser.id}']);

      app.log.calls.clear();
      await releasePull(tester);
      expect(app.log.calls, isEmpty);
      await tester.pump(const Duration(seconds: 1));
      expect(app.log.calls, ['load:${testUser.id}']);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  });

  // A's page is still mounted here: no frame has run since the change.
  for (final change in changes) {
    for (final (name, button, failing) in [
      ('Accept', acceptButton, false),
      ('Decline', declineButton, false),
      ('Refresh', refreshButton, false),
      ('Try again', retryButton, true),
    ]) {
      testWidgets('$name activated before the next frame after '
          '${changeName(change)} sends nothing', (tester) async {
        final (app, inbox) = await openInbox(tester, failing: failing);
        await changeWithoutFrame(tester, app, change);
        inbox.loadPendingError = null;
        app.log.calls.clear();
        activate(tester, button.first);
        await tester.idle();
        expect(app.log.calls, isEmpty, reason: 'a stale $name was sent');
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
        if (change == SessionChange.signOut) {
          expect(find.text('Sign in'), findsWidgets);
          return;
        }
        if (failing) {
          // The new session loaded while the source was still failing.
          app.log.calls.clear();
          activate(tester, retryButton);
          await tester.pumpAndSettle();
          expect(app.log.calls, ['load:${app.account}']);
        }
        await expectAcceptWorks(tester, app, namesOf(app.account).first);
      });
    }

    testWidgets('a pull released before ${changeName(change)} reloads '
        'nothing', (tester) async {
      final (app, _) = await openInbox(tester);
      await releasePull(tester);
      await changeWithoutFrame(tester, app, change);
      app.log.calls.clear();
      await tester.pump(const Duration(seconds: 1));
      expect(app.log.calls, isEmpty);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('an accept finishing after its page was left shows nothing', (
    tester,
  ) async {
    final (app, inbox) = await openInbox(tester);
    final hold = inbox.holdAccept = Completer<void>();
    app.log.calls.clear();
    activate(tester, acceptButton.first);
    await tester.pump();
    expect(app.log.calls, ['accept Ash:${testUser.id}']);

    app.container.read(appRouterProvider).go(AppRoutes.home);
    await tester.pumpAndSettle();
    expect(find.text('Claim a guest history'), findsNothing);
    hold.complete();
    await tester.idle();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(SnackBar), findsNothing);
  });

  // This inbox never reloads on its own, so only the page itself can notice
  // the new session.
  for (final change in [
    SessionChange.switchAccount,
    SessionChange.switchAndReturn,
    null,
  ]) {
    testWidgets('Refresh works again one frame after ${changeName(change)} '
        'without an inbox reload', (tester) async {
      final app = InboxApp();
      final controller = GuestClaimInboxController(app.inbox);
      await controller.load();
      app.overrides.add(
        guestClaimInboxControllerProvider.overrideWith((_) => controller),
      );
      await app.start(tester);
      app.container.read(appRouterProvider).go(AppRoutes.guestClaims);
      await tester.pumpAndSettle();
      app.log.calls.clear();
      await changeWithoutFrame(tester, app, change);
      activate(tester, refreshButton);
      await tester.pump();
      expect(app.log.calls, isEmpty);
      activate(tester, refreshButton);
      await tester.pumpAndSettle();
      expect(app.log.calls, ['load:${app.account}']);
      expect(tester.takeException(), isNull);
    });
  }

  // A's accept is already sent. Each phase holds one of the awaits that
  // follow, and the change lands during it.
  for (final phase in ['the request', 'the inbox reload', 'the group reload']) {
    for (final change in changes) {
      testWidgets('${changeName(change)} during $phase of an accept shows and '
          'reloads nothing for it', (tester) async {
        final (app, inbox) = await openInbox(tester);
        final hold = Completer<void>();
        switch (phase) {
          case 'the request':
            inbox.holdAccept = hold;
          case 'the inbox reload':
            inbox.holdLoad = hold;
          default:
            app.groups.holdGroupsLoad = hold;
        }
        app.log.calls.clear();
        activate(tester, acceptButton.first);
        await tester.pump();
        expect(app.log.calls, [
          'accept Ash:${testUser.id}',
          if (phase != 'the request') 'load:${testUser.id}',
        ]);
        expect(find.byType(SnackBar), findsNothing);

        await changeWithoutFrame(tester, app, change);
        app.log.calls.clear();
        final groupLoads = app.groups.loadGroupsCalls;
        hold.complete();
        await tester.idle();
        expect(app.log.calls, isEmpty);
        // The held group load is counted when it is let go.
        expect(
          app.groups.loadGroupsCalls,
          groupLoads + (phase == 'the group reload' ? 1 : 0),
          reason: 'the old accept reloaded groups for the new session',
        );
        await tester.pumpAndSettle();
        expect(find.byType(SnackBar), findsNothing);
        expect(tester.takeException(), isNull);
        if (change == SessionChange.signOut) {
          expect(find.text('Sign in'), findsWidgets);
          return;
        }
        // The new session's inbox may have loaded before the request landed.
        activate(tester, refreshButton);
        await tester.pumpAndSettle();
        expect(find.text('Ash'), findsNothing);
        await expectAcceptWorks(
          tester,
          app,
          change == SessionChange.switchAccount ? 'Blake' : 'Avery',
        );
      });
    }
  }
}
