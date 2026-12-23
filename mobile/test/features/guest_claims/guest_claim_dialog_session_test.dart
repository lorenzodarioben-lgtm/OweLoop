import 'dart:async';
import 'dart:ui' show SemanticsAction, SemanticsActionEvent;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/presentation/authenticated_dialog.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/guest_claims/domain/guest_claim_models.dart';
import 'package:oweloop/features/guest_claims/presentation/guest_claim_dialog.dart';
import 'package:oweloop/features/guest_claims/state/guest_claims_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/guest_claims_fakes.dart';
import '../../fakes/session_fakes.dart';

const guest = GroupMember(
  id: 'guest-member',
  displayName: 'Morgan',
  role: GroupRole.member,
  userId: null,
);

const sameAccountReload = AuthSessionEvent(
  type: AuthSessionEventType.userUpdated,
  user: testUser,
);

/// Records `claim:account` for each create and can hold either await of the
/// controller's create: the request itself, then the reload that follows it.
class HoldingClaims extends FakeGuestClaimsRepository {
  HoldingClaims(this.account);

  final String? Function() account;
  final calls = <String>[];
  Completer<void>? holdCreate;
  Completer<void>? holdReload;

  @override
  Future<void> createClaimRequest({
    required String groupId,
    required String guestMemberId,
    required GuestClaimInput input,
  }) async {
    calls.add('claim:${account()}');
    await super.createClaimRequest(
      groupId: groupId,
      guestMemberId: guestMemberId,
      input: input,
    );
    await holdCreate?.future;
  }

  @override
  Future<List<SentGuestClaimRequest>> loadGroupClaimRequests(
    String groupId,
  ) async {
    await holdReload?.future;
    return super.loadGroupClaimRequests(groupId);
  }
}

class Harness {
  final session = Session();
  late final claims = HoldingClaims(
    () => container.read(authenticationControllerProvider).state.user?.id,
  );
  late ProviderContainer container;
}

final confirmButton = find.byKey(const Key('create-guest-claim-button'));
final cancelButton = find.widgetWithText(TextButton, 'Cancel');
final settingsTitle = find.widgetWithText(AppBar, 'Group settings');

