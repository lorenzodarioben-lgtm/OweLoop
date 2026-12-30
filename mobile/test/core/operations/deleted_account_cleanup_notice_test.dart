import 'dart:async';

import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_notice.dart';
import 'package:oweloop/core/operations/deleted_account_cleanup_store.dart';

import '../../fakes/account_delete_fakes.dart';
import '../../fakes/deleted_account_cleanup_fakes.dart';
import '../../fakes/dialog_session_fakes.dart';
import '../../fakes/expense_drafts_fakes.dart';

const a = 'account-a';
const b = 'account-b';
const _text = "This device may still hold the deleted account's local data.";

/// Secure storage whose next write waits for [hold] before it is stored.
class _SlowWrite extends FlutterSecureStorage {
  Completer<void>? hold;
  int writes = 0;

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    writes++;
    final held = hold;
    hold = null;
    await held?.future;
    await super.write(key: key, value: value);
  }
}

/// A cleanup that finishes just after the wait for it has run out, while the
/// wait for its record, which started later, has not.
class _FinishesAtTheLimit extends DeletedAccountCleanup {
  _FinishesAtTheLimit(_Fakes fakes, this.limit, this.step)
    : super(
        records: fakes.records,
        operations: fakes.operations,
        drafts: fakes.drafts,
        exports: fakes.exports,
        preferences: fakes.preferences,
      );
  final Duration limit;
  final Completer<void> step;

  @override
  Future<bool> recorded(String accountId) {
    Timer(limit, step.complete);
    return Completer<bool>().future;
  }
}

class _Fakes {
  _Fakes([DeletedAccountCleanupStore? records])
    : _records = records ?? MemoryDeletedAccountCleanupStore();
  final log = CallLog();
  final DeletedAccountCleanupStore _records;
  MemoryDeletedAccountCleanupStore get records =>
      _records as MemoryDeletedAccountCleanupStore;
  late final operations = RecordingOperationStore(log);
  final drafts = MemoryExpenseDraftStore();
  late final exports = RecordingExportSharing(log);
  late final preferences = RecordingDevicePreferences(log);
  late final cleanup = DeletedAccountCleanup(
    records: _records,
    operations: operations,
    drafts: drafts,
    exports: exports,
    preferences: preferences,
  );
}

