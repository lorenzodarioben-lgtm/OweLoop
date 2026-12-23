import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/notifications/notifications.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_fakes.dart';

class TestNotifications implements NotificationsRepository {
  Completer<NotificationPage>? delayed;
  List<NotificationPage> pages = [];
  final List<String> marked = [];
  @override
  Future<NotificationPage> load({
    DateTime? beforeAt,
    String? beforeKey,
    bool unreadOnly = false,
  }) async => delayed != null ? delayed!.future : pages.removeAt(0);
  @override
  Future<void> markRead(String key) async {
    marked.add(key);
  }
}

/// Records the unread-only filter each load asks for.
class FilterNotifications extends TestNotifications {
  final requested = <bool>[];
  @override
  Future<NotificationPage> load({
    DateTime? beforeAt,
    String? beforeKey,
    bool unreadOnly = false,
  }) async {
    requested.add(unreadOnly);
    return const NotificationPage([]);
  }
}

AppNotification item(String key) => AppNotification(
  key: key,
  groupId: 'group',
  groupName: 'Shared group',
  kind: 'expense_posted',
  at: DateTime.utc(2026),
  isRead: false,
  expenseId: 'expense',
);
void main() {
  test(
    'inbox deduplicates cursor overlaps and persists explicit read state',
    () async {
      final repository = TestNotifications()
        ..pages = [
          NotificationPage(
            [item('a')],
            nextAt: DateTime.utc(2026),
            nextKey: 'a',
          ),
          NotificationPage([item('a'), item('b')]),
        ];
      final controller = NotificationsController(repository);
      await controller.load();
      await controller.load(more: true);
      expect(controller.items.map((value) => value.key), ['a', 'b']);
      await controller.markRead('a');
      expect(repository.marked, ['a']);
      expect(controller.items.first.isRead, isTrue);
      controller.dispose();
    },
  );
  test('account clear discards delayed private results', () async {
    final repository = TestNotifications()
      ..delayed = Completer<NotificationPage>();
    final controller = NotificationsController(repository);
    final pending = controller.load();
    controller.clear();
    repository.delayed!.complete(NotificationPage([item('private')]));
    await pending;
    expect(controller.items, isEmpty);
    expect(controller.loading, isFalse);
    controller.dispose();
  });
  test('account clear resets the unread filter before it notifies', () async {
    final repository = FilterNotifications();
    final controller = NotificationsController(repository);
    await controller.filter(true);
    expect(controller.unreadOnly, isTrue);
    final shown = <bool>[];
    controller.addListener(() => shown.add(controller.unreadOnly));
    controller.clear();
    expect(shown, [false]);
    await controller.load();
    expect(repository.requested, [true, false]);
    controller.dispose();
  });
  test(
    'a new account loads without the unread filter of the last one',
    () async {
      final session = Session();
      final repository = FilterNotifications();
      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(session.auth),
          profileRepositoryProvider.overrideWithValue(session.profiles),
          notificationsRepositoryProvider.overrideWithValue(repository),
        ],
      );
      addTearDown(container.dispose);
      container.listen(notificationsControllerProvider, (_, _) {});
      await pumpEventQueue();
      final auth = container.read(authenticationControllerProvider);
      expect(auth.state.user?.id, testUser.id);
      final controller = container.read(notificationsControllerProvider);
      await controller.filter(true);
      expect(repository.requested.last, isTrue);

      repository.requested.clear();
      session.emitNow(SessionChange.switchAccount);
      await pumpEventQueue();
      expect(auth.state.user?.id, otherUser.id);
      expect(container.read(notificationsControllerProvider), same(controller));
      expect(repository.requested, [false]);
      expect(controller.unreadOnly, isFalse);
    },
  );
}
