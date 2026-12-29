import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter_test/flutter_test.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:share_plus/share_plus.dart';
import '../../fakes/receipts_fakes.dart';

// share_plus 13.3.1 on Android copies each file into <cache>/share_plus/
// under the same name and empties that folder only at the next share.
void main() {
  group('the Android plugin copy', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('oweloop-plugin-test-');
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final sep = Platform.pathSeparator;
    String folder() => '${root.path}${sep}share_plus';
    String plugin(String name) => '${folder()}$sep$name';
    File at(String path, int hours) => File(path)
      ..createSync(recursive: true)
      ..writeAsBytesSync(receiptPdf)
      ..setLastModifiedSync(DateTime.now().subtract(Duration(hours: hours)));
    File seed(String name, {int hours = 0}) => at(plugin(name), hours);
    // The sharing account's own copy, which a plugin copy is named after.
    File original(String account, String name, {int hours = 0}) =>
        at('${root.path}${sep}oweloop_exports$sep$account$sep$name', hours);
    ExportSharing sharing({
      ShareResultStatus? status,
      bool fail = false,
      bool copy = true,
    }) => ExportSharing(
      currentAccountId: () => 'account-a',
      temporaryDirectory: () async => root,
      transport: (params) async {
        final file = File(params.files!.single.path);
        Directory(folder()).createSync(recursive: true);
        if (copy) file.copySync(plugin(file.uri.pathSegments.last));
        if (fail) throw StateError('platform channel failed');
        return ShareResult('', status ?? ShareResultStatus.success);
      },
    );
    Future<ShareResultStatus> share(ExportSharing service) => service.shareFile(
      accountId: 'account-a',
      kind: 'receipt',
      extension: 'pdf',
      mimeType: 'application/pdf',
      bytes: receiptPdf,
      title: 'OweLoop receipt',
      origin: const ui.Rect.fromLTWH(0, 0, 10, 10),
    );
    List<String> pluginFiles() =>
        Directory(folder()).listSync().map((e) => e.path).toList()..sort();
    final transportError = throwsA(
      isA<StateError>().having(
        (e) => e.message,
        'message',
        'platform channel failed',
      ),
    );

    test('is deleted on dismissal or failure and kept on success', () async {
      final other = seed('oweloop-receipt-1.pdf'), foreign = seed('x.pdf');
      for (final (status, fail, kept) in [
        (ShareResultStatus.dismissed, false, false),
        (null, true, false),
        (ShareResultStatus.success, false, true),
        (ShareResultStatus.unavailable, false, true),
      ]) {
        final result = share(sharing(status: status, fail: fail));
        if (fail) {
          await expectLater(result, throwsStateError);
        } else {
          await result;
        }
        final copies = pluginFiles().where((p) => p != other.path);
        expect(
          copies.where((p) => p != foreign.path),
          kept ? hasLength(1) : isEmpty,
          reason: '$status fail=$fail',
        );
        for (final copy in copies) {
          if (copy != foreign.path) File(copy).deleteSync();
        }
      }
      expect((other.existsSync(), foreign.existsSync()), (true, true));
    });

    group('absent from a present folder', () {
      test('leaves a dismissal dismissed and the folder untouched', () async {
        final other = seed('oweloop-receipt-1.pdf'), foreign = seed('x.pdf');
        expect(
          await share(
            sharing(status: ShareResultStatus.dismissed, copy: false),
          ),
          ShareResultStatus.dismissed,
        );
        expect(pluginFiles(), [other.path, foreign.path]..sort());
      });
      test('lets the original transport error through', () async {
        final other = seed('oweloop-receipt-1.pdf');
        await expectLater(
          share(sharing(fail: true, copy: false)),
          transportError,
        );
        expect(pluginFiles(), [other.path]);
      });
    });

    test(
      'account cleanup removes only this account\'s copies by name',
      () async {
        original('account-a', 'oweloop-receipt-1.pdf');
        final mine = seed('oweloop-receipt-1.pdf');
        original('account-b', 'oweloop-receipt-2.pdf');
        final theirs = seed('oweloop-receipt-2.pdf');
        original('account-a', 'oweloop-receipt-3.pdf');
        final directory = Directory(plugin('oweloop-receipt-3.pdf'))
          ..createSync();
        final foreign = seed('report.pdf');
        await sharing().clearAccount('account-a');
        expect(mine.existsSync(), isFalse);
        expect(theirs.existsSync(), isTrue, reason: 'B may still be reading');
        expect(directory.existsSync(), isTrue);
        expect(foreign.existsSync(), isTrue);
        await sharing().clearAccount('account-b');
        expect(theirs.existsSync(), isFalse);
      },
    );

    test(
      'the prune removes only copies of this account\'s pruned files',
      () async {
        final old = original('account-a', 'oweloop-receipt-1.pdf', hours: 25);
        // Matched by name, not by the copy's own age.
        final oldCopy = seed('oweloop-receipt-1.pdf');
        final fresh = original('account-a', 'oweloop-export-2.csv');
        final freshCopy = seed('oweloop-export-2.csv', hours: 25);
        final theirs = original(
          'account-b',
          'oweloop-receipt-3.pdf',
          hours: 25,
        );
        final theirCopy = seed('oweloop-receipt-3.pdf', hours: 25);
        // No original in this account: not this account's copy to remove.
        final orphan = seed('oweloop-receipt-4.pdf', hours: 25);
        await share(sharing(copy: false));
        expect((old.existsSync(), oldCopy.existsSync()), (false, false));
        expect((fresh.existsSync(), freshCopy.existsSync()), (true, true));
        expect((theirs.existsSync(), theirCopy.existsSync()), (true, true));
        expect(orphan.existsSync(), isTrue);
      },
    );

    test(
      'cleanup leaves a link and its target',
      () async {
        final target = File('${root.path}${sep}oweloop-target.pdf')
          ..writeAsBytesSync(receiptPdf);
        original('account-a', 'oweloop-link.pdf');
        final link = Link(plugin('oweloop-link.pdf'))
          ..createSync(target.path, recursive: true);
        await sharing().clearAccount('account-a');
        expect((link.existsSync(), target.existsSync()), (true, true));
      },
      // Creating a link needs a privilege Windows does not grant by default.
      skip: Platform.isWindows ? 'links need a Windows privilege' : false,
    );

    // Dart's Link needs a privilege Windows does not grant by default; a
    // directory junction does not, and Dart reports one as a link.
    Future<bool> linkFolder(String target) async {
      if (!Platform.isWindows) {
        Link(folder()).createSync(target);
        return true;
      }
      final made = await Process.run('cmd', [
        '/c',
        'mklink',
        '/J',
        folder(),
        target,
      ]);
      return made.exitCode == 0;
    }

    test('cleanup does not follow a plugin folder that is a link', () async {
      final outside = await Directory.systemTemp.createTemp(
        'oweloop-plugin-outside-',
      );
      final link = Link(folder());
      addTearDown(() async {
        if (link.existsSync()) link.deleteSync();
        if (await outside.exists()) await outside.delete(recursive: true);
      });
      final name = 'oweloop-receipt-1.pdf';
      final target = File('${outside.path}$sep$name')
        ..writeAsBytesSync(receiptPdf);
      if (!await linkFolder(outside.path)) {
        markTestSkipped('this machine cannot create a directory link');
        return;
      }
      expect(
        FileSystemEntity.typeSync(folder(), followLinks: false),
        FileSystemEntityType.link,
      );
      // Control: through the link, the target is reachable by the copy's path.
      expect(File(plugin(name)).existsSync(), isTrue);
      final kept = original('account-a', name);
      await sharing().clearAccount('account-a');
      expect(kept.existsSync(), isFalse, reason: 'the account file is cleared');
      expect(target.existsSync(), isTrue, reason: 'outside the cache');
      expect(link.existsSync(), isTrue);
      final old = original('account-a', name, hours: 25);
      await share(sharing(copy: false));
      expect(old.existsSync(), isFalse, reason: 'the prune ran');
      expect(target.existsSync(), isTrue);
    });

    group('a copy that cannot be deleted keeps its original', () {
      // Every plugin copy refuses deletion, as a locked file can on Windows.
      // An I/O override behaves the same on every platform; permissions do not.
      late _UndeletableCopies overrides;
      Future<T> obstructed<T>(Future<T> Function() body) {
        overrides = _UndeletableCopies(folder());
        return IOOverrides.runWithIOOverrides(body, overrides);
      }

      final denied = throwsA(
        isA<FileSystemException>().having((e) => e.message, 'message', _denied),
      );
      test('so an interrupted account cleanup can be retried', () async {
        final file = original('account-a', 'oweloop-receipt-1.pdf');
        final copy = seed('oweloop-receipt-1.pdf');
        await expectLater(
          obstructed(() => sharing().clearAccount('account-a')),
          denied,
        );
        expect((file.existsSync(), copy.existsSync()), (true, true));
        await sharing().clearAccount('account-a');
        expect((file.existsSync(), copy.existsSync()), (false, false));
      });
      test('so an interrupted prune can be retried', () async {
        final old = original('account-a', 'oweloop-receipt-1.pdf', hours: 25);
        final copy = seed('oweloop-receipt-1.pdf');
        expect(
          await obstructed(() => share(sharing(copy: false))),
          ShareResultStatus.success,
          reason: 'an automatic prune is best effort',
        );
        expect(overrides.deletes, 1, reason: 'the prune tried the copy');
        expect((old.existsSync(), copy.existsSync()), (true, true));
        await share(sharing(copy: false));
        expect((old.existsSync(), copy.existsSync()), (false, false));
      });
      test('on dismissal or failure, for the prune to find later', () async {
        final account = Directory(
          '${root.path}${sep}oweloop_exports${sep}account-a',
        );
        for (final (status, fail) in [
          (ShareResultStatus.dismissed, false),
          (null, true),
        ]) {
          await expectLater(
            obstructed(() => share(sharing(status: status, fail: fail))),
            fail ? transportError : denied,
            reason: '$status fail=$fail',
          );
          expect(overrides.deletes, 1, reason: 'one cleanup attempt');
          final kept = File(account.listSync().single.path);
          expect(pluginFiles(), [plugin(kept.uri.pathSegments.last)]);
          kept.setLastModifiedSync(
            DateTime.now().subtract(const Duration(hours: 25)),
          );
          await share(sharing(copy: false));
          expect(kept.existsSync(), isFalse);
          expect(pluginFiles(), isEmpty);
          account.deleteSync(recursive: true);
        }
      });
    });

    group('a copy the plugin already removed counts as cleaned up', () {
      // Every plugin copy reports itself missing when deleted, as when the
      // plugin empties its folder between the type check and the deletion.
      Future<T> vanished<T>(Future<T> Function() body) =>
          IOOverrides.runWithIOOverrides(
            body,
            _UndeletableCopies(folder(), missing: true),
          );
      List<String> originals() => Directory(
        '${root.path}${sep}oweloop_exports${sep}account-a',
      ).listSync().map((e) => e.path).toList();
      test('by account cleanup, which deletes the original', () async {
        original('account-a', 'oweloop-receipt-1.pdf');
        seed('oweloop-receipt-1.pdf');
        await vanished(() => sharing().clearAccount('account-a'));
        expect(originals(), isEmpty);
      });
      test('by the prune, which deletes the original', () async {
        final old = original('account-a', 'oweloop-receipt-1.pdf', hours: 25);
        seed('oweloop-receipt-1.pdf');
        await vanished(() => share(sharing(copy: false)));
        expect(old.existsSync(), isFalse);
        expect(originals(), hasLength(1), reason: 'the new share is kept');
      });
      test('on dismissal, which stays dismissed', () async {
        expect(
          await vanished(
            () => share(sharing(status: ShareResultStatus.dismissed)),
          ),
          ShareResultStatus.dismissed,
        );
        expect(originals(), isEmpty);
      });
      test('on failure, which reports the transport error', () async {
        await expectLater(
          vanished(() => share(sharing(fail: true))),
          transportError,
        );
        expect(originals(), isEmpty);
      });
    });

    test('an absent or non-directory plugin path is left alone', () async {
      final service = sharing(status: ShareResultStatus.dismissed);
      original('account-a', 'oweloop-receipt-1.pdf');
      await service.clearAccount('account-a');
      original('account-a', 'oweloop-receipt-1.pdf');
      File(folder()).createSync();
      await expectLater(service.clearAccount('account-a'), completes);
      expect(File(folder()).existsSync(), isTrue);
    });
  });
}

const _denied = 'Access is denied';

/// Files inside [folder] fail to delete, as denied or, when [missing], as
/// already gone; every other file is real. [deletes] counts the attempts.
final class _UndeletableCopies extends IOOverrides {
  _UndeletableCopies(this.folder, {this.missing = false});
  final String folder;
  final bool missing;
  int deletes = 0;
  @override
  File createFile(String path) =>
      path.substring(0, path.lastIndexOf(Platform.pathSeparator)) == folder
      ? _Undeletable(path, this)
      : super.createFile(path);
}

class _Undeletable implements File {
  _Undeletable(this.path, this.overrides);
  @override
  final String path;
  final _UndeletableCopies overrides;
  @override
  Future<File> delete({bool recursive = false}) async {
    overrides.deletes++;
    throw overrides.missing
        ? PathNotFoundException(path, const OSError('missing', 2))
        : FileSystemException(_denied, path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
