import 'dart:convert';
import 'dart:typed_data';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../../core/operations/client_operation_id.dart';

const maxReceiptBytes = 4 * 1024 * 1024;
const pdfReceiptMime = 'application/pdf';

/// The gateway's marker for a validation failure found before any intent was
/// reserved or any object written (`supabase/functions/receipts/handler.mjs`).
const receiptRejectedCode = 'receipt_rejected';

/// The gateway refused the selected file before reserving or storing it.
class ReceiptRejectedException implements Exception {
  const ReceiptRejectedException();
}

/// True only for the gateway's explicit pre-reservation rejection. Any other
/// failure, including a 400 without the marker, is an unknown outcome.
bool isReceiptRejection(Object error) =>
    error is FunctionException &&
    error.status == 400 &&
    error.details is Map &&
    (error.details as Map)['code'] == receiptRejectedCode;

/// Whether downloaded bytes start like a PDF before they are handed off.
bool hasPdfHeader(Uint8List bytes) =>
    bytes.length >= 5 &&
    ascii.decode(bytes.sublist(0, 5), allowInvalid: true) == '%PDF-';

/// Extension to declared type and the leading bytes the client checks. The
/// trusted gateway repeats a full structural check before anything is stored.
const _receiptTypes = <String, (String, List<int>)>{
  'png': ('image/png', [137, 80, 78, 71, 13, 10, 26, 10]),
  'jpg': ('image/jpeg', [255, 216, 255]),
  'jpeg': ('image/jpeg', [255, 216, 255]),
  'webp': ('image/webp', [82, 73, 70, 70]),
  'pdf': (pdfReceiptMime, [37, 80, 68, 70, 45]),
};

class ReceiptUpload {
  ReceiptUpload({required this.id, required this.bytes, required this.mime});
  final String id, mime;
  final Uint8List bytes;
  static Future<ReceiptUpload> read(XFile file) async {
    if (await file.length() > maxReceiptBytes) {
      throw const FormatException('Receipt exceeds 4 MiB.');
    }
    final name = file.name.toLowerCase();
    final dot = name.lastIndexOf('.');
    final type = dot < 0 ? null : _receiptTypes[name.substring(dot + 1)];
    final buffer = BytesBuilder(copy: false);
    await for (final chunk in file.openRead()) {
      if (buffer.length + chunk.length > maxReceiptBytes) {
        throw const FormatException('Receipt exceeds 4 MiB.');
      }
      buffer.add(chunk);
    }
    final bytes = buffer.takeBytes();
    if (type == null || bytes.isEmpty || bytes.length > maxReceiptBytes) {
      throw const FormatException(
        'Choose a PNG, JPEG, WebP or PDF up to 4 MiB.',
      );
    }
    final (mime, signature) = type;
    final webp = mime == 'image/webp';
    if (bytes.length < (webp ? 12 : signature.length) ||
        !signature.asMap().entries.every((e) => bytes[e.key] == e.value) ||
        (webp &&
            ascii.decode(bytes.sublist(8, 12), allowInvalid: true) != 'WEBP')) {
      throw const FormatException('File content does not match its extension.');
    }
    return ReceiptUpload(
      id: ClientOperationId.generate().value,
      bytes: bytes,
      mime: mime,
    );
  }
}

class ExpenseReceipt {
  ExpenseReceipt.fromMap(Map<String, dynamic> row)
    : id = row['id'] as String,
      path = row['object_key'] as String,
      state = row['state'] as String,
      mime = row['mime_type'] as String,
      canDelete = row['can_delete'] as bool;
  final String id, path, state, mime;
  final bool canDelete;
}

class ReceiptSnapshot {
  const ReceiptSnapshot(this.receipts, {required this.canUpload});
  final List<ExpenseReceipt> receipts;
  final bool canUpload;
}

abstract interface class ReceiptsRepository {
  Future<ReceiptSnapshot> load(String expenseId);
  Future<void> upload(String expenseId, ReceiptUpload upload);
  Future<Uint8List> download(ExpenseReceipt receipt);
  Future<void> delete(String receiptId);
}

class SupabaseReceiptsRepository implements ReceiptsRepository {
  SupabaseReceiptsRepository(this.client);
  final SupabaseClient client;
  @override
  Future<ReceiptSnapshot> load(String expenseId) async {
    final result =
        await client
                .rpc(
                  'get_expense_receipts',
                  params: {'p_expense_id': expenseId},
                )
                .timeout(const Duration(seconds: 30))
            as Map;
    return ReceiptSnapshot(
      (result['receipts'] as List)
          .map(
            (dynamic row) =>
                ExpenseReceipt.fromMap(Map<String, dynamic>.from(row as Map)),
          )
          .toList(),
      canUpload: result['can_upload'] as bool,
    );
  }

  Future<void> _gateway(Map<String, dynamic> body, String state) async {
    final response = await client.functions
        .invoke('receipts', body: body)
        .timeout(const Duration(seconds: 60));
    if (response.status != 200 ||
        response.data is! Map ||
        response.data['state'] != state) {
      throw StateError('Receipt outcome is unconfirmed.');
    }
  }

  @override
  Future<void> upload(String expenseId, ReceiptUpload upload) async {
    try {
      await _gateway({
        'action': 'upload',
        'receipt_id': upload.id,
        'expense_id': expenseId,
        'mime_type': upload.mime,
        'data_base64': base64Encode(upload.bytes),
      }, 'ready');
    } catch (error) {
      if (isReceiptRejection(error)) throw const ReceiptRejectedException();
      rethrow;
    }
  }

  @override
  Future<Uint8List> download(ExpenseReceipt receipt) => client.storage
      .from('oweloop-receipts')
      .download(receipt.path)
      .timeout(const Duration(seconds: 30));
  @override
  Future<void> delete(String receiptId) =>
      _gateway({'action': 'delete', 'receipt_id': receiptId}, 'deleted');
}

final receiptsRepositoryProvider = Provider<ReceiptsRepository>(
  (ref) => SupabaseReceiptsRepository(Supabase.instance.client),
);
final receiptsEnabledProvider = Provider<bool>(
  (ref) => const bool.fromEnvironment('OWELOOP_RECEIPTS_ENABLED'),
);
final receiptPickerProvider = Provider<Future<XFile?> Function()>(
  (ref) =>
      () => openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'Receipt image or PDF',
            extensions: ['png', 'jpg', 'jpeg', 'webp', 'pdf'],
            mimeTypes: [
              'image/png',
              'image/jpeg',
              'image/webp',
              pdfReceiptMime,
            ],
            uniformTypeIdentifiers: [
              'public.png',
              'public.jpeg',
              'org.webmproject.webp',
              'com.adobe.pdf',
            ],
          ),
        ],
      ),
);
