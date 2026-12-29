import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../app/router.dart';
import '../../../core/operations/client_operation_id.dart';
import '../../authentication/state/authentication_providers.dart';
import '../../balances/state/balances_providers.dart';
import '../../expenses/domain/exact_money.dart';
import '../../expenses/presentation/session_bound_dialog.dart';
import '../../expenses/validation/expense_validators.dart';
import '../../groups/domain/group_models.dart';
import '../../groups/state/groups_providers.dart';
import '../../groups/state/groups_state.dart';
import '../domain/settlement_models.dart';
import '../state/settlements_providers.dart';

class RecordSettlementScreen extends StatelessWidget {
  const RecordSettlementScreen({required this.groupId, this.draft, super.key});

  final String groupId;
  final SettlementDraft? draft;

  /// The router keeps this page when only the group in its path changes. The
  /// key starts a new form then: one group's entries and operation ID must
  /// never be sent for another.
  @override
  Widget build(BuildContext context) =>
      _GroupSettlement(key: ValueKey(groupId), groupId: groupId, draft: draft);
}

class _GroupSettlement extends ConsumerStatefulWidget {
  const _GroupSettlement({required this.groupId, this.draft, super.key});

  final String groupId;
  final SettlementDraft? draft;

  @override
  ConsumerState<_GroupSettlement> createState() => _GroupSettlementState();
}

class _GroupSettlementState extends ConsumerState<_GroupSettlement> {
  final _formKey = GlobalKey<FormState>();
  final _amountController = TextEditingController();
  String? _payingMemberId;
  String? _receivingMemberId;
  DateTime _settledOn = DateTime.now();
  bool _hasInitialized = false;
  String? _operationId;

  /// The settlement was confirmed. This form never sends again, whatever is
  /// edited and however long the refresh that follows takes.
  bool _isRecorded = false;

  /// The authenticated session this form was opened under. A tap delivered
  /// after a change, including one back to the same account, sends nothing.
  Object? _session;

  /// The draft was not bound to the session this form opened in, such as after
  /// a change between the tap and this page. The form shows nothing and closes.
  bool _stale = false;

  bool get _sessionIsCurrent =>
      ref.read(authenticationControllerProvider).isCurrentSession(_session);

  /// Whether the user is still on this form for [groupId]. A form being left
  /// stays mounted while it animates out. The route alone misses a page
  /// requested but not yet built; the location alone misses a second form for
  /// the same group. A dialog open over the form does not count as leaving.
  bool _isShowing(String groupId) {
    final location = GoRouter.of(context).state;
    return (ModalRoute.of(context)?.isActive ?? false) &&
        location.fullPath == AppRoutes.newSettlement &&
        location.pathParameters['groupId'] == groupId;
  }

  @override
  void initState() {
    super.initState();
    _session = ref.read(authenticationControllerProvider).authenticatedSession;
    _stale = closeIfStaleRouteExtra(this, widget.draft);
  }

  @override
  void dispose() {
    _amountController.dispose();
    super.dispose();
  }

