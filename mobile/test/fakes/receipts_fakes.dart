import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';

import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/expenses/data/receipts_repository.dart';
import 'package:share_plus/share_plus.dart';

final receiptPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
);

/// Same bytes as scripts/fixtures/receipt.webp: a 1x1 VP8X WebP with alpha.
final receiptWebp = base64Decode(
  'UklGRkoAAABXRUJQVlA4WAoAAAAQAAAAAAAAAAAAQUxQSAwAAAARBxAR/Q9ERP8DAABWUDggGAAAABQBAJ0BKgEAAQAAAP4AAA3AAP7mtQAAAA==',
);

final receiptPdf = Uint8List.fromList(
  latin1.encode(
    '%PDF-1.4\n1 0 obj\n<< /Type /Catalog >>\nendobj\nstartxref\n9\n%%EOF\n',
  ),
);

/// A chosen receipt whose local read fails with an I/O error, as a file
/// removed or made unreadable after it was picked can. With [atLength] the
/// size check fails; otherwise the bytes stream fails part way through.
class UnreadableReceiptFile extends XFile {
  UnreadableReceiptFile({this.atLength = false})
    : super.fromData(receiptPng, path: 'receipt.png', mimeType: 'image/png');
  final bool atLength;

  @override
  Future<int> length() async {
    if (atLength) throw const FileSystemException('Cannot stat', 'receipt.png');
    return receiptPng.length;
  }

  @override
  Stream<Uint8List> openRead([int? start, int? end]) async* {
    yield receiptPng.sublist(0, 8);
    throw const FileSystemException('Read failed', 'receipt.png');
  }
}

/// Ready receipts, one per entry of [mimes], when [ready] is true. The first
/// receipt takes the most recent uploaded ID so same-ID retry is visible.
class ReceiptFake implements ReceiptsRepository {
  ReceiptFake({this.mimes = const ['image/png']});
  final List<String> mimes;
  final ids = <String>[];
  bool fail = false, ready = false;

  /// Thrown by the next upload instead of [fail]'s unknown-outcome error.
  Object? uploadError;
  int deleted = 0, downloads = 0;
  Completer<Uint8List>? downloading;

  static final bytesByMime = <String, Uint8List>{
    'image/png': receiptPng,
    'image/webp': receiptWebp,
    'application/pdf': receiptPdf,
  };

  @override
  Future<ReceiptSnapshot> load(String expenseId) async => ReceiptSnapshot([
    if (ready)
      for (final (index, mime) in mimes.indexed)
        ExpenseReceipt.fromMap({
          'id': index == 0 && ids.isNotEmpty ? ids.last : 'receipt-$index',
          'object_key': 'opaque-$index',
          'state': 'ready',
          'mime_type': mime,
          'can_delete': true,
        }),
  ], canUpload: true);

  @override
  Future<void> upload(String expenseId, ReceiptUpload upload) async {
    ids.add(upload.id);
    final error = uploadError;
    if (error != null) {
      uploadError = null;
      throw error;
    }
    if (fail) throw StateError('response lost');
    ready = true;
  }

  @override
  Future<Uint8List> download(ExpenseReceipt receipt) async {
    downloads++;
    return downloading == null
        ? bytesByMime[receipt.mime]!
        : downloading!.future;
  }

  @override
  Future<void> delete(String receiptId) async {
    deleted++;
    ready = false;
  }
}

class SharedFile {
  SharedFile(
    this.accountId,
    this.kind,
    this.extension,
    this.mimeType,
    this.bytes,
    this.isCurrent,
  );
  final String accountId, kind, extension, mimeType;
  final Uint8List bytes;
  final bool Function()? isCurrent;
}

/// Records private file handoffs instead of writing files or opening a share
/// sheet. [pending], when set, holds the handoff open until completed.
class ShareFake extends ExportSharing {
  ShareFake() : super(currentAccountId: () => null);
  final calls = <SharedFile>[];
  ShareResultStatus status = ShareResultStatus.success;
  Completer<ShareResultStatus>? pending;

  @override
  Future<ShareResultStatus> shareFile({
    required String accountId,
    required String kind,
    required String extension,
    required String mimeType,
    required Uint8List bytes,
    required String title,
    required Rect origin,
    bool Function()? isCurrent,
  }) async {
    calls.add(
      SharedFile(accountId, kind, extension, mimeType, bytes, isCurrent),
    );
    return pending?.future ?? status;
  }
}
