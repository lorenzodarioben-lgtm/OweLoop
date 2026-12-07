import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../../features/authentication/state/authentication_providers.dart';

class ExportDocument {
  ExportDocument({
    required this.kind,
    required this.text,
    required this.isJson,
  });
  final String kind, text;
  final bool isJson;
  String get mimeType => isJson ? 'application/json' : 'text/csv';
  String filename(DateTime now) =>
      'oweloop-$kind-${now.toUtc().microsecondsSinceEpoch}.${isJson ? 'json' : 'csv'}';
}

/// Only explicit user actions write private temporary files. Never use public
/// storage. Files from successful or unknown handoffs are kept so destinations
/// can finish reading; a dismissed or failed handoff starts cleanup of its
/// file at once. Before writing, each share deletes the sharing account's files
/// older than 24 hours, so a kept file can outlive 24 hours when no later share
/// runs. Exports and downloaded private files, such as PDF receipts, share one
/// account folder, so [clearAccount] and the 24-hour prune cover both.
/// On Android, share_plus copies each shared file into `<temp>/share_plus/`
/// under the same name and empties that folder when the next share starts.
/// That folder is shared by all accounts, so OweLoop deletes a copy there only
/// by the name of a file it deletes from this account's folder: with the
/// handoff's own file on dismissal or failure, or with each file [clearAccount]
/// or the prune removes. The copy is deleted first. A copy that is already
/// gone counts as cleaned up. If deleting the copy fails, the file is kept, so
/// the prune or [clearAccount] can still find the copy by its name later; a
/// failed handoff then reports the share error, not the cleanup error.
/// Cleanup never follows links or deletes directories.
class ExportSharing {
  ExportSharing({
    required this.currentAccountId,
    Future<Directory> Function()? temporaryDirectory,
    Future<ShareResult> Function(ShareParams)? transport,
  }) : temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       transport = transport ?? SharePlus.instance.share;
  final String? Function() currentAccountId;
  final Future<Directory> Function() temporaryDirectory;
  final Future<ShareResult> Function(ShareParams) transport;
  void _check(String account, [bool Function()? isCurrent]) {
    if (currentAccountId() != account) {
      throw StateError('Account changed. Generate a new export.');
    }
    if (isCurrent != null && !isCurrent()) {
      throw StateError('The sharing request is no longer current.');
    }
  }

