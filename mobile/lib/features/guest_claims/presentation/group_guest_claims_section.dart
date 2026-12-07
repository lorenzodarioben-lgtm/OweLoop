import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../authentication/presentation/authenticated_dialog.dart';
import '../../authentication/state/authentication_providers.dart';
import '../../expenses/presentation/session_bound_dialog.dart';
import '../state/guest_claims_providers.dart';
import '../state/guest_claims_state.dart';

class GroupGuestClaimsSection extends ConsumerWidget {
  const GroupGuestClaimsSection({required this.groupId, super.key});

  final String groupId;

  Future<void> _revoke(
    BuildContext context,
    WidgetRef ref,
    Object? built,
    String claimRequestId,
    String guestDisplayName,
  ) async {
    final auth = ref.read(authenticationControllerProvider);
    if (!auth.isCurrentSession(built)) return;
    final confirmed = await showAuthenticatedDialog<bool>(
      context: context,
      auth: auth,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke claim request?'),
        content: Text(
          'This will stop the pending account claim for $guestDisplayName.',
        ),
        actions: [
          TextButton(
            onPressed: () => popDialog(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => popDialog(dialogContext, true),
            child: const Text('Revoke request'),
          ),
        ],
      ),
    );
    // showAuthenticatedDialog already yields null after a change; this
    // recheck is kept as defence in depth.
    if (confirmed == true && context.mounted && auth.isCurrentSession(built)) {
      await ref
          .read(groupGuestClaimsControllerProvider(groupId))
          .revoke(claimRequestId);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(groupGuestClaimsControllerProvider(groupId)).state;
    final controller = ref.read(groupGuestClaimsControllerProvider(groupId));
    // The session this section was built in. A tap delivered after a change,
    // before the next frame rebuilds it, opens nothing.
    final built = ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );
    final localizations = MaterialLocalizations.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Guest account claims',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text(
          'Use “Request account claim” on a guest above. They must already have an account and explicitly accept. If they register later, revoke and resend the request.',
        ),
        if (state.errorMessage case final message?) ...[
          const SizedBox(height: 12),
          Text(
            message,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
        if (state.successMessage case final message?) ...[
          const SizedBox(height: 12),
          Text(message),
        ],
        const SizedBox(height: 16),
        Row(
          children: [
            Text(
              'Pending requests',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Refresh guest claim requests',
              onPressed: state.isBusy ? null : controller.load,
              icon: state.isRefreshing
                  ? const SizedBox(
                      height: 18,
                      width: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.refresh),
            ),
          ],
        ),
        if (state.status == GroupGuestClaimsStatus.loading)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (state.claimRequests.isEmpty)
          const Text('There are no pending guest account claims.')
        else
          for (final claimRequest in state.claimRequests)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(claimRequest.guestDisplayName),
              subtitle: Text(
                '${claimRequest.recipientEmail} · Expires ${localizations.formatMediumDate(claimRequest.expiresAt.toLocal())}',
              ),
              trailing: TextButton(
                onPressed: state.isBusy
                    ? null
                    : () => _revoke(
                        context,
                        ref,
                        built,
                        claimRequest.id,
                        claimRequest.guestDisplayName,
                      ),
                child: state.revokingClaimRequestId == claimRequest.id
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text('Revoke'),
              ),
            ),
      ],
    );
  }
}
