import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../authentication/state/authentication_providers.dart';

/// Closes the page [context] belongs to when the authenticated session
/// changes, including a change that returns to the same account.
///
/// [onChange] runs in the listener, so the page can refuse a tap delivered
/// before the next frame. The page and every route above it, such as an open
/// menu or dialog, are popped after that frame; the page beneath it stays. A
/// page the router already removed, as a sign-out redirect does, is left.
/// Call it from a build method.
void closeOnSessionChange(
  WidgetRef ref,
  BuildContext context,
  VoidCallback onChange,
) => ref.listen<Object?>(
  authenticationControllerProvider.select(
    (value) => value.authenticatedSession,
  ),
  (previous, next) {
    onChange();
    final page = ModalRoute.of(context);
    closePageAfterFrame(() => page);
  },
);

/// After the next frame, pops the page [page] returns and every route above
/// it, keeping the page beneath. A page no longer active is left.
void closePageAfterFrame(ModalRoute<Object?>? Function() page) =>
    WidgetsBinding.instance
      ..addPostFrameCallback((_) {
        final route = page();
        final navigator = route?.navigator;
        if (route == null || navigator == null || !route.isActive) return;
        navigator.popUntil((other) => other == route);
        if (route.isCurrent && !route.isFirst) navigator.pop();
      })
      ..scheduleFrame();

final _bound = Expando<Object>();

/// Records that [extra], a route argument, was chosen in the current
/// authenticated session. Call it at the push, or in the build that renders
/// the opener so a tap delivered after a session change finds it stale.
/// Binding is keyed on object identity, so [extra] must be an instance that
/// is not shared across sessions.
T bindToSession<T extends Object>(WidgetRef ref, T extra) {
  _bound[extra] = ref
      .read(authenticationControllerProvider)
      .authenticatedSession;
  return extra;
}

/// Whether the route argument [extra] must not be used in the current
/// session: it was never bound by [bindToSession], or it was bound in a
/// session that is no longer current, including after a change back to the
/// same account or a replaced authentication controller. A null [extra] is
/// not stale.
bool isStaleRouteExtra(WidgetRef ref, Object? extra) =>
    extra != null &&
    !ref.read(authenticationControllerProvider).isCurrentSession(_bound[extra]);

/// Whether [page] was opened with a route argument [extra] that
/// [isStaleRouteExtra] finds stale. If so, [page]'s route is closed after the
/// next frame, as [closePageAfterFrame] does. Call it from `initState`; a
/// page that gets true should render nothing from [extra].
bool closeIfStaleRouteExtra(ConsumerState page, Object? extra) {
  final stale = isStaleRouteExtra(page.ref, extra);
  if (stale) {
    closePageAfterFrame(
      () => page.mounted ? ModalRoute.of(page.context) : null,
    );
  }
  return stale;
}

/// Pops [dialogContext]'s own route only while it is the current route, so a
/// tap on a dialog already dismissed cannot pop the page beneath it.
void popDialog<T>(BuildContext dialogContext, [T? result]) {
  if (ModalRoute.of(dialogContext)?.isCurrent ?? false) {
    Navigator.pop(dialogContext, result);
  }
}
