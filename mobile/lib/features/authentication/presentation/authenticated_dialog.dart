import 'dart:async';

import 'package:flutter/material.dart';

import '../state/authentication_controller.dart';

Future<T?> showAuthenticatedDialog<T>({
  required BuildContext context,
  required AuthenticationController auth,
  required WidgetBuilder builder,
}) async {
  final session = auth.authenticatedSession;
  if (session == null) return null;

  final navigator = Navigator.of(context, rootNavigator: true);
  final route = DialogRoute<T>(
    context: context,
    builder: builder,
    themes: InheritedTheme.capture(from: context, to: navigator.context),
    barrierColor: DialogTheme.of(context).barrierColor ?? Colors.black54,
    traversalEdgeBehavior: TraversalEdgeBehavior.closedLoop,
  );

  void dismissAfterSessionChange() {
    if (auth.isCurrentSession(session)) return;
    // Auth can notify while the navigator is updating. Remove only this route.
    scheduleMicrotask(() {
      if (route.isActive) route.navigator?.removeRoute(route);
    });
  }

  auth.addListener(dismissAfterSessionChange);
  try {
    final result = await navigator.push<T>(route);
    return auth.isCurrentSession(session) ? result : null;
  } finally {
    auth.removeListener(dismissAfterSessionChange);
  }
}