/// Opens Group settings over a home page, then the claim dialog through the
/// app's session-bound opener, with an email typed.
Future<Harness> openClaimDialog(WidgetTester tester) async {
  final harness = Harness();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authRepositoryProvider.overrideWithValue(harness.session.auth),
        profileRepositoryProvider.overrideWithValue(harness.session.profiles),
        guestClaimsRepositoryProvider.overrideWithValue(harness.claims),
      ],
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (context) => Scaffold(
                      appBar: AppBar(title: const Text('Group settings')),
                      body: Center(
                        child: Consumer(
                          builder: (context, ref, _) => FilledButton(
                            onPressed: () => showAuthenticatedDialog<void>(
                              context: context,
                              auth: ref.read(authenticationControllerProvider),
                              builder: (_) => const GuestClaimDialog(
                                groupId: 'group-1',
                                guest: guest,
                              ),
                            ),
                            child: const Text('Request account claim'),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                child: const Text('Open settings'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  harness.container = ProviderScope.containerOf(
    tester.element(find.byType(MaterialApp)),
    listen: false,
  );
  // Starts authentication, which the opener needs to have finished.
  harness.container.read(authenticationControllerProvider);
  await tester.pumpAndSettle();
  expect(harness.claims.account(), testUser.id);
  await tester.tap(find.text('Open settings'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Request account claim'));
  await tester.pumpAndSettle();
  expect(find.byType(GuestClaimDialog), findsOneWidget);
  await tester.enterText(
    find.byKey(const Key('guest-claim-email-input')),
    'morgan@example.test',
  );
  return harness;
}

/// The dialog barrier, outside the dialog.
Future<void> tapBarrier(WidgetTester tester) =>
    tester.tapAt(const Offset(5, 5));

/// Activates [button] as a screen reader does. After a route is popped or
/// removed the navigator ignores pointers until the next frame, so a
/// [WidgetTester.tap] there never reaches the dialog; this action does.
void activate(WidgetTester tester, Finder button) =>
    tester.binding.performSemanticsAction(
      SemanticsActionEvent(
        type: SemanticsAction.tap,
        viewId: tester.view.viewId,
        nodeId: tester.getSemantics(button).id,
      ),
    );

/// Queues [change], or a same-account session replacement when null, and
/// runs microtasks without a frame.
Future<void> changeSession(
  WidgetTester tester,
  Harness harness,
  SessionChange? change,
) async {
  if (change == null) {
    harness.session.auth.emit(sameAccountReload);
    await tester.idle();
  } else {
    await harness.session.change(tester, change, frame: false);
  }
}

String changeName(SessionChange? change) =>
    change?.name ?? 'a same-account session replacement';

void main() {
  WidgetController.hitTestWarningShouldBeFatal = true;

  testWidgets('a claim confirmed in its own session closes only the dialog', (
    tester,
  ) async {
    final harness = await openClaimDialog(tester);
    await tester.tap(confirmButton);
    await tester.pumpAndSettle();
    expect(harness.claims.calls, ['claim:${testUser.id}']);
    expect(find.byType(GuestClaimDialog), findsNothing);
    expect(settingsTitle, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Cancel in its own session closes only the dialog', (
    tester,
  ) async {
    final harness = await openClaimDialog(tester);
    await tester.tap(cancelButton);
    await tester.pumpAndSettle();
    expect(harness.claims.calls, isEmpty);
    expect(find.byType(GuestClaimDialog), findsNothing);
    expect(settingsTitle, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  // The barrier is tapped while the claim is in flight, and the claim then
  // succeeds. At 20ms and 100ms the dialog is still playing its exit
  // transition, so it is mounted but no longer the current route; at 1000ms
  // it is gone. Only the dialog may close: the settings page stays.
  for (final ms in [20, 100, 1000]) {
    testWidgets('a claim completing ${ms}ms after the dialog is dismissed '
        'keeps the settings page', (tester) async {
      final harness = await openClaimDialog(tester);
      final hold = harness.claims.holdCreate = Completer<void>();
      await tester.tap(confirmButton);
      await tester.pump();
      await tapBarrier(tester);
      await tester.pump();
      await tester.pump(Duration(milliseconds: ms));
      expect(
        find.byType(GuestClaimDialog),
        ms < 1000 ? findsOneWidget : findsNothing,
        reason: 'the exit transition is not where this case needs it',
      );
      hold.complete();
      await tester.pumpAndSettle();
      expect(harness.claims.calls, ['claim:${testUser.id}']);
      expect(find.byType(GuestClaimDialog), findsNothing);
      expect(settingsTitle, findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  // Cancel is activated after the barrier dismissed the dialog but before the
  // next frame. Only the dialog may close.
  testWidgets('Cancel activated before the next frame after the barrier keeps '
      'the settings page', (tester) async {
    final harness = await openClaimDialog(tester);
    await tapBarrier(tester);
    expect(find.byType(GuestClaimDialog), findsOneWidget);
    activate(tester, cancelButton);
    await tester.pumpAndSettle();
    expect(harness.claims.calls, isEmpty);
    expect(find.byType(GuestClaimDialog), findsNothing);
    expect(settingsTitle, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final change in [...SessionChange.values, null]) {
    final name = changeName(change);

    // The opener removes the dialog's route on the change; the dialog is
    // still mounted before the next frame. Neither button may send or pop
    // the page beneath.
    for (final button in ['Send claim request', 'Cancel']) {
      testWidgets('$button activated before the next frame after $name sends '
          'nothing and keeps the settings page', (tester) async {
        final harness = await openClaimDialog(tester);
        await changeSession(tester, harness, change);
        expect(find.byType(GuestClaimDialog), findsOneWidget);
        activate(tester, button == 'Cancel' ? cancelButton : confirmButton);
        await tester.pumpAndSettle();
        expect(harness.claims.calls, isEmpty);
        expect(find.byType(GuestClaimDialog), findsNothing);
        expect(settingsTitle, findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }

    // The session changes while each await of the claim is held: the
    // request, then the reload after it.
    for (final reload in [false, true]) {
      testWidgets('a claim held at its ${reload ? 'reload' : 'request'} '
          'across $name keeps the settings page', (tester) async {
        final harness = await openClaimDialog(tester);
        final hold = Completer<void>();
        if (reload) {
          harness.claims.holdReload = hold;
        } else {
          harness.claims.holdCreate = hold;
        }
        await tester.tap(confirmButton);
        await tester.pump();
        await changeSession(tester, harness, change);
        hold.complete();
        await tester.pumpAndSettle();
        expect(harness.claims.calls, ['claim:${testUser.id}']);
        expect(find.byType(GuestClaimDialog), findsNothing);
        expect(settingsTitle, findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}
