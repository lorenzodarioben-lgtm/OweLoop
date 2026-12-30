import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/operations/export_sharing.dart';
import '../../expenses/presentation/session_bound_dialog.dart';

/// The personal data of [accountId] as JSON. Bind it with [bindToSession] to
/// the session that requested it before opening a [PersonalExportPage].
class PersonalExport {
  PersonalExport({required this.accountId, required this.text});
  final String accountId, text;
}

/// Shows [export] for as long as the session it is bound to lasts. When that
/// session ends, including by a return to the same account, the text is emptied
/// without waiting for a frame, the next frame shows an empty page, and the
/// page closes. A page that is leaving copies and shares nothing more.
class PersonalExportPage extends ConsumerStatefulWidget {
  const PersonalExportPage({required this.export, super.key});
  final PersonalExport export;
  @override
  ConsumerState<PersonalExportPage> createState() => _PersonalExportPageState();
}

class _PersonalExportPageState extends ConsumerState<PersonalExportPage> {
  /// The JSON on screen. A selection can leave the page by its toolbar, by the
  /// keyboard and by accessibility actions, which read this text.
  final _shown = TextEditingController();
  final _shownFocus = FocusNode(skipTraversal: true);

  /// This page's own messages, so none outlasts the page or its session.
  final _messenger = GlobalKey<ScaffoldMessengerState>();
  late bool _closed;

  @override
  void initState() {
    super.initState();
    // The session can end between the push and this first build.
    _closed = closeIfStaleRouteExtra(this, widget.export);
    if (!_closed) _shown.text = widget.export.text;
  }

  @override
  void dispose() {
    _shown.dispose();
    _shownFocus.dispose();
    super.dispose();
  }

  /// Whether this page may still use its export: its session lasts, and the
  /// page is not already leaving the screen.
  bool _live() =>
      mounted &&
      !isStaleRouteExtra(ref, widget.export) &&
      (ModalRoute.of(context)?.isActive ?? false);

  void _close() => setState(() {
    _closed = true;
    _shown.clear();
    // Undo and redo, by keyboard or by the iOS system gesture, would bring the
    // text back. They reach only the focused field, so this one gives up the
    // focus and cannot take it again.
    _shownFocus.canRequestFocus = false;
  });

  void _say(String message) {
    if (!_live()) return;
    _messenger.currentState?.showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _share(BuildContext buttonContext) async {
    if (!_live()) return;
    final box = buttonContext.findRenderObject()! as RenderBox;
    try {
      final result = await ref
          .read(exportSharingProvider)
          .share(
            accountId: widget.export.accountId,
            document: ExportDocument(
              kind: 'personal-data',
              text: widget.export.text,
              isJson: true,
            ),
            origin: box.localToGlobal(Offset.zero) & box.size,
            isCurrent: _live,
          );
      _say(shareOutcomeMessage(result));
    } on ShareInProgressException {
      _say(shareInProgressMessage);
    } catch (_) {
      _say('Sharing could not complete. No save is confirmed.');
    }
  }

  Future<void> _copy() async {
    if (!_live()) return;
    await Clipboard.setData(ClipboardData(text: widget.export.text));
    _say('Export copied. Store it privately.');
  }

  /// The usual selection toolbar, whose buttons do nothing once the session has
  /// ended. Some of them, such as Android's actions of other apps, hold the
  /// selection of the emptied text and would fail on it.
  Widget _toolbar(BuildContext context, EditableTextState field) =>
      AdaptiveTextSelectionToolbar.buttonItems(
        anchors: field.contextMenuAnchors,
        buttonItems: [
          for (final item in field.contextMenuButtonItems)
            item.copyWith(
              onPressed: () {
                if (_live()) item.onPressed?.call();
              },
            ),
        ],
      );

  @override
  Widget build(BuildContext context) {
    closeOnSessionChange(ref, context, _close);
    const title = Text('Personal data export');
    if (_closed) return Scaffold(appBar: AppBar(title: title));
    return ScaffoldMessenger(
      key: _messenger,
      child: Scaffold(
        appBar: AppBar(
          title: title,
          actions: [
            Builder(
              builder: (buttonContext) => IconButton(
                tooltip: 'Share JSON file',
                icon: const Icon(Icons.share),
                onPressed: () => _share(buttonContext),
              ),
            ),
            IconButton(
              tooltip: 'Copy JSON export',
              onPressed: _copy,
              icon: const Icon(Icons.copy),
            ),
          ],
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: _shown,
            focusNode: _shownFocus,
            readOnly: true,
            showCursor: false,
            maxLines: null,
            decoration: null,
            style: Theme.of(context).textTheme.bodyMedium,
            contextMenuBuilder: _toolbar,
          ),
        ),
      ),
    );
  }
}
