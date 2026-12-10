import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/authentication/data/device_preferences.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/account_delete_fakes.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/device_preferences_fakes.dart';
import '../../fakes/dialog_session_cases.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/session_app.dart';
import '../../fakes/session_fakes.dart';

/// Records `drafts-clear:<cleared account>` and `exports-clear:<cleared
/// account>` for the two device-settings cleanups.
void recordCleanups(SessionApp app) {
  app.drafts.onDeleteAccount = (account) =>
      app.log.calls.add('drafts-clear:$account');
  app.overrides.add(
    exportSharingProvider.overrideWithValue(RecordingExportSharing(app.log)),
  );
}

/// Records `currency:<account written>=<currency>` for each default-currency
/// write.
class CurrencyRecorder extends MemoryDevicePreferences {
  CurrencyRecorder(this.log);

  final CallLog log;

  @override
  Future<void> setDefaultCurrency(String accountId, String? currency) {
    log.calls.add('currency:$accountId=$currency');
    return super.setDefaultCurrency(accountId, currency);
  }
}

final currencyField = find.byType(DropdownButtonFormField<String>);

Future<SessionApp> startOnCurrency(WidgetTester tester) async {
  final app = SessionApp();
  app.overrides.add(
    devicePreferencesProvider.overrideWithValue(CurrencyRecorder(app.log)),
  );
  await app.start(tester);
  await showCurrency(tester, app);
  return app;
}

Future<void> showCurrency(WidgetTester tester, SessionApp app) async {
  app.container.read(appRouterProvider).go(AppRoutes.account);
  await tester.pumpAndSettle();
  await tester.scrollUntilVisible(
    currencyField,
    200,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.pumpAndSettle();
}

/// Opens the currency menu and returns its `EUR` entry.
Future<Finder> openCurrencyMenu(WidgetTester tester) async {
  await tester.tap(currencyField);
  await tester.pumpAndSettle();
  final item = find.text('EUR').last;
  expect(item, findsOneWidget);
  return item;
}

void main() {
  dialogSessionTests([
    DialogCase(
      name: 'Clear unsent drafts',
      action: 'drafts-clear',
      path: AppRoutes.account,
      opener: find.widgetWithText(TextButton, 'Clear unsent drafts'),
      title: 'Clear unsent drafts?',
      confirm: 'Clear',
      scroll: true,
      arrange: recordCleanups,
    ),
    DialogCase(
      name: 'Clear temporary exports',
      action: 'exports-clear',
      path: AppRoutes.account,
      opener: find.widgetWithText(TextButton, 'Clear temporary exports'),
      title: 'Clear temporary exports?',
      confirm: 'Clear',
      scroll: true,
      arrange: recordCleanups,
    ),
  ]);

  // Control: in A's own session a menu choice is written for A.
  testWidgets('default currency chosen as A is written for A', (tester) async {
    final app = await startOnCurrency(tester);
    await tester.tap(await openCurrencyMenu(tester));
    await tester.pumpAndSettle();
    expect(app.log.calls, ['currency:${testUser.id}=EUR']);
    expect(tester.takeException(), isNull);
  });

  for (final change in SessionChange.values) {
    // The menu was opened as A; the change lands before the next frame, so
    // A's menu is still on screen when its item is tapped.
    testWidgets('a currency picked from A\'s menu after ${change.name} '
        'writes nothing', (tester) async {
      final app = await startOnCurrency(tester);
      final item = await openCurrencyMenu(tester);
      final now = await app.session.change(tester, change, frame: false);
      expect(app.account, now);
      await tester.tap(item, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(app.log.calls, isEmpty, reason: 'written while $now was current');
      expect(tester.takeException(), isNull);
      if (now == null) return;
      // The next session's own choice is written for that session, so an
      // empty record above is not a disabled control.
      await showCurrency(tester, app);
      await tester.tap(await openCurrencyMenu(tester));
      await tester.pumpAndSettle();
      expect(app.log.calls, ['currency:$now=EUR']);
    });
  }

  // Each change ends as A with the stored currency still unset, so only the
  // session token tells the old field from the new one.
  final keyKeepingChanges = <String, void Function(SessionApp)>{
    'A to B to A': (app) => app.session.emitNow(SessionChange.switchAndReturn),
    'sign-out and sign-in again as A': (app) => app.session.auth
      ..emit(const AuthSessionEvent(type: AuthSessionEventType.signedOut))
      ..emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.signedIn,
          user: testUser,
        ),
      ),
  };
  for (final MapEntry(key: name, value: emit) in keyKeepingChanges.entries) {
    // The menu was opened as A; after the change the field rebuilds with a
    // new onChanged before the old menu's item is tapped.
    testWidgets('a currency picked from A\'s menu after $name and a rebuild '
        'writes nothing', (tester) async {
      final app = await startOnCurrency(tester);
      final auth = app.container.read(authenticationControllerProvider);
      final opened = auth.authenticatedSession;
      final item = await openCurrencyMenu(tester);
      final openedOnChanged = tester
          .widget<DropdownButtonFormField<String>>(currencyField)
          .onChanged;
      emit(app);
      await tester.idle();
      await tester.pump();
      // The field was rebuilt: each build makes a new onChanged closure.
      final rebuilt = tester.widget<DropdownButtonFormField<String>>(
        currencyField,
      );
      expect(identical(rebuilt.onChanged, openedOnChanged), isFalse);
      // The old menu's route is removed but stays mounted until the next
      // frame, so the tap below lands on its item. Its result no longer
      // reaches the field; the tap can pop the Account page instead.
      expect(item.hitTestable(), findsOneWidget);
      expect(app.account, testUser.id);
      expect(auth.authenticatedSession, isNotNull);
      expect(identical(auth.authenticatedSession, opened), isFalse);
      await tester.tap(item, warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(app.log.calls, isEmpty, reason: 'written from the old menu');
      expect(tester.takeException(), isNull);
      // The new session's own choice is written, so an empty record above is
      // not a disabled control.
      await showCurrency(tester, app);
      await tester.tap(await openCurrencyMenu(tester));
      await tester.pumpAndSettle();
      expect(app.log.calls, ['currency:${testUser.id}=EUR']);
    });
  }
}
