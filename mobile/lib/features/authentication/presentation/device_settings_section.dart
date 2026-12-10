import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../data/device_preferences.dart';
import '../state/authentication_providers.dart';
import '../../groups/validation/group_validators.dart';
import '../../expenses/data/expense_draft_store.dart';
import '../../expenses/presentation/session_bound_dialog.dart';
import '../../../core/operations/export_sharing.dart';
import 'authenticated_dialog.dart';

class DeviceSettingsSection extends ConsumerStatefulWidget {
  const DeviceSettingsSection({super.key});
  @override
  ConsumerState<DeviceSettingsSection> createState() =>
      _DeviceSettingsSectionState();
}

class _DeviceSettingsSectionState extends ConsumerState<DeviceSettingsSection> {
  String? _account, _currency, _message;
  bool _busy = false;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    ref.listenManual(
      authenticationControllerProvider.select(
        (controller) => controller.state.user?.id,
      ),
      (_, id) => _load(id),
      fireImmediately: true,
    );
  }

  Future<void> _load(String? id) async {
    final generation = ++_generation;
    _account = id;
    _busy = false;
    _currency = null;
    _message = null;
    if (id == null) return;
    try {
      final currency = await ref
          .read(devicePreferencesProvider)
          .defaultCurrency(id);
      if (mounted && generation == _generation) {
        setState(() => _currency = currency);
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(
          () => _message =
              'Device preferences could not load. Choose a currency manually when creating a group.',
        );
      }
    }
  }

  /// [built] is the session the menu was rendered in; a choice delivered
  /// after a change, including A to B to A, is refused.
  Future<void> _currencyChanged(Object? built, String? value) async {
    final account = _account;
    if (account == null ||
        _busy ||
        !ref.read(authenticationControllerProvider).isCurrentSession(built)) {
      return;
    }
    final generation = _generation;
    setState(() => _busy = true);
    try {
      await ref
          .read(devicePreferencesProvider)
          .setDefaultCurrency(account, value);
      if (mounted && generation == _generation) {
        setState(() {
          _currency = value;
          _message = 'Default currency saved on this device.';
        });
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(
          () => _message = 'The preference could not be saved. Please retry.',
        );
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  /// [built] is the session the opener was rendered in. A tap delivered after
  /// a change but before the redraw, including A to B to A, is refused, and
  /// the dialog closes if the session changes while it is open.
  Future<void> _clear(Object? built, {required bool drafts}) async {
    final auth = ref.read(authenticationControllerProvider);
    final account = _account;
    if (account == null || _busy || !auth.isCurrentSession(built)) return;
    final confirmed = await showAuthenticatedDialog<bool>(
      context: context,
      auth: auth,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          drafts ? 'Clear unsent drafts?' : 'Clear temporary exports?',
        ),
        content: Text(
          drafts
              ? 'Only unsent expense drafts for this account are removed. Pending financial submissions are preserved.'
              : 'Only private temporary export files for this account are removed. Pending submissions and shared ledgers are preserved.',
        ),
        actions: [
          TextButton(
            onPressed: () => popDialog(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => popDialog(dialogContext, true),
            child: const Text('Clear'),
          ),
        ],
      ),
    );
    if (confirmed != true ||
        !mounted ||
        !auth.isCurrentSession(built) ||
        _account != account) {
      return;
    }
    final generation = _generation;
    setState(() => _busy = true);
    try {
      if (drafts) {
        await ref.read(expenseDraftStoreProvider).deleteAccount(account);
      } else {
        await ref.read(exportSharingProvider).clearAccount(account);
      }
      if (mounted && generation == _generation) {
        setState(
          () => _message = drafts
              ? 'Unsent drafts cleared. Pending submissions remain saved.'
              : 'Temporary export files cleared.',
        );
      }
    } catch (_) {
      if (mounted && generation == _generation) {
        setState(
          () => _message = 'Local cleanup could not complete. Please retry.',
        );
      }
    } finally {
      if (mounted && generation == _generation) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final built = ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text('Device settings'),
        const Text(
          'These preferences apply to this account on this device and are not synchronized.',
        ),
        DropdownButtonFormField<String>(
          // The session token remounts the field, closing a menu opened in an
          // earlier session even when account and currency are unchanged.
          key: ValueKey((built, _account, _currency)),
          initialValue: _currency,
          decoration: const InputDecoration(
            labelText: 'Default currency for new groups',
          ),
          items: [
            const DropdownMenuItem(
              value: null,
              child: Text('Choose each time'),
            ),
            for (final code in GroupValidators.supportedCurrencies)
              DropdownMenuItem(value: code, child: Text(code)),
          ],
          onChanged: _busy ? null : (value) => _currencyChanged(built, value),
        ),
        Wrap(
          children: [
            TextButton(
              onPressed: _busy ? null : () => _clear(built, drafts: true),
              child: const Text('Clear unsent drafts'),
            ),
            TextButton(
              onPressed: _busy ? null : () => _clear(built, drafts: false),
              child: const Text('Clear temporary exports'),
            ),
          ],
        ),
        if (_busy) const LinearProgressIndicator(),
        if (_message != null)
          Semantics(liveRegion: true, child: Text(_message!)),
      ],
    );
  }
}