void main() {
  late _Fakes fakes;
  late DeletedAccountCleanupNotice notice;

  setUp(() {
    fakes = _Fakes();
    notice = DeletedAccountCleanupNotice(fakes.cleanup);
    fakes.preferences.values[a] = 'AUD';
    fakes.preferences.values[b] = 'EUR';
  });

  group('publishing', () {
    test('an unrecorded cleanup that fails is published', () async {
      fakes.preferences.deleteError = StateError('storage unavailable');
      await notice.cleanUp(a, recorded: false);
      expect(notice.accounts, {a});
    });

    test('a recorded cleanup that fails is not published: the next start-up '
        'retries it', () async {
      fakes.preferences.deleteError = StateError('storage unavailable');
      await notice.cleanUp(a, recorded: true);
      expect(notice.accounts, isEmpty);
    });

    test('an unrecorded cleanup that finishes is not published', () async {
      await notice.cleanUp(a, recorded: false);
      expect(notice.accounts, isEmpty);
      expect(fakes.preferences.values, {b: 'EUR'});
    });
  });

  test('retry records and clears only the published account, and keeps it '
      'published until its cleanup finishes', () async {
    fakes.preferences.deleteError = StateError('storage unavailable');
    await notice.cleanUp(a, recorded: false);
    expect(notice.accounts, {a});
    expect(fakes.records.accounts, isEmpty);

    fakes.log.calls.clear();
    await notice.retry();
    expect(fakes.log.calls, [
      'ops-clear:$a',
      'exports-clear:$a',
      'prefs-clear:$a',
    ]);
    expect(notice.accounts, {a});
    expect(fakes.records.accounts, {a});

    fakes.preferences.deleteError = null;
    await notice.retry();
    expect(notice.accounts, isEmpty);
    expect(fakes.records.accounts, isEmpty);
    expect(fakes.preferences.values, {b: 'EUR'});
  });

  // The account page stops waiting for the record after a while and then asks
  // for the cleanup with `recorded: false`, although the record can still land.
  group('a recording that has not answered yet', () {
    const short = Duration(milliseconds: 1);
    late _SlowWrite storage;
    late Completer<void> write;
    Completer<void>? fence;

    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      storage = _SlowWrite();
      write = storage.hold = Completer<void>();
      fence = null;
      // The store's lock outlives a failed test.
      addTearDown(() {
        if (!write.isCompleted) write.complete();
      });
      fakes = _Fakes(
        SecureDeletedAccountCleanupStore(
          storage,
          flush: () async {
            final held = fence;
            fence = null;
            await held?.future;
          },
        ),
      );
      notice = DeletedAccountCleanupNotice(fakes.cleanup);
      fakes.preferences.values[a] = 'AUD';
      fakes.preferences.values[b] = 'EUR';
    });

    Future<List<String>> recorded() => SecureDeletedAccountCleanupStore(
      const FlutterSecureStorage(),
      flush: () async {},
    ).pending();

    /// Starts the recording, then the cleanup as the account page does.
    /// Returns whether the cleanup has returned.
    Future<bool Function()> start() async {
      unawaited(fakes.cleanup.record(a));
      await pumpEventQueue();
      var returned = false;
      unawaited(
        notice.cleanUp(a, recorded: false).then((_) => returned = true),
      );
      await pumpEventQueue();
      return () => returned;
    }

    test('and then succeeds is not reported when the cleanup failed: '
        'the next start-up retries it', () async {
      fakes.preferences.deleteError = StateError('storage unavailable');
      final returned = await start();
      expect(returned(), isFalse);
      expect(notice.accounts, isEmpty);

      write.complete();
      await pumpEventQueue();
      expect(returned(), isTrue);
      expect(notice.accounts, isEmpty);
      expect(await recorded(), [a]);

      fakes.preferences.deleteError = null;
      await fakes.cleanup.resumePending();
      expect(fakes.preferences.values, {b: 'EUR'});
      expect(await recorded(), isEmpty);
    });

    test('and then fails is reported when the cleanup failed, and '
        'Retry records again', () async {
      fakes.preferences.deleteError = StateError('storage unavailable');
      final returned = await start();
      expect(notice.accounts, isEmpty);

      write.completeError(StateError('disk failure'));
      await pumpEventQueue();
      expect(returned(), isTrue);
      expect(notice.accounts, {a});
      expect(await recorded(), isEmpty);

      await notice.retry();
      expect(storage.writes, 2);
      expect(await recorded(), [a]);
    });

    test('does not hold up the cleanup, is reported after a while, and '
        'its late success withdraws the report', () async {
      notice = DeletedAccountCleanupNotice(fakes.cleanup, limit: short);
      unawaited(fakes.cleanup.record(a));
      await notice.cleanUp(a, recorded: false);
      expect(fakes.preferences.values, {b: 'EUR'});
      expect(notice.accounts, {a});

      write.complete();
      await pumpEventQueue();
      expect(notice.accounts, isEmpty);
      expect(await recorded(), isEmpty);
      expect(fakes.preferences.values, {b: 'EUR'});
    });

    test('is joined by Retry, which gives up after a while and can be '
        'used again', () async {
      notice = DeletedAccountCleanupNotice(fakes.cleanup, limit: short);
      unawaited(fakes.cleanup.record(a));
      await notice.cleanUp(a, recorded: false);
      expect(notice.accounts, {a});

      await notice.retry();
      expect(notice.retrying, isFalse);
      expect(notice.accounts, {a});

      write.complete();
      await pumpEventQueue();
      expect(storage.writes, 1, reason: 'one recording, joined by the retry');
      expect(notice.accounts, isEmpty);
      expect(await recorded(), isEmpty);
    });

    test('of one account does not hold back or release that of '
        'another', () async {
      final other = fakes.cleanup.record(b);
      await pumpEventQueue();
      final hold = write;
      unawaited(fakes.cleanup.record(a));
      await pumpEventQueue();
      write = storage.hold = Completer<void>();
      hold.complete();
      expect(await other, isTrue);
      await pumpEventQueue();
      expect(storage.writes, 2);

      final again = fakes.cleanup.record(a);
      write.complete();
      expect(await again, isTrue);
      await pumpEventQueue();
      expect(storage.writes, 2, reason: 'the second call joined the first');
      expect(await recorded(), [a, b]);
    });

    // An interruption keeps only what storage holds, and the next start-up
    // resumes only what it finds recorded there. The mock holds a write from
    // the moment it is stored; on Android one the fence has not confirmed can
    // still be lost, which leaves the disk as in the first case.
    for (final (name, stored) in [
      ('before the record is stored', false),
      ('while the disk fence is pending', true),
    ]) {
      test('and an app exit $name leaves only what the cleanup could '
          'not clear', () async {
        final held = fence = Completer<void>();
        if (stored) write.complete();
        fakes.preferences.deleteError = StateError('storage unavailable');
        await start();
        // The other stores were cleared without waiting for the record.
        expect(fakes.log.calls, [
          'ops-clear:$a',
          'exports-clear:$a',
          'prefs-clear:$a',
        ]);
        final disk = {...await const FlutterSecureStorage().readAll()};
        if (!stored) write.completeError(StateError('exit'));
        held.complete();
        await pumpEventQueue();

        FlutterSecureStorage.setMockInitialValues(disk);
        final restarted = _Fakes(
          SecureDeletedAccountCleanupStore(
            const FlutterSecureStorage(),
            flush: () async {},
          ),
        );
        restarted.preferences.values.addAll(fakes.preferences.values);
        await restarted.cleanup.resumePending();
        expect(restarted.preferences.values, {if (!stored) a: 'AUD', b: 'EUR'});
        expect(await recorded(), isEmpty);
      });
    }

    test('and an app exit after the cleanup but before the record is '
        'removed repeats a cleanup with nothing left', () async {
      write.complete();
      await fakes.cleanup.record(a);
      final held = fence = Completer<void>();
      unawaited(notice.cleanUp(a, recorded: true));
      await pumpEventQueue();
      expect(fakes.preferences.values, {b: 'EUR'});
      final disk = {...await const FlutterSecureStorage().readAll()};
      held.complete();
      await pumpEventQueue();

      FlutterSecureStorage.setMockInitialValues(disk);
      expect(await recorded(), [a]);
      await fakes.cleanup.resumePending();
      expect(await recorded(), isEmpty);
      expect(fakes.preferences.values, {b: 'EUR'});
    });
  });

  test('Retry clears every published account, once however often it is '
      'tapped, and a start-up goes on past one that fails', () async {
    fakes.preferences.deleteError = StateError('storage unavailable');
    await notice.cleanUp(a, recorded: false);
    await notice.cleanUp(b, recorded: false);
    expect(notice.accounts, {a, b});
    fakes.records.accounts.addAll([a, b]);
    fakes.log.calls.clear();
    await fakes.cleanup.resumePending();
    expect(fakes.log.calls.where((call) => call.startsWith('ops')), [
      'ops-clear:$a',
      'ops-clear:$b',
    ]);

    fakes.preferences.deleteError = null;
    fakes.log.calls.clear();
    await Future.wait([notice.retry(), notice.retry()]);
    expect(notice.accounts, isEmpty);
    expect(fakes.log.calls.where((call) => call.startsWith('ops')), [
      'ops-clear:$a',
      'ops-clear:$b',
    ]);
    expect(fakes.preferences.values, isEmpty);
  });

  test('saved requests that cannot be cleared do not keep the export files, '
      'and are reported', () async {
    notice = DeletedAccountCleanupNotice(
      fakes.cleanup,
      limit: const Duration(milliseconds: 1),
    );
    fakes.operations.holdWrite = Completer<void>();
    await notice.cleanUp(a, recorded: false);
    expect(fakes.log.calls, contains('exports-clear:$a'));
    expect(fakes.preferences.values, {b: 'EUR'});
    expect(notice.accounts, {a});
  });

  testWidgets('a cleanup that finishes as the wait runs out is not '
      'reported', (tester) async {
    const limit = Duration(seconds: 20);
    final step = fakes.preferences.holdDelete = Completer<void>();
    notice = DeletedAccountCleanupNotice(
      _FinishesAtTheLimit(fakes, limit, step),
      limit: limit,
    );
    final cleaned = notice.cleanUp(a, recorded: false);
    await tester.pump(limit);
    await cleaned;
    expect(fakes.preferences.values, {b: 'EUR'});
    expect(notice.accounts, isEmpty);
  });

  test('a cleanup that is given up or finishes after the app was disposed '
      'throws nothing', () async {
    notice = DeletedAccountCleanupNotice(
      fakes.cleanup,
      limit: const Duration(milliseconds: 1),
    );
    final step = fakes.preferences.holdDelete = Completer<void>();
    final cleaned = notice.cleanUp(a, recorded: false);
    notice.dispose();
    expect(() => notice.addListener(() {}), throwsFlutterError);
    await cleaned;
    step.complete();
    await pumpEventQueue();
    expect(fakes.preferences.values, {b: 'EUR'});
  });

  test('a cleanup step that never answers is reported after a while, and its '
      'late success withdraws the report of that account only', () async {
    notice = DeletedAccountCleanupNotice(
      fakes.cleanup,
      limit: const Duration(milliseconds: 1),
    );
    final shown = <Set<String>>[];
    notice.addListener(() => shown.add({...notice.accounts}));
    final step = fakes.preferences.holdDelete = Completer<void>();
    await notice.cleanUp(a, recorded: false);
    fakes.preferences.deleteError = StateError('storage unavailable');
    await notice.cleanUp(b, recorded: false);
    fakes.preferences.deleteError = null;
    expect(notice.accounts, {a, b});
    step.complete();
    await pumpEventQueue();
    expect(notice.accounts, {b}, reason: 'b still holds data');
    expect(fakes.preferences.values, {b: 'EUR'});
    expect(shown, [
      {a},
      {a, b},
      {b},
    ], reason: 'listeners are told of each change');
  });

  group('host', () {
    Future<ProviderContainer> pump(
      WidgetTester tester, {
      Widget app = const MaterialApp(home: _Counter()),
    }) async {
      final container = ProviderContainer(
        overrides: [
          deletedAccountCleanupProvider.overrideWithValue(fakes.cleanup),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: DeletedAccountCleanupNoticeHost(child: app),
        ),
      );
      return container;
    }

    Future<void> publish(
      ProviderContainer container,
      WidgetTester tester,
    ) async {
      fakes.preferences.deleteError = StateError('storage unavailable');
      await container
          .read(deletedAccountCleanupNoticeProvider)
          .cleanUp(a, recorded: false);
      fakes.preferences.deleteError = null;
      await tester.pump();
      expect(find.text(_text), findsOneWidget);
    }

    /// Whether a tap at the centre of [finder] reaches it rather than
    /// something drawn over it.
    bool reachable(WidgetTester tester, Finder finder) {
      final target = tester.renderObject(finder);
      final result = HitTestResult();
      tester.binding.hitTestInView(
        result,
        tester.getCenter(finder),
        tester.view.viewId,
      );
      return result.path.any((entry) => entry.target == target);
    }

    testWidgets('keeps the app\'s bottom controls visible and tappable', (
      tester,
    ) async {
      final container = await pump(tester, app: const _BottomControls());
      await publish(container, tester);
      final fab = find.byType(FloatingActionButton);
      final save = find.widgetWithText(FilledButton, 'Save');
      expect(reachable(tester, fab), isTrue);
      expect(reachable(tester, save), isTrue);
      await tester.tap(fab);
      await tester.tap(save);
      await tester.pump();
      expect(find.text('Added 1, saved 1'), findsOneWidget);
      expect(
        tester.getBottomLeft(save).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text(_text)).dy),
      );
    });

    testWidgets('while the notice shows, the app does not pad again for the '
        'bottom inset the notice takes', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.reset);
      final container = await pump(
        tester,
        app: MaterialApp(
          home: Builder(
            builder: (context) =>
                Text('Inset ${MediaQuery.paddingOf(context).bottom}'),
          ),
        ),
      );
      expect(find.text('Inset 34.0'), findsOneWidget);
      await publish(container, tester);
      expect(find.text('Inset 0.0'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
      expect(find.text('Inset 34.0'), findsOneWidget);
    });

    testWidgets('showing and then removing the notice keeps the app\'s '
        'navigation and state', (tester) async {
      final container = await pump(tester);
      await tester.tap(find.text('Count 0'));
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Details 0'));
      await tester.pump();
      expect(find.text('Details 1'), findsOneWidget);

      await publish(container, tester);
      expect(find.text('Details 1'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
      expect(find.text('Details 1'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text('Count 1'), findsOneWidget);
    });

    testWidgets('at text scale 4 the notice takes at most half of a small '
        'screen and Retry stays reachable', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      tester.platformDispatcher.textScaleFactorTestValue = 4;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final container = await pump(tester);
      await publish(container, tester);
      expect(tester.takeException(), isNull);
      final banner = find.ancestor(
        of: find.text(_text),
        matching: find.byType(Material),
      );
      final height = tester.getSize(banner.first).height;
      expect(height, lessThanOrEqualTo(568 / 2));
      // The whole text is laid out, to be scrolled to, rather than cut off.
      expect(tester.getSize(find.text(_text)).height, greaterThan(height));
      final scroll = tester.state<ScrollableState>(
        find.descendant(of: banner.first, matching: find.byType(Scrollable)),
      );
      expect(scroll.position.maxScrollExtent, greaterThan(0));
      final retry = find.widgetWithText(TextButton, 'Retry');
      expect(reachable(tester, retry), isTrue);
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
    });

    testWidgets('on a small screen at text scale 2, nothing overflows and '
        'Retry and the bottom controls stay reachable', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 568);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final container = await pump(tester, app: const _BottomControls());
      await publish(container, tester);
      expect(tester.takeException(), isNull);
      final retry = find.widgetWithText(TextButton, 'Retry');
      expect(reachable(tester, retry), isTrue);
      expect(reachable(tester, find.byType(FloatingActionButton)), isTrue);
      expect(
        reachable(tester, find.widgetWithText(FilledButton, 'Save')),
        isTrue,
      );
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('shows the notice over the app without resetting the app, '
        'and Retry clears the account', (tester) async {
      final container = await pump(tester);
      await tester.tap(find.text('Count 0'));
      await tester.pump();
      expect(find.text('Count 1'), findsOneWidget);
      expect(find.text(_text), findsNothing);

      fakes.preferences.deleteError = StateError('storage unavailable');
      await container
          .read(deletedAccountCleanupNoticeProvider)
          .cleanUp(a, recorded: false);
      await tester.pump();
      expect(find.text(_text), findsOneWidget);
      expect(find.text('Count 1'), findsOneWidget);

      fakes.preferences.deleteError = null;
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
      expect(find.text('Count 1'), findsOneWidget);
      expect(fakes.preferences.values, {b: 'EUR'});
    });

    testWidgets('Retry is disabled while a retry runs', (tester) async {
      final container = await pump(tester);
      fakes.preferences.deleteError = StateError('storage unavailable');
      await container
          .read(deletedAccountCleanupNoticeProvider)
          .cleanUp(a, recorded: false);
      await tester.pump();
      fakes.preferences.deleteError = null;
      final hold = fakes.preferences.holdDelete = Completer<void>();
      await tester.tap(find.widgetWithText(TextButton, 'Retry'));
      await tester.pump();
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, 'Retry'))
            .onPressed,
        isNull,
      );
      hold.complete();
      await tester.pumpAndSettle();
      expect(find.text(_text), findsNothing);
    });
  });
}

