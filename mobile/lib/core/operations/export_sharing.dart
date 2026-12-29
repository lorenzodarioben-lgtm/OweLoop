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
/// file at once. Before writing, each share tries to delete the sharing
/// account's files older than 24 hours. That prune is best effort: a file
/// system error does not stop the share, so a stale file it cannot delete stays
/// on the device, unreported, until a later prune or [clearAccount] succeeds,
/// and nothing is pruned while no share runs. Any other error is a defect and
/// does stop the share.
/// Exports and downloaded private files, such as PDF receipts, share one
/// account folder, so [clearAccount] and the prune cover both. A file that is
/// already gone, for example deleted by a cleanup running at the same time,
/// counts as cleaned up.
/// On Android, share_plus copies each shared file into `<temp>/share_plus/`
/// under the same name and empties that folder when the next share starts.
/// That folder is shared by all accounts, so OweLoop deletes a copy there only
/// by the name of a file it deletes from this account's folder: with the
/// handoff's own file on dismissal or failure, or with each file [clearAccount]
/// or the prune removes. The copy is deleted first. A copy that is already
/// gone counts as cleaned up. If deleting the copy fails, the file is kept, so
/// the prune or [clearAccount] can still find the copy by its name later. A
/// dismissed handoff reports a cleanup error; a failed one reports the share
/// error instead. Cleanup never follows links or deletes directories.
/// One share runs at a time, whatever its account: on Android a second one
/// deletes the copy an open one handed off and takes over its result. Another
/// is refused with [ShareInProgressException], never queued. A share whose
/// result does not come within [shareLimit] of its handoff stops blocking.
class ExportSharing {
  ExportSharing({
    required this.currentAccountId,
    Future<Directory> Function()? temporaryDirectory,
    Future<ShareResult> Function(ShareParams)? transport,
    Duration Function()? uptime,
  }) : temporaryDirectory = temporaryDirectory ?? getTemporaryDirectory,
       transport = transport ?? SharePlus.instance.share,
       uptime = uptime ?? (() => _clock.elapsed);

  /// How long an open share refuses others. The system can lose a result, so
  /// without a limit sharing could stay blocked until the app restarts.
  static const shareLimit = Duration(minutes: 2);
  static final _clock = Stopwatch()..start();
  final String? Function() currentAccountId;
  final Future<Directory> Function() temporaryDirectory;
  final Future<ShareResult> Function(ShareParams) transport;

  /// Time that only moves forward, which the wall clock does not.
  final Duration Function() uptime;
  _OpenShare? _open;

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

  /// Attempts every file of this account listed when it starts, as
  /// [_deleteFiles] describes, and throws one error if any could not be deleted.
  Future<void> clearAccount(String account) async {
    final directory = await _directory(account);
    if (!await directory.exists()) return;
    await _deleteFiles(directory);
  }

  /// Attempts every file in an account [directory], or only those last modified
  /// before [cutoff], so a file that cannot be checked or deleted does not keep
  /// the others, then throws the first error, but any other error before a
  /// [FileSystemException], which the prune ignores. A retry resumes with the
  /// files that remain.
  Future<void> _deleteFiles(Directory directory, {DateTime? cutoff}) async {
    (Object, StackTrace)? failure;
    for (final item in directory.listSync(followLinks: false)) {
      if (item is! File) continue;
      try {
        if (cutoff == null || await _isStale(item, cutoff)) {
          await _deleteWithCopy(directory, item);
        }
      } catch (error, stackTrace) {
        if (failure == null ||
            (failure.$1 is FileSystemException &&
                error is! FileSystemException)) {
          failure = (error, stackTrace);
        }
      }
    }
    if (failure != null) Error.throwWithStackTrace(failure.$1, failure.$2);
  }

  /// Whether [file] was last modified before [cutoff]. A file that is gone
  /// since it was listed also counts: only its name still leads to the plugin's
  /// copy, which nothing would delete later.
  Future<bool> _isStale(File file, DateTime cutoff) async {
    try {
      return (await file.lastModified()).isBefore(cutoff);
    } on PathNotFoundException {
      return true;
    }
  }

  /// Deletes the plugin's copy before [file], one of this account's files, so
  /// a failure keeps [file] and with it the name a retry needs for the copy.
  /// Only a missing [file] counts as deleted; any other error is thrown.
  Future<void> _deleteWithCopy(Directory directory, File file) async {
    await _clearPluginCopy(directory, file.uri.pathSegments.last);
    try {
      await file.delete();
    } on PathNotFoundException {
      // Already gone, for example deleted by another share's prune.
    }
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

  /// Shares one generated export. [isCurrent] is checked as in [shareFile].
  Future<ShareResultStatus> share({
    required String accountId,
    required ExportDocument document,
    required Rect origin,
    bool Function()? isCurrent,
  }) async {
    _check(accountId, isCurrent);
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
      isCurrent: isCurrent,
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
    final open = _open;
    if (open != null && uptime() - open.since < shareLimit) {
      throw const ShareInProgressException();
    }
    final own = _open = _OpenShare(uptime());
    try {
      return await _prepareAndHandOff(
        own,
        accountId: accountId,
        bytes: bytes,
        filename: filename,
        mimeType: mimeType,
        title: title,
        origin: origin,
        isCurrent: isCurrent,
      );
    } finally {
      // A later share may have replaced one that outlived its limit.
      if (identical(_open, own)) _open = null;
    }
  }

  Future<ShareResultStatus> _prepareAndHandOff(
    _OpenShare own, {
    required String accountId,
    required List<int> bytes,
    required String filename,
    required String mimeType,
    required String title,
    required Rect origin,
    required bool Function()? isCurrent,
  }) async {
    final directory = await _directory(accountId);
    await directory.create(recursive: true);
    final cutoff = DateTime.now().subtract(const Duration(hours: 24));
    try {
      await _deleteFiles(directory, cutoff: cutoff);
    } on FileSystemException {
      // Refusing the share would not remove what could not be listed or
      // deleted. It stays for the next prune or [clearAccount].
    }
    // The account can change during the prune, so check before writing.
    _check(accountId, isCurrent);
    final file = File('${directory.path}${Platform.pathSeparator}$filename');
    await file.writeAsBytes(bytes, flush: true);
    final ShareResult result;
    try {
      _check(accountId, isCurrent);
      if (!identical(_open, own)) throw const ShareInProgressException();
      own.since = uptime();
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

/// The share that holds the single slot, [since] it started or was handed off.
class _OpenShare {
  _OpenShare(this.since);
  Duration since;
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

/// A share refused because another one is still open, or stopped before its
/// handoff because another replaced it after [ExportSharing.shareLimit].
/// Nothing is handed off for either. A refused share writes no file; a replaced
/// one may have, and that file is cleaned up as after a failed handoff.
class ShareInProgressException implements Exception {
  const ShareInProgressException();
}

const shareInProgressMessage =
    'Another share is still open. Finish it, then try again. If you see no share sheet, try again in two minutes.';
