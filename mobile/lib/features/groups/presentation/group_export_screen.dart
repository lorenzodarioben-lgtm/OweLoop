import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../authentication/state/authentication_providers.dart';
import '../../expenses/domain/ledger_csv.dart';
import '../../expenses/state/expenses_providers.dart';
import '../../settlements/state/settlements_providers.dart';
import '../state/groups_providers.dart';
import '../../../core/operations/export_sharing.dart';

class GroupExportScreen extends ConsumerStatefulWidget {
  const GroupExportScreen({required this.groupId, super.key});
  final String groupId;
  @override
  ConsumerState<GroupExportScreen> createState() => _GroupExportScreenState();
}

class _GroupExportScreenState extends ConsumerState<GroupExportScreen> {
  bool _busy = false;
  String? _csv, _message;
  String _kind = 'expenses';

  /// The CSV on screen. A selection can leave the page by its toolbar, by the
  /// keyboard and by accessibility actions, which read this text, so emptying
  /// it stops them without waiting for a frame.
  final _shown = TextEditingController();
  final _shownFocus = FocusNode(skipTraversal: true);

  @override
  void dispose() {
    _shown.dispose();
    _shownFocus.dispose();
    super.dispose();
  }

  /// Whether [session], the one a button was built or an action started in,
  /// is still current on this page. The account ID would miss a change back to
  /// the same account.
  bool _live(Object? session) =>
      mounted &&
      ref.read(authenticationControllerProvider).isCurrentSession(session);

  Future<void> _export(Object? session, bool settlements) async {
    if (_busy || !_live(session)) return;
    final group = ref
        .read(groupDetailControllerProvider(widget.groupId))
        .state
        .group;
    if (group == null) return;
    setState(() {
      _busy = true;
      _message = null;
      _csv = null;
      _kind = settlements ? 'settlements' : 'expenses';
    });
    try {
      final text = settlements
          ? LedgerCsv.settlements(
              await ref
                  .read(settlementsRepositoryProvider)
                  .loadGroupSettlements(
                    groupId: group.id,
                    currencyCode: group.currencyCode,
                  ),
            )
          : LedgerCsv.expenses(
              await ref
                  .read(expensesRepositoryProvider)
                  .loadPostedExpenses(group.id),
            );
      if (_live(session)) {
        setState(() {
          _csv = text;
          _shown.text = text;
        });
      }
    } catch (_) {
      if (_live(session)) {
        setState(
          () => _message =
              'The complete export could not be loaded. No partial export is shown. Check your access and connection, then retry.',
        );
      }
    } finally {
      if (_live(session)) setState(() => _busy = false);
    }
  }

  Future<void> _share(
    Object? session,
    BuildContext buttonContext,
    ExportDocument document,
  ) async {
    if (_busy || !_live(session)) return;
    final account = ref.read(authenticationControllerProvider).state.user?.id;
    if (account == null) return;
    final box = buttonContext.findRenderObject()! as RenderBox;
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(exportSharingProvider)
          .share(
            accountId: account,
            document: document,
            origin: box.localToGlobal(Offset.zero) & box.size,
            isCurrent: () => _live(session),
          );
      if (_live(session)) {
        setState(() => _message = shareOutcomeMessage(result));
      }
    } on ShareInProgressException {
      if (_live(session)) setState(() => _message = shareInProgressMessage);
    } catch (_) {
      if (_live(session)) {
        setState(
          () => _message =
              'Sharing could not complete. No destination save is confirmed.',
        );
      }
    } finally {
      if (_live(session)) setState(() => _busy = false);
    }
  }

  Future<void> _copy(Object? session, String csv) async {
    if (!_live(session)) return;
    await Clipboard.setData(ClipboardData(text: csv));
    if (!mounted || !_live(session)) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text(
          'CSV copied. Store the exported financial data privately.',
        ),
      ),
    );
  }

  /// The usual selection toolbar, whose buttons do nothing once [session] has
  /// ended. Some of them, such as Android's actions of other apps, hold the
  /// selection of the emptied text and would fail on it.
  Widget _toolbar(Object? session, EditableTextState field) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: field.contextMenuAnchors,
        buttonItems: [
          for (final item in field.contextMenuButtonItems)
            item.copyWith(
              onPressed: () {
                if (_live(session)) item.onPressed?.call();
              },
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    final currentSession = authenticationControllerProvider.select(
      (value) => value.authenticatedSession,
    );
    final session = ref.watch(currentSession);
    // The page can outlive the session, so it must not keep that ledger, its
    // message, or a busy state whose action no longer resets it.
    ref.listen<Object?>(
      currentSession,
      (_, _) => setState(() {
        _csv = null;
        _shown.clear();
        // Undo and redo, by keyboard or by the iOS system gesture, would bring
        // the text back. They reach only the focused field, so this one gives
        // up the focus and cannot take it again. The next CSV's field can.
        _shownFocus.canRequestFocus = false;
        _message = null;
        _busy = false;
      }),
    );
    // The buttons act on the text they were built with. [_csv] can change
    // before the next frame replaces them.
    final csv = _csv, kind = _kind;
    return Scaffold(
      appBar: AppBar(title: const Text('Export group ledger')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'Each export reads one complete server snapshot, including voided records. Amounts are exact integer minor units; currency and allocations are included. Copy the CSV or share a temporary private file using your device. Spreadsheet formulas are escaped.',
            ),
            Wrap(
              spacing: 12,
              children: [
                OutlinedButton(
                  onPressed: _busy ? null : () => _export(session, false),
                  child: const Text('Expense CSV'),
                ),
                OutlinedButton(
                  onPressed: _busy ? null : () => _export(session, true),
                  child: const Text('Settlement CSV'),
                ),
              ],
            ),
            if (_busy) const Center(child: CircularProgressIndicator()),
            if (_message != null) Text(_message!),
            if (csv != null) ...[
              Builder(
                builder: (buttonContext) => TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => _share(
                          session,
                          buttonContext,
                          ExportDocument(kind: kind, text: csv, isJson: false),
                        ),
                  icon: const Icon(Icons.share),
                  label: const Text('Share CSV file'),
                ),
              ),
              TextButton.icon(
                onPressed: () => _copy(session, csv),
                icon: const Icon(Icons.copy),
                label: const Text('Copy CSV'),
              ),
              TextField(
                // A new field for each load. A reused one would keep its undo
                // history, which could show a ledger that Share does not send.
                key: ObjectKey(csv),
                controller: _shown,
                focusNode: _shownFocus,
                readOnly: true,
                showCursor: false,
                maxLines: null,
                decoration: null,
                style: Theme.of(context).textTheme.bodyMedium,
                contextMenuBuilder: (_, field) => _toolbar(session, field),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