  void _initialize(List<GroupMember> members) {
    if (_hasInitialized || members.isEmpty) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _hasInitialized) return;
      final draft = widget.draft;
      setState(() {
        _payingMemberId = draft?.payingMemberId ?? members.first.id;
        _receivingMemberId =
            draft?.receivingMemberId ??
            (members.length > 1 ? members[1].id : null);
        if (draft != null) {
          _amountController.text = _inputAmount(draft.amount);
        }
        _hasInitialized = true;
      });
    });
  }

  String _inputAmount(ExactMoney amount) {
    final fractionDigits = CurrencyRules.fractionDigitsFor(
      amount.currencyCode,
    )!;
    if (fractionDigits == 0) return '${amount.minorUnits}';
    final scale = fractionDigits == 2 ? 100 : 1;
    final whole = amount.minorUnits ~/ scale;
    final fraction = (amount.minorUnits % scale).toString().padLeft(
      fractionDigits,
      '0',
    );
    return '$whole.$fraction';
  }

  Future<void> _pickDate() async {
    final selected = await showDatePicker(
      context: context,
      initialDate: _settledOn,
      firstDate: DateTime(2000),
      lastDate: DateTime.now(),
    );
    if (selected != null && mounted) {
      setState(() {
        _settledOn = selected;
        _operationId = null;
      });
    }
  }

  Future<void> _submit(AppGroup group) async {
    if (_isRecorded || !mounted || !_sessionIsCurrent) return;
    if (!(_formKey.currentState?.validate() ?? false)) return;
    if (_payingMemberId == null || _receivingMemberId == null) return;
    if (_payingMemberId == _receivingMemberId) {
      setState(() {});
      return;
    }
    final amount = ExactMoney.tryParse(
      text: _amountController.text,
      currencyCode: group.currencyCode,
    );
    if (amount == null || amount.minorUnits <= 0) return;
    // Outlives this form, which the user may leave before the result arrives.
    final app = Navigator.of(context, rootNavigator: true).context;
    final settlement = await ref
        .read(settlementCreationControllerProvider)
        .record(
          SettlementCreationInput(
            groupId: group.id,
            payingMemberId: _payingMemberId!,
            receivingMemberId: _receivingMemberId!,
            amount: amount,
            settledAt: DateTime(
              _settledOn.year,
              _settledOn.month,
              _settledOn.day,
            ).toUtc(),
            operationId: _operationId ??= ClientOperationId.generate().value,
          ),
        );
    if (settlement == null) return;
    _isRecorded = true;
    if (mounted) setState(() {});
    if (!app.mounted) return;
    final container = ProviderScope.containerOf(app, listen: false);
    if (!container
        .read(authenticationControllerProvider)
        .isCurrentSession(_session)) {
      return;
    }
    await _refreshSettled(container, group);
    if (mounted && _sessionIsCurrent && _isShowing(group.id)) {
      context.go(AppRoutes.groupDetailPath(group.id));
    }
  }

  /// Reloads what a settlement changes on the group pages that are open, which
  /// do not reload by themselves. A wider refresh would make the page discard
  /// the result of another request in flight, such as Add guest, and could
  /// join a refresh that read the balances before this settlement.
  Future<void> _refreshSettled(ProviderContainer container, AppGroup group) {
    final request = (groupId: group.id, currencyCode: group.currencyCode);
    final balances = groupBalancesControllerProvider(request);
    return Future.wait([
      if (container.exists(balances)) container.read(balances).refresh(),
      for (final history in [
        settlementHistoryControllerProvider(request),
        allSettlementHistoryControllerProvider(request),
      ])
        if (container.exists(history)) container.read(history).reload(),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    closeOnSessionChange(ref, context, () {});
    ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );
    if (_stale) return const Scaffold();
    // Closing takes several frames; none may show what was entered before.
    if (!_sessionIsCurrent) return const Scaffold();
    if (_isRecorded) {
      return Scaffold(
        appBar: AppBar(title: const Text('Record settlement')),
        body: _Recorded(
          onLeave: () {
            if (!_sessionIsCurrent) return;
            context.go(AppRoutes.groupDetailPath(widget.groupId));
          },
        ),
      );
    }
    final groupState = ref
        .watch(groupDetailControllerProvider(widget.groupId))
        .state;
    final groupController = ref.read(
      groupDetailControllerProvider(widget.groupId),
    );
    return Scaffold(
      appBar: AppBar(title: const Text('Record settlement')),
      body: SafeArea(
        top: false,
        child: switch (groupState.status) {
          GroupDetailStatus.loading => const Center(
            child: CircularProgressIndicator(),
          ),
          GroupDetailStatus.unavailable => _Unavailable(
            message: 'This group is unavailable.',
            onRetry: groupController.load,
          ),
          GroupDetailStatus.error => _Unavailable(
            message:
                groupState.errorMessage ??
                'Check your connection and try again.',
            onRetry: groupController.load,
          ),
          GroupDetailStatus.ready => _SettlementForm(
            group: groupState.group!,
            members: groupState.members,
            formKey: _formKey,
            amountController: _amountController,
            payingMemberId: _payingMemberId,
            receivingMemberId: _receivingMemberId,
            settledOn: _settledOn,
            onReady: _initialize,
            onPayingChanged: (value) => setState(() {
              _payingMemberId = value;
              _operationId = null;
            }),
            onReceivingChanged: (value) => setState(() {
              _receivingMemberId = value;
              _operationId = null;
            }),
            onAmountChanged: (_) => setState(() => _operationId = null),
            onPickDate: _pickDate,
            onSubmit: _submit,
          ),
        },
      ),
    );
  }
}

