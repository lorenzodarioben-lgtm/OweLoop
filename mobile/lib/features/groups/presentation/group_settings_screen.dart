import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router.dart';
import '../../authentication/presentation/authenticated_dialog.dart';
import '../../authentication/state/authentication_providers.dart';
import '../../expenses/presentation/session_bound_dialog.dart';
import '../../guest_claims/presentation/guest_claim_dialog.dart';
import '../../guest_claims/presentation/group_guest_claims_section.dart';
import '../../invitations/presentation/group_invitations_section.dart';
import '../domain/group_models.dart';
import '../state/groups_providers.dart';
import '../state/groups_controller.dart';
import '../state/groups_state.dart';
import '../validation/group_validators.dart';

final groupLifecycleProvider = FutureProvider.autoDispose
    .family<List<Map<String, dynamic>>, String>((ref, id) {
      ref.watch(groupDetailControllerProvider(id));
      return ref.watch(groupsRepositoryProvider).loadLifecycleEvents(id);
    });

enum _MemberAction { claim, promote, demote, transfer, remove }

class GroupSettingsScreen extends ConsumerStatefulWidget {
  const GroupSettingsScreen({required this.groupId, super.key});

  final String groupId;

  @override
  ConsumerState<GroupSettingsScreen> createState() =>
      _GroupSettingsScreenState();
}

class _GroupSettingsScreenState extends ConsumerState<GroupSettingsScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameController = TextEditingController();
  bool _initialized = false;
  Object? _built;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  void _initialize(AppGroup group) {
    if (_initialized) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _initialized) return;
      setState(() {
        _nameController.text = group.name;
        _initialized = true;
      });
    });
  }

  /// Whether the session this page was last built in is still current. A tap
  /// delivered after a change, before the next frame rebuilds the page, is
  /// refused.
  bool _builtSessionIsCurrent() =>
      ref.read(authenticationControllerProvider).isCurrentSession(_built);

  Future<void> _rename(GroupDetailController controller) async {
    if (!_builtSessionIsCurrent()) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    await controller.rename(GroupRenameInput(name: _nameController.text));
  }

  /// Shows a confirmation bound to the current session. True only when it
  /// was confirmed and that session is still current; the dialog closes when
  /// the session ends.
  Future<bool> _confirm({
    required String title,
    required String message,
    required String confirm,
  }) async {
    if (!_builtSessionIsCurrent()) return false;
    final auth = ref.read(authenticationControllerProvider);
    final session = auth.authenticatedSession;
    final confirmed = await showAuthenticatedDialog<bool>(
      context: context,
      auth: auth,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => popDialog(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => popDialog(dialogContext, true),
            child: Text(confirm),
          ),
        ],
      ),
    );
    // showAuthenticatedDialog already yields null after a change; this
    // recheck is kept as defence in depth.
    return confirmed == true && mounted && auth.isCurrentSession(session);
  }

  /// Whether [session] is still the authenticated session and this page is
  /// still mounted. Checked after every await of an archive or reopen, so a
  /// completion that lands after a change neither refreshes nor navigates.
  bool _stillIn(Object? session) =>
      mounted &&
      ref.read(authenticationControllerProvider).isCurrentSession(session);

  Future<void> _archive(GroupDetailController controller) async {
    // _confirm refuses unless this is the session the page was built in.
    final session = ref
        .read(authenticationControllerProvider)
        .authenticatedSession;
    final confirmed = await _confirm(
      title: 'Archive group?',
      message:
          'History stays visible, but no new expenses, settlements, or member changes can be made.',
      confirm: 'Archive group',
    );
    if (!confirmed || !await controller.archive() || !_stillIn(session)) {
      return;
    }
    await ref.read(groupsControllerProvider).refresh();
    if (mounted && _stillIn(session)) context.go(AppRoutes.home);
  }

  Future<void> _reopen(GroupDetailController controller) async {
    final session = ref
        .read(authenticationControllerProvider)
        .authenticatedSession;
    final confirmed = await _confirm(
      title: 'Reopen group?',
      message:
          'Balances and history stay unchanged. Members can record external settlements and new expenses again. This action is audited.',
      confirm: 'Reopen group',
    );
    if (!confirmed || !await controller.reopen() || !_stillIn(session)) {
      return;
    }
    ref.invalidate(groupLifecycleProvider(widget.groupId));
    await ref.read(groupsControllerProvider).refresh();
  }

  Future<void> _memberAction(
    GroupDetailController controller,
    GroupMember member,
    _MemberAction action,
  ) async {
    if (!_builtSessionIsCurrent()) return;
    switch (action) {
      case _MemberAction.remove:
        final confirmed = await _confirm(
          title: 'Remove ${member.displayName}?',
          message:
              'Their existing expenses and balances will remain in the group history.',
          confirm: 'Remove member',
        );
        if (confirmed) await controller.removeMember(member.id);
      case _MemberAction.promote:
        await controller.setMemberRole(member.id, GroupRole.admin);
      case _MemberAction.demote:
        await controller.setMemberRole(member.id, GroupRole.member);
      case _MemberAction.transfer:
        final confirmed = await _confirm(
          title: 'Transfer ownership to ${member.displayName}?',
          message:
              'You will become an administrator. The new owner will manage the group from then on.',
          confirm: 'Transfer ownership',
        );
        if (confirmed) await controller.transferOwnership(member.id);
      case _MemberAction.claim:
        await showAuthenticatedDialog<void>(
          context: context,
          auth: ref.read(authenticationControllerProvider),
          builder: (_) =>
              GuestClaimDialog(groupId: widget.groupId, guest: member),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    final state = ref
        .watch(groupDetailControllerProvider(widget.groupId))
        .state;
    final controller = ref.read(groupDetailControllerProvider(widget.groupId));
    _built = ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Group settings')),
      body: SafeArea(
        top: false,
        child: switch (state.status) {
          GroupDetailStatus.loading => const Center(
            child: CircularProgressIndicator(),
          ),
          GroupDetailStatus.unavailable => _SettingsMessage(
            message: 'This group is unavailable.',
            onRetry: controller.load,
          ),
          GroupDetailStatus.error => _SettingsMessage(
            message:
                state.errorMessage ?? 'Check your connection and try again.',
            onRetry: controller.load,
          ),
          GroupDetailStatus.ready => _SettingsContent(
            state: state,
            session: _built,
            controller: controller,
            formKey: _formKey,
            nameController: _nameController,
            onReady: _initialize,
            onRename: _rename,
            onArchive: _archive,
            onReopen: _reopen,
            onMemberAction: _memberAction,
          ),
        },
      ),
    );
  }
}

