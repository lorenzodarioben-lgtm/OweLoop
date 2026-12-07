import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../authentication/presentation/authenticated_dialog.dart';
import '../../authentication/state/authentication_providers.dart';
import '../../expenses/presentation/session_bound_dialog.dart';
import '../domain/invitation_models.dart';
import '../state/invitations_providers.dart';
import '../state/invitations_state.dart';
import '../validation/invitation_validators.dart';

class GroupInvitationsSection extends ConsumerStatefulWidget {
  const GroupInvitationsSection({required this.groupId, super.key});

  final String groupId;

  @override
  ConsumerState<GroupInvitationsSection> createState() =>
      _GroupInvitationsSectionState();
}

class _GroupInvitationsSectionState
    extends ConsumerState<GroupInvitationsSection> {
  final _formKey = GlobalKey<FormState>();
  final _emailController = TextEditingController();

  /// The session this section was last built in.
  Object? _built;

  /// Whether [_built] is still current. A tap delivered after a change,
  /// before the next frame rebuilds the section, is refused.
  bool _builtSessionIsCurrent() =>
      ref.read(authenticationControllerProvider).isCurrentSession(_built);

  @override
  void dispose() {
    _emailController.dispose();
    super.dispose();
  }

  Future<void> _create() async {
    if (!_builtSessionIsCurrent()) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    final created = await ref
        .read(groupInvitationsControllerProvider(widget.groupId))
        .create(GroupInvitationInput(email: _emailController.text));
    if (created && mounted) {
      _emailController.clear();
    }
  }

  Future<void> _revoke(String invitationId, String email) async {
    if (!_builtSessionIsCurrent()) return;
    final auth = ref.read(authenticationControllerProvider);
    final session = auth.authenticatedSession;
    final confirmed = await showAuthenticatedDialog<bool>(
      context: context,
      auth: auth,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Revoke invitation?'),
        content: Text('This will remove the pending invitation for $email.'),
        actions: [
          TextButton(
            onPressed: () => popDialog(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => popDialog(dialogContext, true),
            child: const Text('Revoke invitation'),
          ),
        ],
      ),
    );
    // showAuthenticatedDialog already yields null after a change; this
    // recheck is kept as defence in depth.
    if (confirmed == true && mounted && auth.isCurrentSession(session)) {
      await ref
          .read(groupInvitationsControllerProvider(widget.groupId))
          .revoke(invitationId);
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref
        .watch(groupInvitationsControllerProvider(widget.groupId))
        .state;
    final controller = ref.read(
      groupInvitationsControllerProvider(widget.groupId),
    );
    final localizations = MaterialLocalizations.of(context);
    _built = ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Invite registered member',
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        const Text(
          'Enter the email they already use for OweLoop. Requests do not confirm whether an account exists. If they register later, revoke the old request and send it again. Accepted invitations always join as a member.',
        ),
        const SizedBox(height: 16),
        Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextFormField(
                key: const Key('group-invitation-email-input'),
                controller: _emailController,
                keyboardType: TextInputType.emailAddress,
                autofillHints: const [AutofillHints.email],
                enabled:
                    !state.isCreating && state.revokingInvitationId == null,
                decoration: const InputDecoration(
                  labelText: 'Registered email',
                ),
                validator: InvitationValidators.email,
                onFieldSubmitted: (_) => _create(),
              ),
              const SizedBox(height: 12),
              FilledButton.icon(
                key: const Key('create-group-invitation-button'),
                onPressed:
                    state.isCreating || state.revokingInvitationId != null
                    ? null
                    : _create,
                icon: state.isCreating
                    ? const SizedBox(
                        height: 18,
                        width: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.person_add_alt_1_outlined),
                label: const Text('Send invitation'),
              ),
            ],
          ),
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
        const SizedBox(height: 24),
        Row(
          children: [
            Text(
              'Pending invitations',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            const Spacer(),
            IconButton(
              tooltip: 'Refresh invitations',
              onPressed: state.isCreating || state.revokingInvitationId != null
                  ? null
                  : controller.load,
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
        if (state.status == GroupInvitationsStatus.loading)
          const Padding(
            padding: EdgeInsets.all(12),
            child: Center(child: CircularProgressIndicator()),
          )
        else if (state.invitations.isEmpty)
          const Text('There are no pending invitations for this group.')
        else
          for (final invitation in state.invitations)
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(invitation.recipientEmail),
              subtitle: Text(
                'Expires ${localizations.formatMediumDate(invitation.expiresAt.toLocal())}',
              ),
              trailing: TextButton(
                onPressed:
                    state.revokingInvitationId != null || state.isCreating
                    ? null
                    : () => _revoke(invitation.id, invitation.recipientEmail),
                child: state.revokingInvitationId == invitation.id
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