class _Counter extends StatefulWidget {
  const _Counter();
  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  var _count = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
    body: Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          TextButton(
            onPressed: () => setState(() => _count++),
            child: Text('Count $_count'),
          ),
          TextButton(
            onPressed: () => Navigator.of(
              context,
            ).push(MaterialPageRoute<void>(builder: (_) => const _Details())),
            child: const Text('Open'),
          ),
        ],
      ),
    ),
  );
}

class _Details extends StatefulWidget {
  const _Details();
  @override
  State<_Details> createState() => _DetailsState();
}

class _DetailsState extends State<_Details> {
  var _count = 0;
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(),
    body: Center(
      child: TextButton(
        onPressed: () => setState(() => _count++),
        child: Text('Details $_count'),
      ),
    ),
  );
}

/// A screen with an extended floating action button and a full-width
/// button at the bottom, as the app's list and form screens have.
class _BottomControls extends StatefulWidget {
  const _BottomControls();
  @override
  State<_BottomControls> createState() => _BottomControlsState();
}

class _BottomControlsState extends State<_BottomControls> {
  var _added = 0;
  var _saved = 0;
  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: Center(child: Text('Added $_added, saved $_saved')),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => setState(() => _added++),
        label: const Text('Add'),
      ),
      bottomNavigationBar: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(8),
          child: FilledButton(
            onPressed: () => setState(() => _saved++),
            child: const Text('Save'),
          ),
        ),
      ),
    ),
  );
}