class _SettingsContent extends StatelessWidget {
  const _SettingsContent({
    required this.state,
    required this.session,
    required this.controller,
    required this.formKey,
    required this.nameController,
    required this.onReady,
    required this.onRename,
    required this.onArchive,
    required this.onReopen,
    required this.onMemberAction,
  });

  final GroupDetailState state;

  /// The session the page was built in.
  final Object? session;
  final GroupDetailController controller;
  final GlobalKey<FormState> formKey;
  final TextEditingController nameController;
  final ValueChanged<AppGroup> onReady;
  final Future<void> Function(GroupDetailController) onRename;
  final Future<void> Function(GroupDetailController) onArchive;
  final Future<void> Function(GroupDetailController) onReopen;
  final Future<void> Function(GroupDetailController, GroupMember, _MemberAction)
  onMemberAction;

  @override
  Widget build(BuildContext context) {
    final group = state.group!;
    onReady(group);
    final isOwner = group.currentUserRole == GroupRole.owner;
    final canManage =
        group.currentUserRole != GroupRole.member && !group.isArchived;
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 24, 20, 40),
      children: [
        Text('Group details', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text('Currency: ${group.currencyCode} - fixed for this group'),
        const SizedBox(height: 16),
        if (state.errorMessage case final message?) ...[
          Text(
            message,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
          const SizedBox(height: 12),
        ],
        Form(
          key: formKey,
          child: Row(
            children: [
              Expanded(
                child: TextFormField(
                  controller: nameController,
                  decoration: const InputDecoration(labelText: 'Group name'),
                  validator: GroupValidators.groupName,
                  enabled: canManage && !state.isManaging,
                ),
              ),
              const SizedBox(width: 12),
              FilledButton(
                onPressed: canManage && !state.isManaging
                    ? () => onRename(controller)
                    : null,
                child: const Text('Save'),
              ),
            ],
          ),
        ),
        const SizedBox(height: 32),
        Text('Members', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        for (final member in state.members)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: CircleAvatar(
              child: Text(member.displayName.characters.first.toUpperCase()),
            ),
            title: Text(member.displayName),
            subtitle: Text(member.isGuest ? 'Guest' : member.role.label),
            trailing: canManage && member.role != GroupRole.owner
                ? PopupMenuButton<_MemberAction>(
                    // The session token, member id and every input the item
                    // list reads remount the button, so a menu opened in an
                    // earlier session, on a row another member has since
                    // moved into, or before a role, claim or ownership change
                    // completes without a callback.
                    key: ValueKey((
                      session,
                      member.id,
                      member.role,
                      member.isGuest,
                      isOwner,
                    )),
                    onSelected: (action) =>
                        onMemberAction(controller, member, action),
                    itemBuilder: (_) => [
                      if (member.isGuest)
                        const PopupMenuItem(
                          value: _MemberAction.claim,
                          child: Text('Request account claim'),
                        ),
                      if (isOwner &&
                          !member.isGuest &&
                          member.role == GroupRole.member)
                        const PopupMenuItem(
                          value: _MemberAction.promote,
                          child: Text('Make admin'),
                        ),
                      if (isOwner && member.role == GroupRole.admin)
                        const PopupMenuItem(
                          value: _MemberAction.demote,
                          child: Text('Remove admin role'),
                        ),
                      if (isOwner && !member.isGuest)
                        const PopupMenuItem(
                          value: _MemberAction.transfer,
                          child: Text('Transfer ownership'),
                        ),
                      const PopupMenuItem(
                        value: _MemberAction.remove,
                        child: Text('Remove member'),
                      ),
                    ],
                  )
                : null,
          ),
        if (canManage) ...[
          const SizedBox(height: 32),
          GroupInvitationsSection(groupId: group.id),
          const SizedBox(height: 32),
          GroupGuestClaimsSection(groupId: group.id),
        ],
        const SizedBox(height: 32),
        Text('Archive', style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(
          group.isArchived
              ? 'This group is archived. The owner can reopen it to resolve outstanding balances. If there is no registered owner, contact support for audited recovery to an existing member.'
              : 'Archiving preserves all history and stops future financial and membership changes.',
        ),
        const SizedBox(height: 12),
        if (!group.isArchived)
          Semantics(
            button: true,
            label: 'Archive group and make its history read only',
            child: FilledButton.tonalIcon(
              onPressed: canManage && !state.isManaging
                  ? () => onArchive(controller)
                  : null,
              icon: const Icon(Icons.archive_outlined),
              label: const Text('Archive group'),
            ),
          ),
        if (group.isArchived && isOwner)
          FilledButton(
            onPressed: state.isManaging ? null : () => onReopen(controller),
            child: const Text('Reopen group'),
          ),
        const SizedBox(height: 24),
        const Text('Recent group lifecycle history'),
        _LifecycleHistory(groupId: group.id),
      ],
    );
  }
}

class _LifecycleHistory extends ConsumerWidget {
  const _LifecycleHistory({required this.groupId});
  final String groupId;
  @override
  Widget build(BuildContext context, WidgetRef ref) => ref
      .watch(groupLifecycleProvider(groupId))
      .when(
        loading: () => const LinearProgressIndicator(),
        error: (_, _) => TextButton(
          onPressed: () => ref.invalidate(groupLifecycleProvider(groupId)),
          child: const Text('Retry group history'),
        ),
        data: (events) => Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (events.isEmpty)
              const Text('No recorded lifecycle changes yet.'),
            for (final event in events)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(switch (event['event_type']) {
                  'archived' => 'Group archived',
                  'reopened' => 'Group reopened',
                  _ => 'Ownerless group recovered by operator',
                }),
                subtitle: Text(
                  '${event['created_at']}\n${event['reason'] ?? ''}',
                ),
              ),
          ],
        ),
      );
}

class _SettingsMessage extends StatelessWidget {
  const _SettingsMessage({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          onPressed: onRetry,
          icon: const Icon(Icons.refresh),
          label: const Text('Try again'),
        ),
      ],
    ),
  );
}
