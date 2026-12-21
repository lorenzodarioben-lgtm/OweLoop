import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';

import '../theme/app_theme.dart';
import 'deleted_account_cleanup.dart';

const deletedAccountCleanupNoticeText =
    "This device may still hold the deleted account's local data.";

/// Deleted accounts whose local data this device may still hold with
/// nothing to retry its removal: the cleanup record could not be written and
/// the cleanup that followed did not finish. Kept in memory for the life of
/// the process, whatever session is current.
class DeletedAccountCleanupNotice extends ChangeNotifier {
  DeletedAccountCleanupNotice(this.cleanup);
  final DeletedAccountCleanup cleanup;

  final Set<String> _accounts = {};
  bool _retrying = false;

  Set<String> get accounts => Set.unmodifiable(_accounts);
  bool get retrying => _retrying;

  /// Runs the cleanup of [accountId], whose deletion the server confirmed
  /// and whose record [recorded] says was written. If it was not, and the
  /// cleanup does not finish, publishes the account. Never throws.
  Future<void> cleanUp(String accountId, {required bool recorded}) async {
    final cleared = await cleanup.run(accountId);
    if (!recorded && !cleared && _accounts.add(accountId)) notifyListeners();
  }

  /// Records and clears each published account again, each with its own
  /// keys whatever session is current. An account stays published until its
  /// cleanup finishes. Never throws.
  Future<void> retry() async {
    if (_retrying || _accounts.isEmpty) return;
    _retrying = true;
    notifyListeners();
    try {
      for (final accountId in _accounts.toList()) {
        await cleanup.record(accountId);
        if (await cleanup.run(accountId)) _accounts.remove(accountId);
      }
    } finally {
      _retrying = false;
      notifyListeners();
    }
  }
}

/// Not tied to the session, so it survives the sign-out that follows a
/// deletion.
final deletedAccountCleanupNoticeProvider =
    ChangeNotifierProvider<DeletedAccountCleanupNotice>(
      (ref) =>
          DeletedAccountCleanupNotice(ref.watch(deletedAccountCleanupProvider)),
    );

/// Shows [DeletedAccountCleanupNotice] below [child], the app, on every
/// screen. While the notice shows, the app is laid out in the space above it,
/// without the bottom inset the notice's own safe area takes, so the app's
/// bottom controls stay visible and tappable. Above its safe area the notice
/// is at most half the screen tall, its text scrolling, so Retry stays
/// reachable. It sits above the app's [MaterialApp], so it supplies its own
/// direction, theme and material. The app stays the first child of the same
/// column whether the notice is shown or not, so showing it never resets the
/// app's state.
class DeletedAccountCleanupNoticeHost extends ConsumerWidget {
  const DeletedAccountCleanupNoticeHost({required this.child, super.key});
  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notice = ref.watch(deletedAccountCleanupNoticeProvider);
    final shown = notice.accounts.isNotEmpty;
    final media = MediaQuery.of(context);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: MediaQuery(
              data: shown ? media.removePadding(removeBottom: true) : media,
              child: child,
            ),
          ),
          if (shown)
            Theme(
              data: appTheme,
              child: Material(
                elevation: 6,
                child: SafeArea(
                  top: false,
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: media.size.height / 2,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: SingleChildScrollView(
                              child: Semantics(
                                liveRegion: true,
                                child: const Text(
                                  deletedAccountCleanupNoticeText,
                                ),
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: notice.retrying ? null : notice.retry,
                            child: const Text('Retry'),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
