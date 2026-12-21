import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/operations/deleted_account_cleanup_notice.dart';
import 'app_bootstrap.dart';

/// The widget `main` runs once the environment and Supabase are ready:
/// [container], the app's provider container, and the deleted-account
/// notice over [app].
Widget appRoot({
  required ProviderContainer container,
  Widget app = const OweLoopBootstrap(),
}) => UncontrolledProviderScope(
  container: container,
  child: DeletedAccountCleanupNoticeHost(child: app),
);
