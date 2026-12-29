import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../expenses/presentation/session_bound_dialog.dart';
import '../data/account_repository.dart';
import 'authenticated_dialog.dart';
import '../state/authentication_providers.dart';
import '../validation/auth_validators.dart';
import '../../../core/operations/deleted_account_cleanup.dart';
import '../../../core/operations/deleted_account_cleanup_notice.dart';
import '../../../core/operations/export_sharing.dart';
import 'device_settings_section.dart';

class AccountScreen extends ConsumerStatefulWidget {
  const AccountScreen({super.key});
  @override
  ConsumerState<AccountScreen> createState() => _AccountScreenState();
}

class _AccountScreenState extends ConsumerState<AccountScreen> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  bool _busy = false;
  String? _message;

  /// The session this page was last built in.
  Object? _built;
  @override
  void initState() {
    super.initState();
    _name.text =
        ref.read(authenticationControllerProvider).state.profile?.displayName ??
        '';
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _export() async {
    final accountId = ref.read(authenticationControllerProvider).state.user?.id;
    if (accountId == null) return;
    setState(() => _busy = true);
    try {
      final data = await ref
          .read(accountRepositoryProvider)
          .exportPersonalData();
      // Minor-unit fields are decimal strings so tools with narrower numeric
      // ranges can import the JSON without losing financial precision.
      dynamic exact(dynamic value) {
        if (value is Map) {
          return {
            for (final entry in value.entries)
              entry.key: entry.key.toString().endsWith('_minor')
                  ? entry.value.toString()
                  : exact(entry.value),
          };
        }
        if (value is List) return value.map(exact).toList();
        return value;
      }

      final text = const JsonEncoder.withIndent('  ').convert(exact(data));
      if (mounted &&
          ref.read(authenticationControllerProvider).state.user?.id ==
              accountId) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (context) => Scaffold(
              appBar: AppBar(
                title: const Text('Personal data export'),
                actions: [
                  Builder(
                    builder: (buttonContext) => IconButton(
                      tooltip: 'Share JSON file',
                      icon: const Icon(Icons.share),
                      onPressed: () async {
                        final box =
                            buttonContext.findRenderObject()! as RenderBox;
                        try {
                          final result = await ref
                              .read(exportSharingProvider)
                              .share(
                                accountId: accountId,
                                document: ExportDocument(
                                  kind: 'personal-data',
                                  text: text,
                                  isJson: true,
                                ),
                                origin:
                                    box.localToGlobal(Offset.zero) & box.size,
                              );
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              SnackBar(
                                content: Text(shareOutcomeMessage(result)),
                              ),
                            );
                          }
                        } on ShareInProgressException {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(shareInProgressMessage),
                              ),
                            );
                          }
                        } catch (_) {
                          if (context.mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text(
                                  'Sharing could not complete. No save is confirmed.',
                                ),
                              ),
                            );
                          }
                        }
                      },
                    ),
                  ),
                  IconButton(
                    tooltip: 'Copy JSON export',
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: text));
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Export copied. Store it privately.'),
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.copy),
                  ),
                ],
              ),
              body: SingleChildScrollView(
                padding: const EdgeInsets.all(16),
                child: SelectableText(text),
              ),
            ),
          ),
        );
      }
    } catch (error) {
      if (mounted) {
        setState(
          () => _message =
              'Personal data could not be exported. Check your connection and retry.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Deletes the account of the session this page was built in. The opener,
  /// both dialogs and the step before the send are bound to that session, so
  /// a change, including a return to the same account, never deletes under
  /// another session; the repository also refuses to send unless the
  /// device's own session is still accountId's. Once the server confirms
  /// deletion, and before the device's sign-out, cleanup records
  /// accountId; it then clears only accountId's own local stores, whatever
  /// session is current, and the app is signed out if it still shows
  /// accountId, in any session. The failure message requires the same
  /// session.
  Future<void> _delete() async {
    final auth = ref.read(authenticationControllerProvider);
    if (!auth.isCurrentSession(_built)) return;
    final session = auth.authenticatedSession;
    final accountId = auth.state.user?.id;
    if (accountId == null) return;
    setState(() => _busy = true);
    try {
      final blockers = await ref
          .read(accountRepositoryProvider)
          .deletionBlockers();
      if (!mounted || !auth.isCurrentSession(session)) return;
      if (blockers.isNotEmpty) {
        setState(() {
          _busy = false;
          _message = null;
        });
        await showAuthenticatedDialog<void>(
          context: context,
          auth: auth,
          builder: (dialogContext) => AlertDialog(
            title: const Text('Resolve account blockers'),
            content: SingleChildScrollView(child: Text(blockers.join('\n\n'))),
            actions: [
              TextButton(
                onPressed: () => popDialog<void>(dialogContext),
                child: const Text('Close'),
              ),
            ],
          ),
        );
        return;
      }
      final password = await showAuthenticatedDialog<String>(
        context: context,
        auth: auth,
        builder: (_) => const _DeleteAccountDialog(),
      );
      // showAuthenticatedDialog already yields null after a change; this
      // recheck is kept as defence in depth.
      if (password == null || !mounted || !auth.isCurrentSession(session)) {
        return;
      }
      // Read before the send: a successful deletion signs this device out,
      // which can dispose this page before the cleanup below runs.
      final cleanup = ref.read(deletedAccountCleanupProvider);
      final notice = ref.read(deletedAccountCleanupNoticeProvider);
      // Only the repository's confirmation sets these, before it signs out,
      // so an unconfirmed or unknown deletion records and clears nothing.
      var confirmed = false;
      var recorded = false;
      try {
        await ref
            .read(accountRepositoryProvider)
            .deleteAccount(
              password,
              accountId: accountId,
              onDeletionConfirmed: () async {
                confirmed = true;
                recorded = await cleanup.record(accountId);
              },
            );
      } catch (_) {
        if (!confirmed) rethrow;
      }
      if (!confirmed) {
        throw const AccountOperationException('Deletion is not confirmed.');
      }
      // Deletion of accountId is confirmed. Its saved payloads are cleared
      // whatever session is current now, including none after the local
      // sign-out that follows deletion; only accountId's keys are touched.
      // A failed step is retried at the next app start if the record was
      // written; otherwise the app-wide notice offers a retry. Neither
      // throws.
      await notice.cleanUp(accountId, recorded: recorded);
      // The local sign-out may not have reached auth: it ends only
      // accountId's session, and can fail after removing it, sending no
      // event. Sign out whenever the app still shows accountId, including a
      // later session of it, but never another account.
      if (auth.state.user?.id == accountId) auth.accountDeleted();
    } catch (error) {
      if (mounted && auth.isCurrentSession(session)) {
        setState(
          () => _message =
              'Deletion is not confirmed. Check ownership, balances, your current password, and the deployed delete-account function before retrying.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authenticationControllerProvider).state;
    _built = ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Account')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            Text(auth.user?.email ?? ''),
            const SizedBox(height: 16),
            if (_message != null)
              Semantics(liveRegion: true, child: Text(_message!)),
            Form(
              key: _form,
              child: TextFormField(
                controller: _name,
                enabled: !_busy && !auth.isSubmitting,
                decoration: const InputDecoration(labelText: 'Display name'),
                validator: AuthValidators.displayName,
              ),
            ),
            FilledButton(
              onPressed: _busy || auth.isSubmitting
                  ? null
                  : () async {
                      if (!(_form.currentState?.validate() ?? false)) return;
                      await ref
                          .read(authenticationControllerProvider)
                          .completeProfile(displayName: _name.text);
                      if (mounted) {
                        setState(
                          () => _message =
                              ref
                                  .read(authenticationControllerProvider)
                                  .state
                                  .errorMessage ??
                              'Profile updated. Existing group names remain historical snapshots.',
                        );
                      }
                    },
              child: const Text('Save profile'),
            ),
            const SizedBox(height: 20),
            const DeviceSettingsSection(),
            const SizedBox(height: 20),
            OutlinedButton(
              onPressed: _busy ? null : _export,
              child: const Text('Export personal data'),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 16),
              child: Text(
                'Deleting your account removes account access and de-identifies group memberships. Shared expenses, settlements and audit history are retained. Settle balances and transfer ownership or archive owned groups first.',
              ),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _delete,
              child: const Text('Delete account'),
            ),
            if (_busy) const Center(child: CircularProgressIndicator()),
          ],
        ),
      ),
    );
  }
}

class _DeleteAccountDialog extends StatefulWidget {
  const _DeleteAccountDialog();
  @override
  State<_DeleteAccountDialog> createState() => _DeleteAccountDialogState();
}

class _DeleteAccountDialogState extends State<_DeleteAccountDialog> {
  final _password = TextEditingController();
  @override
  void dispose() {
    _password.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Delete account permanently?'),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Text(
          'Shared financial history is retained. Enter your current password to confirm account deletion.',
        ),
        TextField(
          controller: _password,
          obscureText: true,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(labelText: 'Current password'),
        ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => popDialog<String>(context),
        child: const Text('Cancel'),
      ),
      FilledButton(
        onPressed: () => popDialog(context, _password.text),
        child: const Text('Delete account'),
      ),
    ],
  );
}
