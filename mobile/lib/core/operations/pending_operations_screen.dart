import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../features/authentication/state/authentication_providers.dart';
import 'financial_operations_providers.dart';
import 'pending_financial_operations.dart';

class PendingOperationsScreen extends ConsumerStatefulWidget {
  const PendingOperationsScreen({super.key});
  @override
  ConsumerState<PendingOperationsScreen> createState() =>
      _PendingOperationsScreenState();
}

class _PendingOperationsScreenState
    extends ConsumerState<PendingOperationsScreen> {
  List<PendingFinancialOperation> _operations = [];
  bool _loading = true;

  /// The last load failed, so the saved list is unknown: it may hold an
  /// unresolved request, and the screen must not call it empty.
  bool _loadFailed = false;
  static const _loadFailedMessage =
      'Saved submissions could not be loaded. No request was sent. Retry after unlocking the device.';
  bool _busy = false;
  String? _message;
  @override
  void initState() {
    super.initState();
    final session = ref
        .read(authenticationControllerProvider)
        .authenticatedSession;
    Future.microtask(() => _load(session));
  }

  /// Whether [session], the one a list was loaded or a button was drawn in,
  /// is still current. An account ID cannot tell: it is the same again after
  /// A to B to A, and never changes when one account signs in again.
  bool _live(Object? session) =>
      mounted &&
      ref.read(authenticationControllerProvider).isCurrentSession(session);

  /// Drops what this screen shows from the previous session, then loads the
  /// list of [session]. The saved requests themselves are not touched.
  void _sessionChanged(Object? session) {
    setState(() {
      _operations = [];
      _loading = true;
      _busy = false;
      _message = null;
    });
    _load(session);
  }

  Future<void> _load(Object? session) async {
    if (!_live(session)) return;
    try {
      final operations = await ref
          .read(pendingFinancialOperationsProvider)
          .load();
      if (_live(session)) {
        setState(() {
          _operations = operations.reversed.toList();
          _loading = false;
          _loadFailed = false;
          // Clear only a stale load failure; an action's result stays.
          if (_message == _loadFailedMessage) _message = null;
        });
      }
    } catch (error) {
      if (_live(session)) {
        setState(() {
          _loading = false;
          _loadFailed = true;
          _message = _loadFailedMessage;
        });
      }
    }
  }

  Future<void> _act(
    PendingFinancialOperation operation, {
    required Object? session,
    required bool retry,
  }) async {
    if (_busy || !_live(session)) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    String message;
    try {
      final service = ref.read(pendingFinancialOperationsProvider);
      if (retry) {
        await service.retry(operation.id);
        message =
            'The saved request is confirmed. Refresh the group to view the record.';
      } else {
        final confirmed = await service.reconcile(operation.id);
        message = confirmed
            ? 'The server confirmed this record. Refresh the group to view it.'
            : 'No committed record was found yet. The outcome remains uncertain; retrying sends the same saved request and cannot create a second record with this identity.';
      }
    } catch (error) {
      message = error is FinancialOperationException
          ? error.message
          : 'We could not confirm this submission. It remains saved; check your connection and try again.';
    }
    if (!_live(session)) return;
    setState(() {
      _busy = false;
      _message = message;
    });
    await _load(session);
  }

  @override
  Widget build(BuildContext context) {
    final currentSession = authenticationControllerProvider.select(
      (value) => value.authenticatedSession,
    );
    final session = ref.watch(currentSession);
    ref.listen(currentSession, (_, next) => _sessionChanged(next));
    return Scaffold(
      appBar: AppBar(
        title: const Text('Pending submissions'),
        actions: [
          IconButton(
            tooltip: 'Refresh saved submissions',
            onPressed: _busy ? null : () => _load(session),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                const Text(
                  'An interrupted request may already have committed. Check its status or retry the saved request. OweLoop never retries automatically.',
                ),
                if (_message != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Semantics(liveRegion: true, child: Text(_message!)),
                  ),
                if (_operations.isEmpty && !_loadFailed)
                  const Padding(
                    padding: EdgeInsets.only(top: 20),
                    child: Text('No saved submissions for this account.'),
                  ),
                for (final operation in _operations)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          operation.type == 'expense'
                              ? (operation.payload['p_description']
                                        as String? ??
                                    'Expense')
                              : 'Settlement record',
                        ),
                        const SizedBox(height: 8),
                        Text(
                          '${operation.status == FinancialOperationStatus.pending ? 'outcome unknown' : operation.status.name}\n${operation.createdAt.toLocal()}\nReference: ${operation.id}',
                        ),
                        if (operation.unresolved)
                          Wrap(
                            children: [
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _act(
                                        operation,
                                        session: session,
                                        retry: false,
                                      ),
                                child: const Text('Check status'),
                              ),
                              TextButton(
                                onPressed: _busy
                                    ? null
                                    : () => _act(
                                        operation,
                                        session: session,
                                        retry: true,
                                      ),
                                child: const Text('Retry saved request'),
                              ),
                            ],
                          ),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }
}
