import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import '../../../core/operations/export_sharing.dart';
import '../../authentication/presentation/authenticated_dialog.dart';
import '../../authentication/state/authentication_providers.dart';
import '../data/receipts_repository.dart';
import 'session_bound_dialog.dart';

class ExpenseReceiptsSection extends ConsumerStatefulWidget {
  const ExpenseReceiptsSection({required this.expenseId, super.key});
  final String expenseId;
  @override
  ConsumerState<ExpenseReceiptsSection> createState() =>
      _ExpenseReceiptsSectionState();
}

class _ExpenseReceiptsSectionState
    extends ConsumerState<ExpenseReceiptsSection> {
  ReceiptSnapshot? _snapshot;
  ReceiptUpload? _pending;
  Uint8List? _image;
  bool _busy = false, _loading = true;
  String? _message, _notice;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    Future.microtask(_load);
  }

  bool _current(int generation, String? account) =>
      mounted &&
      generation == _generation &&
      ref.read(authenticationControllerProvider).state.user?.id == account;
  void _clearImage() {
    final bytes = _image;
    if (bytes != null) ResizeImage(MemoryImage(bytes), width: 2048).evict();
    _image = null;
  }

  Future<void> _load() async {
    if (!mounted) return;
    final account = ref.read(authenticationControllerProvider).state.user?.id;
    if (account == null) {
      setState(() => _loading = false);
      return;
    }
    final generation = _generation;
    setState(() => _loading = true);
    try {
      final result = await ref
          .read(receiptsRepositoryProvider)
          .load(widget.expenseId);
      if (!_current(generation, account)) return;
      setState(() {
        _snapshot = result;
        _message = null;
        if (result.receipts.any(
          (r) => r.id == _pending?.id && r.state == 'ready',
        )) {
          _pending = null;
        }
      });
    } catch (_) {
      if (_current(generation, account)) {
        setState(
          () => _message =
              'Receipts could not refresh. Displayed state may be stale. Check your access and connection.',
        );
      }
    } finally {
      if (_current(generation, account)) setState(() => _loading = false);
    }
  }

  /// Whether [built], the session an opener was rendered in, is still current.
  /// A tap delivered after a change but before the redraw, including A to B
  /// to A, is refused.
  bool _builtIn(Object? built) =>
      ref.read(authenticationControllerProvider).isCurrentSession(built);

  Future<void> _upload(Object? built, {bool retry = false}) async {
    if (_busy || !_builtIn(built)) return;
    final account = ref.read(authenticationControllerProvider).state.user?.id;
    final generation = _generation;
    if (account == null) return;
    // A same-account session change keeps the user ID and generation, so a
    // file picked across one also requires the session it was asked for in.
    // The rest keep [_current]: the same account must regain the controls and
    // see the outcome of an upload already sent.
    bool live() => _current(generation, account) && _builtIn(built);
    setState(() {
      _busy = true;
      _notice = null;
    });
    // Picking and reading happen before any network call: a failure there is
    // a notice, like a first-attempt rejection, and no selection is kept.
    void refuseLocally(String notice) {
      if (!_current(generation, account)) return;
      setState(() {
        _pending = null;
        _notice = notice;
      });
    }

    try {
      if (!retry) {
        final ReceiptUpload selected;
        try {
          final file = await ref.read(receiptPickerProvider)();
          if (!live() || file == null) return;
          try {
            selected = await ReceiptUpload.read(file);
          } on FormatException catch (error) {
            refuseLocally(error.message);
            return;
          }
        } catch (_) {
          refuseLocally(_unreadableNotice);
          return;
        }
        if (!live()) return;
        _pending = selected;
      }
      final upload = _pending;
      if (upload == null || !_current(generation, account)) return;
      await ref
          .read(receiptsRepositoryProvider)
          .upload(widget.expenseId, upload);
      if (!_current(generation, account)) return;
      _pending = null;
      await _load();
    } catch (error) {
      if (_current(generation, account)) {
        setState(() {
          if (error is ReceiptRejectedException && !retry) {
            // Nothing was reserved by this attempt, so displayed state is not
            // stale: a notice, which leaves Attach, View and Delete enabled.
            _pending = null;
            _notice =
                'This file can\'t be attached. Choose a PNG, JPEG, WebP or PDF up to 4 MiB.';
          } else if (error is ReceiptRejectedException) {
            // A retry keeps the selection: an earlier attempt with this ID
            // may have been stored.
            _message =
                'This file can\'t be attached. An earlier attempt may still have been stored; refresh to check.';
          } else {
            // Includes a FormatException from the upload call, such as an
            // unparsable reply to a 2xx response.
            _message =
                'Upload outcome is unknown. Refresh or retry the same selected file. No expense was posted.';
          }
        });
      }
    } finally {
      if (_current(generation, account)) setState(() => _busy = false);
    }
  }

  Future<void> _view(ExpenseReceipt receipt, Object? built) async {
    if (!_builtIn(built)) return;
    final account = ref.read(authenticationControllerProvider).state.user?.id;
    final generation = _generation;
    // A same-account session change keeps the user ID and generation, so the
    // handoff also requires the session the opener was built in.
    bool live() => _current(generation, account) && _builtIn(built);
    final box = context.findRenderObject() as RenderBox?;
    final origin = box == null || !box.hasSize
        ? Rect.zero
        : box.localToGlobal(Offset.zero) & box.size;
    setState(() => _busy = true);
    try {
      final bytes = await ref
          .read(receiptsRepositoryProvider)
          .download(receipt);
      if (!live()) return;
      if (bytes.length > maxReceiptBytes) {
        throw const FormatException('Receipt exceeds the supported limit.');
      }
      if (receipt.mime == pdfReceiptMime) {
        if (account == null || !hasPdfHeader(bytes)) {
          throw const FormatException('Receipt is not a supported PDF.');
        }
        setState(() {
          _clearImage();
          _notice = null;
        });
        final status = await ref
            .read(exportSharingProvider)
            .shareFile(
              accountId: account,
              kind: 'receipt',
              extension: 'pdf',
              mimeType: pdfReceiptMime,
              bytes: bytes,
              title: 'OweLoop receipt',
              origin: origin,
              isCurrent: live,
            );
        if (!live()) return;
        setState(() => _notice = _handoffNotice(status));
        return;
      }
      setState(() {
        _clearImage();
        _notice = null;
        _image = bytes;
      });
    } on ShareInProgressException {
      if (live()) setState(() => _notice = shareInProgressMessage);
    } catch (_) {
      if (live()) {
        setState(
          () => _message =
              'Receipt could not be opened. Refresh to check current access.',
        );
      }
    } finally {
      if (_current(generation, account)) setState(() => _busy = false);
    }
  }

  Future<void> _delete(ExpenseReceipt receipt, Object? built) async {
    if (!_builtIn(built)) return;
    final account = ref.read(authenticationControllerProvider).state.user?.id;
    final generation = _generation;
    final confirmed = await showAuthenticatedDialog<bool>(
      context: context,
      auth: ref.read(authenticationControllerProvider),
      builder: (dialog) => AlertDialog(
        title: const Text('Delete this receipt?'),
        content: const Text(
          'The file is removed and an audit event remains. Financial history stays unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => popDialog(dialog, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => popDialog(dialog, true),
            child: const Text('Delete receipt'),
          ),
        ],
      ),
    );
    if (confirmed != true || !_current(generation, account)) return;
    setState(() => _busy = true);
    try {
      await ref.read(receiptsRepositoryProvider).delete(receipt.id);
      if (!_current(generation, account)) return;
      setState(_clearImage);
      await _load();
    } catch (_) {
      if (_current(generation, account)) {
        setState(
          () => _message =
              'Deletion outcome is unknown. Refresh or retry deletion.',
        );
      }
    } finally {
      if (_current(generation, account)) setState(() => _busy = false);
    }
  }

  @override
  void dispose() {
    _generation++;
    _clearImage();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(
      authenticationControllerProvider.select((value) => value.state.user?.id),
      (previous, next) {
        if (previous != next) {
          _generation++;
          setState(() {
            _clearImage();
            _pending = null;
            _snapshot = null;
            _message = null;
            _notice = null;
            _busy = false;
            _loading = false;
          });
          if (next != null) Future.microtask(_load);
        }
      },
    );
    final disabled = _loading || _busy;
    final built = ref.watch(
      authenticationControllerProvider.select(
        (value) => value.authenticatedSession,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SizedBox(height: 24),
        Text('Private receipts', style: Theme.of(context).textTheme.titleLarge),
        const Text(
          'PNG, JPEG or WebP images up to 4096 pixels per side, or PDF; up to 4 MiB. Shared group members can read ready receipts. PDFs open in another app you choose. Voiding retains them; deletion keeps an audit event.',
        ),
        if (disabled) const LinearProgressIndicator(),
        if (_message != null)
          Semantics(liveRegion: true, child: Text(_message!)),
        if (_notice != null) Semantics(liveRegion: true, child: Text(_notice!)),
        Wrap(
          children: [
            TextButton(
              onPressed: disabled ? null : _load,
              child: const Text('Refresh receipts'),
            ),
            if (_snapshot?.canUpload == true && _pending == null)
              TextButton(
                onPressed: disabled || _message != null
                    ? null
                    : () => _upload(built),
                child: const Text('Attach receipt'),
              ),
            if (_pending != null)
              TextButton(
                onPressed: disabled ? null : () => _upload(built, retry: true),
                child: const Text('Retry same upload'),
              ),
            if (_pending != null)
              TextButton(
                onPressed: disabled
                    ? null
                    : () => setState(() => _pending = null),
                child: const Text('Discard local selection'),
              ),
          ],
        ),
        if (_snapshot != null && _snapshot!.receipts.isEmpty)
          const Text('No receipts attached.'),
        for (final entry
            in (_snapshot?.receipts ?? <ExpenseReceipt>[]).asMap().entries)
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Receipt ${entry.key + 1}: ${entry.value.state}'),
              Wrap(
                children: [
                  if (entry.value.state == 'ready')
                    TextButton(
                      onPressed: disabled || _message != null
                          ? null
                          : () => _view(entry.value, built),
                      child: Text(
                        entry.value.mime == pdfReceiptMime
                            ? 'Open PDF receipt ${entry.key + 1}'
                            : 'View receipt ${entry.key + 1}',
                      ),
                    ),
                  if (entry.value.canDelete)
                    TextButton(
                      onPressed: disabled || _message != null
                          ? null
                          : () => _delete(entry.value, built),
                      child: Text(
                        entry.value.state == 'deleting'
                            ? 'Retry deletion'
                            : 'Delete receipt ${entry.key + 1}',
                      ),
                    ),
                ],
              ),
            ],
          ),
        if (_image != null) ...[
          Image.memory(
            _image!,
            cacheWidth: 2048,
            semanticLabel: 'Private receipt image',
            errorBuilder: (_, error, stack) =>
                const Text('This image could not be decoded.'),
          ),
          TextButton(
            onPressed: () => setState(_clearImage),
            child: const Text('Close receipt image'),
          ),
        ],
      ],
    );
  }
}

const _unreadableNotice =
    'The selected file couldn\'t be read. Nothing was uploaded; choose the file again.';

String _handoffNotice(ShareResultStatus status) => switch (status) {
  ShareResultStatus.success =>
    'PDF handed to another app. That app controls its own copy.',
  ShareResultStatus.dismissed => 'PDF opening cancelled. The copy was removed.',
  ShareResultStatus.unavailable =>
    'The other app did not report an outcome. Check it before opening again.',
};