class _SettlementForm extends ConsumerWidget {
  const _SettlementForm({
    required this.group,
    required this.members,
    required this.formKey,
    required this.amountController,
    required this.payingMemberId,
    required this.receivingMemberId,
    required this.settledOn,
    required this.onReady,
    required this.onPayingChanged,
    required this.onReceivingChanged,
    required this.onAmountChanged,
    required this.onPickDate,
    required this.onSubmit,
  });

  final AppGroup group;
  final List<GroupMember> members;
  final GlobalKey<FormState> formKey;
  final TextEditingController amountController;
  final String? payingMemberId;
  final String? receivingMemberId;
  final DateTime settledOn;
  final ValueChanged<List<GroupMember>> onReady;
  final ValueChanged<String?> onPayingChanged;
  final ValueChanged<String?> onReceivingChanged;
  final ValueChanged<String> onAmountChanged;
  final Future<void> Function() onPickDate;
  final Future<void> Function(AppGroup group) onSubmit;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    onReady(members);
    final state = ref.watch(settlementCreationControllerProvider).state;
    final fractionDigits = CurrencyRules.fractionDigitsFor(group.currencyCode);
    final localizations = MaterialLocalizations.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 560),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Form(
            key: formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Record a repayment',
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: 8),
                const Text(
                  'Record a payment that has already happened. It never moves money automatically.',
                ),
                const SizedBox(height: 24),
                if (state.errorMessage case final message?) ...[
                  Text(
                    message,
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                DropdownButtonFormField<String>(
                  initialValue: payingMemberId,
                  decoration: const InputDecoration(labelText: 'Paid by'),
                  items: _items(members),
                  onChanged: state.isSubmitting ? null : onPayingChanged,
                  validator: (value) =>
                      value == null ? 'Choose who paid.' : null,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  initialValue: receivingMemberId,
                  decoration: const InputDecoration(labelText: 'Received by'),
                  items: _items(members),
                  onChanged: state.isSubmitting ? null : onReceivingChanged,
                  validator: (value) {
                    if (value == null) {
                      return 'Choose who received it.';
                    }
                    if (value == payingMemberId) {
                      return 'Choose two different members.';
                    }
                    return null;
                  },
                ),
                const SizedBox(height: 16),
                TextFormField(
                  key: const Key('settlement-amount-input'),
                  enabled: !state.isSubmitting,
                  controller: amountController,
                  keyboardType: TextInputType.numberWithOptions(
                    decimal: fractionDigits != null && fractionDigits > 0,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Amount',
                    prefixText: '${group.currencyCode} ',
                  ),
                  onChanged: onAmountChanged,
                  validator: (value) =>
                      ExpenseValidators.amount(value, group.currencyCode),
                ),
                const SizedBox(height: 20),
                Text('Date', style: Theme.of(context).textTheme.titleMedium),
                const SizedBox(height: 8),
                OutlinedButton.icon(
                  onPressed: state.isSubmitting ? null : onPickDate,
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: Text(localizations.formatMediumDate(settledOn)),
                ),
                const SizedBox(height: 28),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: state.isSubmitting
                        ? null
                        : () => onSubmit(group),
                    child: state.isSubmitting
                        ? const SizedBox(
                            height: 20,
                            width: 20,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          )
                        : const Text('Record settlement'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  List<DropdownMenuItem<String>> _items(List<GroupMember> members) => members
      .map(
        (member) => DropdownMenuItem(
          value: member.id,
          child: Text(
            member.isGuest
                ? '${member.displayName} (Guest)'
                : member.displayName,
          ),
        ),
      )
      .toList();
}

/// Shown from the confirmed result until the group page opens, so that the
/// user is never kept here by a slow refresh.
class _Recorded extends StatelessWidget {
  const _Recorded({required this.onLeave});

  final VoidCallback onLeave;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          liveRegion: true,
          child: const Text(
            'Settlement recorded.',
            textAlign: TextAlign.center,
          ),
        ),
        const SizedBox(height: 12),
        OutlinedButton(onPressed: onLeave, child: const Text('Back to group')),
      ],
    ),
  );
}

class _Unavailable extends StatelessWidget {
  const _Unavailable({required this.message, required this.onRetry});

  final String message;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(message, textAlign: TextAlign.center),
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