  Future<Directory> _directory(String account) async {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(account)) {
      throw const FormatException('Invalid export account.');
    }
    return Directory(
      '${(await temporaryDirectory()).path}${Platform.pathSeparator}oweloop_exports${Platform.pathSeparator}$account',
    );
  }

  /// Throws the first deletion error, after which a retry resumes the cleanup.
  Future<void> clearAccount(String account) async {
    final directory = await _directory(account);
    if (await directory.exists()) {
      for (final item in directory.listSync(followLinks: false)) {
        if (item is File) await _deleteWithCopy(directory, item);
      }
    }
  }

  /// Deletes the plugin's copy before [file], one of this account's files, so
  /// a failure keeps [file] and with it the name a retry needs for the copy.
  Future<void> _deleteWithCopy(Directory directory, File file) async {
    await _clearPluginCopy(directory, file.uri.pathSegments.last);
    await file.delete();
  }

  /// The plugin's `<temp>/share_plus` folder, found from an account
  /// [directory] (`<temp>/oweloop_exports/<account>`), or null unless it is a
  /// real directory.
  Directory? _pluginFolder(Directory directory) {
    final folder = Directory(
      '${directory.parent.parent.path}${Platform.pathSeparator}share_plus',
    );
    return FileSystemEntity.typeSync(folder.path, followLinks: false) ==
            FileSystemEntityType.directory
        ? folder
        : null;
  }

  /// Cleanup of the plugin's copy of [filename], one of this account's files.
  /// The plugin may empty its folder between the check and the deletion.
  Future<void> _clearPluginCopy(Directory directory, String filename) async {
    try {
      await _deletePluginCopy(directory, filename);
    } on PathNotFoundException {
      // Removed since the check, for example by the plugin.
    }
  }

  /// Deletes the plugin's copy of [filename] if it is a plain file. Links,
  /// directories and an absent folder, as on iOS, are left alone.
  Future<void> _deletePluginCopy(Directory directory, String filename) async {
    final folder = _pluginFolder(directory);
    if (folder == null) return;
    final copy = File('${folder.path}${Platform.pathSeparator}$filename');
    if (FileSystemEntity.typeSync(copy.path, followLinks: false) ==
        FileSystemEntityType.file) {
      await copy.delete();
    }
  }

  Future<ShareResultStatus> share({
    required String accountId,
    required ExportDocument document,
    required Rect origin,
  }) async {
    _check(accountId);
    if (!RegExp(r'^[a-z-]+$').hasMatch(document.kind)) {
      throw const FormatException('Invalid export kind.');
    }
    final bytes = utf8.encode(document.text);
    if (bytes.length > _maxShareBytes) {
      throw const FormatException('Export exceeds the 20 MB sharing limit.');
    }
    return _writeAndShare(
      accountId: accountId,
      bytes: bytes,
      filename: document.filename(DateTime.now()),
      mimeType: document.mimeType,
      title: 'OweLoop export',
      origin: origin,
    );
  }

  /// Shares bytes the account may already read, such as a downloaded private
  /// receipt, as one opaque file named `oweloop-<kind>-<time>.<extension>`.
  /// [isCurrent] is checked with every account check, so a caller that has
  /// left its page or session stops the handoff before the share sheet.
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
    _check(accountId, isCurrent);
    if (!RegExp(r'^[a-z-]+$').hasMatch(kind) ||
        !RegExp(r'^[a-z0-9]{1,8}$').hasMatch(extension) ||
        !RegExp(r'^[a-z]+/[a-z0-9.+-]+$').hasMatch(mimeType)) {
      throw const FormatException('Invalid shared file.');
    }
    if (bytes.isEmpty || bytes.length > _maxShareBytes) {
      throw const FormatException('File exceeds the 20 MB sharing limit.');
    }
    return _writeAndShare(
      accountId: accountId,
      bytes: bytes,
      filename:
          'oweloop-$kind-${DateTime.now().toUtc().microsecondsSinceEpoch}.$extension',
      mimeType: mimeType,
      title: title,
      origin: origin,
      isCurrent: isCurrent,
    );
  }

  Future<ShareResultStatus> _writeAndShare({
    required String accountId,
    required List<int> bytes,
    required String filename,
    required String mimeType,
    required String title,
    required Rect origin,
    bool Function()? isCurrent,
  }) async {
    final directory = await _directory(accountId);
    await directory.create(recursive: true);
    final cutoff = DateTime.now().subtract(const Duration(hours: 24));
    for (final item in directory.listSync(followLinks: false)) {
      if (item is File && (await item.lastModified()).isBefore(cutoff)) {
        await _deleteWithCopy(directory, item);
      }
    }
    _check(accountId, isCurrent);
    final file = File('${directory.path}${Platform.pathSeparator}$filename');
    await file.writeAsBytes(bytes, flush: true);
    final ShareResult result;
    try {
      _check(accountId, isCurrent);
      result = await transport(
        ShareParams(
          files: [XFile(file.path, mimeType: mimeType)],
          fileNameOverrides: [file.uri.pathSegments.last],
          sharePositionOrigin: origin,
          title: title,
        ),
      );
    } catch (_) {
      try {
        await _clearPluginCopy(directory, filename);
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // The share error is reported instead. Whatever was not deleted, the
        // copy or the file itself, stays for the prune or [clearAccount].
      }
      rethrow;
    }
    // Outside the try, so a cleanup error is reported once and not retried.
    if (result.status == ShareResultStatus.dismissed) {
      await _deleteWithCopy(directory, file);
    }
    return result.status;
  }
}

const _maxShareBytes = 20 * 1024 * 1024;

final exportSharingProvider = Provider<ExportSharing>(
  (ref) => ExportSharing(
    currentAccountId: () =>
        ref.read(authenticationControllerProvider).state.user?.id,
  ),
);

String shareOutcomeMessage(ShareResultStatus status) => switch (status) {
  ShareResultStatus.success =>
    'Share sheet completed. Check the destination to confirm saving.',
  ShareResultStatus.dismissed => 'Sharing cancelled.',
  ShareResultStatus.unavailable =>
    'The destination did not report an outcome. Check it before retrying.',
};
