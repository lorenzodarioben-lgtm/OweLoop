import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:share_plus/share_plus.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';

import '../../fakes/authentication_fakes.dart';
import '../../fakes/session_fakes.dart';

void main() {
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('oweloop-export-test-');
  });
  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });
  test(
    'CSV uses UTF8, private account cache, MIME and cancellation cleanup',
    () async {
      String? sharedPath;
      final service = ExportSharing(
        currentAccountId: () => 'account-a',
        temporaryDirectory: () async => root,
        transport: (params) async {
          final file = params.files!.single;
          sharedPath = file.path;
          expect(file.path, startsWith(root.path));
          expect(file.path, contains('account-a'));
          expect(file.mimeType, 'text/csv');
          expect(params.fileNameOverrides!.single, endsWith('.csv'));
          expect(
            utf8.decode(await file.readAsBytes()),
            'Caffè, 9223372036854775807',
          );
          return const ShareResult('', ShareResultStatus.dismissed);
        },
      );
      final result = await service.share(
        accountId: 'account-a',
        document: ExportDocument(
          kind: 'expenses',
          text: 'Caffè, 9223372036854775807',
          isJson: false,
        ),
        origin: const Rect.fromLTWH(0, 0, 50, 50),
      );
      expect(result, ShareResultStatus.dismissed);
      expect(await File(sharedPath!).exists(), isFalse);
      expect(shareOutcomeMessage(result), 'Sharing cancelled.');
    },
  );
  test(
    'JSON handoff retains only a private temporary file and never claims a save',
    () async {
      final service = ExportSharing(
        currentAccountId: () => 'account-a',
        temporaryDirectory: () async => root,
        transport: (params) async {
          expect(params.files!.single.mimeType, 'application/json');
          expect(params.fileNameOverrides!.single, endsWith('.json'));
          return const ShareResult('', ShareResultStatus.unavailable);
        },
      );
      final status = await service.share(
        accountId: 'account-a',
        document: ExportDocument(
          kind: 'personal-data',
          text: '{"amount_minor":"9223372036854775807"}',
          isJson: true,
        ),
        origin: const Rect.fromLTWH(0, 0, 50, 50),
      );
      expect(shareOutcomeMessage(status), contains('did not report'));
      expect(root.listSync(recursive: true).whereType<File>().length, 1);
      await service.clearAccount('account-a');
      expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
    },
  );
  test('account switch and invalid kind cannot disclose a file', () async {
    var account = 'account-a';
    var calls = 0;
    final service = ExportSharing(
      currentAccountId: () => account,
      temporaryDirectory: () async {
        account = 'account-b';
        return root;
      },
      transport: (params) async {
        calls++;
        return const ShareResult('', ShareResultStatus.success);
      },
    );
    await expectLater(
      service.share(
        accountId: 'account-a',
        document: ExportDocument(
          kind: 'expenses',
          text: 'private',
          isJson: false,
        ),
        origin: const Rect.fromLTWH(0, 0, 50, 50),
      ),
      throwsStateError,
    );
    expect(calls, 0);
    expect(root.listSync(recursive: true).whereType<File>(), isEmpty);
  });
  test('account cleanup completes when the account never exported', () async {
    final service = ExportSharing(
      currentAccountId: () => 'account-a',
      temporaryDirectory: () async => root,
      transport: (_) async => throw StateError('no share expected'),
    );
    await expectLater(service.clearAccount('account-a'), completes);
    expect(root.listSync(), isEmpty);
  });
  group('cleanup of private files', () {
    final sep = Platform.pathSeparator;
    String account(String id) => '${root.path}${sep}oweloop_exports$sep$id';
    String copyOf(String name) => '${root.path}${sep}share_plus$sep$name';
    File seed(String path) => File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync('private');
    File seedAged(String path, {required int hours}) => seed(path)
      ..setLastModifiedSync(DateTime.now().subtract(Duration(hours: hours)));
    Set<String> namesIn(String path) => {
      for (final entity in Directory(path).listSync())
        entity.uri.pathSegments.last,
    };
    ExportSharing service([
      Future<ShareResult> Function(ShareParams)? transport,
      String? Function()? accountId,
    ]) => ExportSharing(
      currentAccountId: accountId ?? () => 'account-a',
      temporaryDirectory: () async => root,
      transport:
          transport ?? (_) async => throw StateError('no share expected'),
    );
    // Two shares in one test use two kinds: the kind is part of the filename.
    Future<ShareResultStatus> export(
      ExportSharing service, {
      String accountId = 'account-a',
      String kind = 'expenses',
      bool Function()? isCurrent,
    }) => service.share(
      accountId: accountId,
      document: ExportDocument(kind: kind, text: 'new $kind', isJson: false),
      origin: const Rect.fromLTWH(0, 0, 50, 50),
      isCurrent: isCurrent,
    );
    const blocked = 'oweloop-a-1.csv';
    String mine(String name) => '${account('account-a')}$sep$name';
    Future<ShareResult> shared(ShareParams _) async =>
        const ShareResult('', ShareResultStatus.success);
    // The text of each kind of export that [export] left in the account folder.
    Map<String, String> exportsIn(String id) => {
      for (final file in Directory(account(id)).listSync().whereType<File>())
        if (RegExp(
              r'^oweloop-([a-z]{2,})-',
            ).firstMatch(file.uri.pathSegments.last)
            case final match?)
          match[1]!: file.readAsStringSync(),
    };

    // Listing order is unspecified, so the override fixes it. Visited first,
    // the blocked file is what stopping at the first failure would get wrong;
    // visited last, the cleanup must still report it.
    for (final blockedLast in [false, true]) {
      final order = blockedLast ? 'visited last' : 'visited first';
      void expectOrder(_Cleanup overrides, List<String> names) {
        expect(overrides.listed, hasLength(names.length));
        expect(
          blockedLast ? overrides.listed.last : overrides.listed.first,
          blocked,
          reason: 'the override fixes the order the cleanup visits',
        );
      }

      test('still removes the account\'s other files and reports the '
          'failure, blocked file $order', () async {
        final names = [blocked, 'oweloop-a-2.csv', 'oweloop-a-3.pdf'];
        for (final name in names) {
          seed('${account('account-a')}$sep$name');
          seed(copyOf(name));
        }
        final theirs = seed('${account('account-b')}${sep}oweloop-b-1.csv');
        final theirCopy = seed(copyOf('oweloop-b-1.csv'));
        final foreign = seed(copyOf('report.pdf'));
        // The blocked file's plugin copy refuses deletion, which keeps it.
        final overrides = _Cleanup(
          account('account-a'),
          '${account('account-a')}$sep$blocked',
          blockedLast: blockedLast,
          deniedCopy: copyOf(blocked),
        );
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => service().clearAccount('account-a'),
            overrides,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expectOrder(overrides, names);
        expect(overrides.denied, 1);
        final left = Directory(account('account-a')).listSync();
        expect(left.map((e) => e.uri.pathSegments.last), [blocked]);
        for (final name in names.where((n) => n != blocked)) {
          expect(File(copyOf(name)).existsSync(), isFalse, reason: name);
        }
        expect(File(copyOf(blocked)).existsSync(), isTrue);
        expect(
          (theirs.existsSync(), theirCopy.existsSync(), foreign.existsSync()),
          (true, true, true),
          reason: 'another account and foreign files are never touched',
        );
        // A retry once the obstruction is gone finishes the cleanup.
        await service().clearAccount('account-a');
        expect(Directory(account('account-a')).listSync(), isEmpty);
        expect(File(copyOf(blocked)).existsSync(), isFalse);
        expect((theirs.existsSync(), theirCopy.existsSync()), (true, true));
      });

      test('still removes the others when an account file itself fails, '
          'blocked file $order', () async {
        final names = [blocked, 'oweloop-a-2.csv', 'oweloop-a-3.csv'];
        for (final name in names) {
          seed('${account('account-a')}$sep$name');
          seed(copyOf(name));
        }
        final theirs = seed('${account('account-b')}${sep}oweloop-b-1.csv');
        // The blocked file refuses deletion after its plugin copy is gone.
        final blockedPath = '${account('account-a')}$sep$blocked';
        final overrides = _Cleanup(
          account('account-a'),
          blockedPath,
          blockedLast: blockedLast,
          denyAccountFile: true,
        );
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => service().clearAccount('account-a'),
            overrides,
          ),
          throwsA(isA<FileSystemException>()),
        );
        expectOrder(overrides, names);
        expect(overrides.denied, 1);
        final left = Directory(account('account-a')).listSync();
        expect(left.map((e) => e.path), [blockedPath]);
        for (final name in names) {
          expect(File(copyOf(name)).existsSync(), isFalse, reason: name);
        }
        expect(theirs.existsSync(), isTrue, reason: 'another account is kept');
        // A retry once the obstruction is gone finishes the cleanup.
        await service().clearAccount('account-a');
        expect(Directory(account('account-a')).listSync(), isEmpty);
        expect(theirs.existsSync(), isTrue);
      });

      for (final (fails, copyDenied, fileDenied, undated) in [
        ('a plugin copy cannot be deleted', true, false, false),
        ('a file cannot be deleted', false, true, false),
        ('a file age cannot be read', false, false, true),
      ]) {
        test('the 24-hour prune still removes other stale files and lets the '
            'share continue when $fails, blocked file $order', () async {
          final stale = [blocked, 'oweloop-a-2.csv', 'oweloop-a-3.pdf'];
          const fresh = 'oweloop-a-4.csv';
          for (final name in stale) {
            seedAged('${account('account-a')}$sep$name', hours: 25);
            seed(copyOf(name));
          }
          seedAged('${account('account-a')}$sep$fresh', hours: 23);
          seed(copyOf(fresh));
          final theirs = seedAged(
            '${account('account-b')}${sep}oweloop-b-1.csv',
            hours: 25,
          );
          final theirCopy = seed(copyOf('oweloop-b-1.csv'));
          final foreign = seedAged(copyOf('report.pdf'), hours: 25);
          final blockedPath = '${account('account-a')}$sep$blocked';
          final overrides = _Cleanup(
            account('account-a'),
            blockedPath,
            blockedLast: blockedLast,
            deniedCopy: copyDenied ? copyOf(blocked) : null,
            denyAccountFile: fileDenied,
            undatedAccountFile: undated,
          );
          expect(
            await IOOverrides.runWithIOOverrides(
              () => export(service(shared)),
              overrides,
            ),
            ShareResultStatus.success,
          );
          expectOrder(overrides, [...stale, fresh]);
          expect(overrides.denied, 1);
          expect(exportsIn('account-a'), {'expenses': 'new expenses'});
          expect(
            namesIn(account('account-a')),
            allOf(hasLength(3), containsAll([blocked, fresh])),
            reason: 'other stale files go, a fresh and the new one stay',
          );
          expect(namesIn('${root.path}${sep}share_plus'), {
            if (!fileDenied) blocked,
            fresh,
            'oweloop-b-1.csv',
            'report.pdf',
          });
          expect(
            (theirs.existsSync(), theirCopy.existsSync(), foreign.existsSync()),
            (true, true, true),
            reason: 'another account and foreign files are never touched',
          );
          // The next share once the obstruction is gone prunes the rest.
          final status = await export(service(shared));
          expect(status, ShareResultStatus.success);
          final left = namesIn(account('account-a'));
          expect(left, hasLength(3), reason: 'the fresh and both new files');
          expect(left, contains(fresh));
          expect(left, isNot(contains(blocked)));
          expect(File(copyOf(blocked)).existsSync(), isFalse);
        });
      }

      test('two failures let a share continue, and account cleanup reports '
          'the first, blocked file $order', () async {
        const other = 'oweloop-a-2.csv';
        for (final name in [blocked, other]) {
          seedAged('${account('account-a')}$sep$name', hours: 25);
          seed(copyOf(name));
        }
        final blockedPath = '${account('account-a')}$sep$blocked';
        _Cleanup obstruct() => _Cleanup(
          account('account-a'),
          blockedPath,
          blockedLast: blockedLast,
          deniedCopy: copyOf(other),
          denyAccountFile: true,
        );
        var overrides = obstruct();
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => service().clearAccount('account-a'),
            overrides,
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.path,
              'path',
              blockedLast ? copyOf(other) : blockedPath,
            ),
          ),
        );
        expectOrder(overrides, [blocked, other]);
        expect(overrides.denied, 2, reason: 'both files are attempted');
        overrides = obstruct();
        expect(
          await IOOverrides.runWithIOOverrides(
            () => export(service(shared)),
            overrides,
          ),
          ShareResultStatus.success,
        );
        expectOrder(overrides, [blocked, other]);
        expect(overrides.denied, 2, reason: 'both files are attempted');
        expect(exportsIn('account-a'), {'expenses': 'new expenses'});
      });
    }

    test('two failures do not keep a stale file visited after them', () async {
      const names = [blocked, 'oweloop-a-2.csv', 'oweloop-a-3.csv'];
      for (final name in names) {
        seedAged(mine(name), hours: 25);
        seed(copyOf(name));
      }
      final overrides = _Cleanup(
        account('account-a'),
        mine(blocked),
        blockedLast: false,
        deniedCopy: copyOf(names[1]),
        denyAccountFile: true,
      );
      expect(
        await IOOverrides.runWithIOOverrides(
          () => export(service(shared)),
          overrides,
        ),
        ShareResultStatus.success,
      );
      expect(overrides.listed, names);
      expect(
        namesIn(account('account-a')),
        allOf(
          hasLength(3),
          containsAll([blocked, names[1]]),
          isNot(contains(names[2])),
        ),
        reason: 'the two undeletable files and the new one',
      );
    });

    test('each cleanup skips a directory and never follows links', () async {
      final inner = seedAged(mine('a-folder${sep}inner.csv'), hours: 25);
      final (folder, stale) = (account('account-a'), File(mine(blocked)));
      for (final (run, opened) in [
        (() => export(service(shared)), 1),
        (() => service().clearAccount('account-a'), 0),
      ]) {
        seedAged(stale.path, hours: 25);
        final overrides = _Cleanup(folder, stale.path, blockedLast: true);
        await IOOverrides.runWithIOOverrides(run, overrides);
        expect((inner.existsSync(), stale.existsSync()), (true, false));
        expect(overrides.listed.last, blocked, reason: 'the folder is first');
        expect(overrides.followedLinks, [false]);
        expect(overrides.opened, hasLength(opened), reason: 'the new file');
      }
    });

    test('an account change during the prune writes no file', () async {
      var current = 'account-a';
      final stale = seedAged(mine(blocked), hours: 25);
      final overrides = _Cleanup(
        account('account-a'),
        stale.path,
        blockedLast: false,
        onDelete: () => current = 'account-b',
      );
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => export(service(null, () => current)),
          overrides,
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'Account changed. Generate a new export.',
          ),
        ),
      );
      expect((current, stale.existsSync()), ('account-b', false));
      expect(overrides.opened, isEmpty, reason: 'no new file is opened');
    });

    test('an account change while the file is written stops the handoff and '
        'removes the file', () async {
      var current = 'account-a';
      final overrides = _Cleanup(
        account('account-a'),
        mine(blocked),
        blockedLast: false,
        onWrite: () => current = 'account-b',
      );
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => export(
            service((_) async => fail('nothing is handed off'), () => current),
          ),
          overrides,
        ),
        throwsStateError,
      );
      expect((current, overrides.opened.length), ('account-b', 1));
      expect(namesIn(account('account-a')), isEmpty);
    });

    group('an export whose request', () {
      final stopped = throwsA(
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'The sharing request is no longer current.',
        ),
      );

      test('is no longer current touches no folder', () async {
        await expectLater(export(service(), isCurrent: () => false), stopped);
        expect(root.listSync(), isEmpty);
      });

      test('ends during the prune writes no file', () async {
        var current = true;
        seedAged(mine(blocked), hours: 25);
        final overrides = _Cleanup(
          account('account-a'),
          mine(blocked),
          blockedLast: false,
          onDelete: () => current = false,
        );
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => export(service(), isCurrent: () => current),
            overrides,
          ),
          stopped,
        );
        expect(current, isFalse);
        expect(overrides.opened, isEmpty, reason: 'no new file is opened');
        expect(namesIn(account('account-a')), isEmpty);
      });

      test('ends while the file is written hands off nothing and removes the '
          'file', () async {
        var current = true;
        final overrides = _Cleanup(
          account('account-a'),
          mine(blocked),
          blockedLast: false,
          onWrite: () => current = false,
        );
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => export(service(), isCurrent: () => current),
            overrides,
          ),
          stopped,
        );
        expect((current, overrides.opened.length), (false, 1));
        expect(namesIn(account('account-a')), isEmpty);
      });

      test('stays current is handed off', () async {
        expect(
          await export(service(shared), isCurrent: () => true),
          ShareResultStatus.success,
        );
        expect(exportsIn('account-a'), {'expenses': 'new expenses'});
      });
    });

    test('a cleanup failure keeps the stack of the failed deletion', () async {
      seed(mine(blocked));
      final stack = await IOOverrides.runWithIOOverrides(
        () => service()
            .clearAccount('account-a')
            .then<StackTrace?>((_) => null, onError: (_, StackTrace s) => s),
        _Cleanup(
          account('account-a'),
          mine(blocked),
          blockedLast: false,
          denyAccountFile: true,
        ),
      );
      expect('$stack', contains('_AccountFile.delete'));
    });

    test('a folder that cannot be listed fails account cleanup, not a '
        'share', () async {
      seedAged(mine(blocked), hours: 25);
      final overrides = _Cleanup(
        account('account-a'),
        mine(blocked),
        blockedLast: false,
        denyListing: true,
      );
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => service().clearAccount('account-a'),
          overrides,
        ),
        throwsA(isA<FileSystemException>()),
      );
      expect(
        await IOOverrides.runWithIOOverrides(
          () => export(service(shared)),
          overrides,
        ),
        ShareResultStatus.success,
      );
      expect(overrides.denied, 2);
      expect(exportsIn('account-a'), {'expenses': 'new expenses'});
      expect(File(mine(blocked)).existsSync(), isTrue);
    });

    test('an unexpected error fails account cleanup and a share, and keeps '
        'no other file', () async {
      const other = 'oweloop-a-2.csv';
      for (final name in [blocked, other]) {
        seedAged(mine(name), hours: 25);
      }
      final overrides = _Cleanup(
        account('account-a'),
        mine(blocked),
        blockedLast: false,
        onDelete: () => throw ArgumentError('unusable name'),
      );
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => service().clearAccount('account-a'),
          overrides,
        ),
        throwsArgumentError,
      );
      expect(overrides.listed, [blocked, other], reason: 'the failing first');
      expect(namesIn(account('account-a')), {blocked});
      overrides.listed.clear();
      seedAged(mine(other), hours: 25);
      await expectLater(
        IOOverrides.runWithIOOverrides(() => export(service()), overrides),
        throwsArgumentError,
      );
      expect(overrides.listed, [blocked, other], reason: 'the failing first');
      expect(overrides.opened, isEmpty, reason: 'no new file is opened');
      expect(namesIn(account('account-a')), {blocked});
    });

    for (final blockedLast in [false, true]) {
      test('an unexpected error is reported over a file system error, '
          '${blockedLast ? 'after' : 'before'} it', () async {
        const other = 'oweloop-a-2.csv';
        for (final name in [blocked, other]) {
          seedAged(mine(name), hours: 25);
          seed(copyOf(name));
        }
        for (final run in [
          () => service().clearAccount('account-a'),
          () => export(service()),
        ]) {
          final overrides = _Cleanup(
            account('account-a'),
            mine(blocked),
            blockedLast: blockedLast,
            deniedCopy: copyOf(other),
            onDelete: () => throw ArgumentError('unusable name'),
          );
          await expectLater(
            IOOverrides.runWithIOOverrides(run, overrides),
            throwsArgumentError,
          );
          expect(overrides.denied, 1, reason: 'both files are attempted');
        }
      });
    }

    for (final change in ['the account', 'the request']) {
      test('$change changing during a prune that fails still stops the '
          'share', () async {
        var changed = false;
        seedAged(mine(blocked), hours: 25);
        final overrides = _Cleanup(
          account('account-a'),
          mine(blocked),
          blockedLast: false,
          denyAccountFile: true,
          onDelete: () => changed = true,
        );
        final accountChanges = change == 'the account';
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () =>
                service(
                  null,
                  () => changed && accountChanges ? 'account-b' : 'account-a',
                ).shareFile(
                  accountId: 'account-a',
                  kind: 'receipt',
                  extension: 'pdf',
                  mimeType: 'application/pdf',
                  bytes: Uint8List(1),
                  title: 'receipt',
                  origin: Rect.zero,
                  isCurrent: () => accountChanges || !changed,
                ),
            overrides,
          ),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              accountChanges
                  ? 'Account changed. Generate a new export.'
                  : 'The sharing request is no longer current.',
            ),
          ),
        );
        expect((changed, overrides.denied), (true, 1));
        expect(overrides.opened, isEmpty, reason: 'no new file is opened');
        expect(namesIn(account('account-a')), {blocked});
      });
    }

    group('a file that vanishes', () {
      // Account cleanup reads no dates.
      for (final (step, run) in [
        (_Step.date, 'a share'),
        (_Step.copy, 'a share'),
        (_Step.file, 'a share'),
        (_Step.copy, 'account cleanup'),
        (_Step.file, 'account cleanup'),
      ]) {
        test('before its ${step.name} step counts as cleaned up by $run, which '
            'removes the others', () async {
          const names = [blocked, 'oweloop-a-2.csv', 'oweloop-a-3.pdf'];
          for (final name in names) {
            seedAged(mine(name), hours: 25);
            seed(copyOf(name));
          }
          final overrides = _Cleanup(
            account('account-a'),
            mine(blocked),
            blockedLast: false,
          );
          // The file system itself then reports the file as missing.
          overrides.hook(step, () {
            final copy = File(copyOf(blocked));
            if (copy.existsSync()) copy.deleteSync();
            File(mine(blocked)).deleteSync();
          });
          final shares = run == 'a share';
          await IOOverrides.runWithIOOverrides(
            () => shares
                ? export(service(shared))
                : service().clearAccount('account-a'),
            overrides,
          );
          expect(overrides.listed, names);
          expect(overrides.missing, contains(step));
          expect(namesIn(account('account-a')), hasLength(shares ? 1 : 0));
          expect(namesIn('${root.path}${sep}share_plus'), isEmpty);
        });
      }

      // The plugin's copy is found only by the name of the vanished file.
      for (final copyDenied in [false, true]) {
        test(
          'before its age is read ${copyDenied ? 'does not stop a share '
                    'when its plugin copy cannot be deleted' : 'leaves no plugin copy behind'}',
          () async {
            seedAged(mine(blocked), hours: 25);
            seed(copyOf(blocked));
            final foreign = seed(copyOf('oweloop-b-1.csv'));
            final overrides = _Cleanup(
              account('account-a'),
              mine(blocked),
              blockedLast: false,
              deniedCopy: copyDenied ? copyOf(blocked) : null,
            )..hook(_Step.date, () => File(mine(blocked)).deleteSync());
            expect(
              await IOOverrides.runWithIOOverrides(
                () => export(service(shared)),
                overrides,
              ),
              ShareResultStatus.success,
            );
            expect(overrides.missing, contains(_Step.date));
            expect(overrides.denied, copyDenied ? 1 : 0);
            expect(File(copyOf(blocked)).existsSync(), copyDenied);
            expect(foreign.existsSync(), isTrue, reason: 'not listed here');
            expect(exportsIn('account-a'), {'expenses': 'new expenses'});
          },
        );
      }

      test('does not hide another file\'s genuine failure', () async {
        const other = 'oweloop-a-2.csv';
        for (final name in [blocked, other]) {
          seed(mine(name));
          seed(copyOf(name));
        }
        final overrides = _Cleanup(
          account('account-a'),
          mine(blocked),
          blockedLast: false,
          deniedCopy: copyOf(other),
        )..hook(_Step.file, () => File(mine(blocked)).deleteSync());
        await expectLater(
          IOOverrides.runWithIOOverrides(
            () => service().clearAccount('account-a'),
            overrides,
          ),
          throwsA(
            isA<FileSystemException>().having(
              (e) => e.path,
              'path',
              copyOf(other),
            ),
          ),
        );
        expect(overrides.missing, [_Step.file]);
        expect(namesIn(account('account-a')), {other});
      });

      test('during its own handoff leaves a dismissal dismissed', () async {
        final status = await export(
          service((params) async {
            File(params.files!.single.path).deleteSync();
            return const ShareResult('', ShareResultStatus.dismissed);
          }),
        );
        expect(status, ShareResultStatus.dismissed);
        expect(namesIn(account('account-a')), isEmpty);
      });
    });

    test('a dismissal reports its own file that cannot be deleted', () async {
      final overrides = _Cleanup(
        account('account-a'),
        mine(blocked),
        blockedLast: false,
        denyNewFile: true,
      );
      String? path;
      await expectLater(
        IOOverrides.runWithIOOverrides(
          () => export(
            service((params) async {
              path = params.files!.single.path;
              return const ShareResult('', ShareResultStatus.dismissed);
            }),
          ),
          overrides,
        ),
        throwsA(
          isA<FileSystemException>().having(
            (e) => e.path == path,
            'own file',
            isTrue,
          ),
        ),
      );
      expect((path == null, overrides.denied), (false, 1));
      expect(File(path!).existsSync(), isTrue);
    });

    // One service refuses a second share while one is open, so these use two:
    // cleanup must still hold when a share that outlived its limit overlaps.
    group('two at once', () {
      // Starts [first] and holds it at [step] of its first stale file until
      // [second] is done, so the two never delete one file at the same instant:
      // Windows can report that as access denied instead of a missing file.
      // [second] uses the real file system unless it sets its own overrides.
      Future<_Cleanup> overlap(
        _Step step,
        Future<Object?> Function() first,
        Future<void> Function() second, {
        bool denyAccountFile = false,
      }) async {
        final reached = Completer<void>(), release = Completer<void>();
        final overrides = _Cleanup(
          account('account-a'),
          mine(blocked),
          blockedLast: false,
          denyAccountFile: denyAccountFile,
        );
        overrides.hook(step, () {
          reached.complete();
          return release.future;
        });
        final held = IOOverrides.runWithIOOverrides(first, overrides);
        // Reported by the final await, also when it fails before that.
        held.ignore();
        await Future.any([reached.future, held]);
        expect(reached.isCompleted, isTrue, reason: 'held at ${step.name}');
        await second();
        release.complete();
        await held;
        return overrides;
      }

      const stale = [blocked, 'oweloop-a-2.csv'];
      const fresh = 'oweloop-a-3.csv';
      void seedAccountA() {
        for (final name in stale) {
          seedAged(mine(name), hours: 25);
          seed(copyOf(name));
        }
        seedAged(mine(fresh), hours: 23);
        seed(copyOf(fresh));
      }

      for (final step in _Step.values) {
        test('shares of one account both succeed when one prunes the other\'s '
            'stale files before the ${step.name} step', () async {
          seedAccountA();
          final read = <String>[];
          ExportSharing sharing() => service((params) async {
            read.add(File(params.files!.single.path).readAsStringSync());
            return const ShareResult('', ShareResultStatus.success);
          });
          final overrides = await overlap(
            step,
            () => export(sharing(), kind: 'first'),
            () async {
              await export(sharing(), kind: 'second');
              expect(read, ['new second'], reason: 'the first is still held');
              expect(File(mine(blocked)).existsSync(), isFalse);
            },
          );
          expect(overrides.missing, contains(step));
          expect(read, ['new second', 'new first']);
          expect(exportsIn('account-a'), {
            'first': 'new first',
            'second': 'new second',
          });
          expect(
            namesIn(account('account-a')),
            allOf(hasLength(3), contains(fresh)),
          );
          expect(namesIn('${root.path}${sep}share_plus'), {fresh});
        });
      }

      test('shares of one account both continue past the same undeletable '
          'file', () async {
        seedAccountA();
        final overrides = await overlap(
          _Step.date,
          () => export(service(shared), kind: 'first'),
          () async {
            final own = _Cleanup(
              account('account-a'),
              mine(blocked),
              blockedLast: false,
              denyAccountFile: true,
            );
            await IOOverrides.runWithIOOverrides(
              () => export(service(shared), kind: 'second'),
              own,
            );
            expect(own.denied, 1);
          },
          denyAccountFile: true,
        );
        expect(overrides.denied, 1, reason: 'each share attempts it');
        expect(exportsIn('account-a'), {
          'first': 'new first',
          'second': 'new second',
        });
        expect(
          namesIn(account('account-a')),
          allOf(hasLength(4), containsAll([blocked, fresh])),
        );
      });

      for (final step in [_Step.copy, _Step.file]) {
        test('account cleanup succeeds when a share prunes a file before its '
            '${step.name} step', () async {
          seedAccountA();
          final overrides = await overlap(
            step,
            () => service().clearAccount('account-a'),
            () => export(service(shared)),
          );
          expect(overrides.missing, contains(step));
          // The export was written after the cleanup listed the folder.
          expect(namesIn(account('account-a')), hasLength(1));
          expect(exportsIn('account-a'), {'expenses': 'new expenses'});
        });
      }

      // A service whose handoffs stay open until completed by kind, and which
      // copies each file as the Android plugin does.
      (
        ExportSharing Function(),
        Map<String, Completer<ShareResultStatus>>,
        List<String>,
      )
      openSheets(List<String> kinds, String Function() current) {
        final sheets = {
          for (final kind in kinds) kind: Completer<ShareResultStatus>(),
        };
        final opened = <String>[];
        ExportSharing sharing() => service((params) async {
          final file = File(params.files!.single.path);
          final name = file.uri.pathSegments.last;
          Directory('${root.path}${sep}share_plus').createSync();
          file.copySync(copyOf(name));
          final kind = name.split('-')[1];
          opened.add(kind);
          return ShareResult('', await sheets[kind]!.future);
        }, current);
        return (sharing, sheets, opened);
      }

      Future<void> untilOpen(List<String> opened, int count) async {
        final waited = Stopwatch()..start();
        while (opened.length < count) {
          if (waited.elapsed > const Duration(seconds: 10)) {
            fail('Expected $count open share sheets, found $opened.');
          }
          await pumpEventQueue();
        }
      }

      Set<String> copiedKinds() => {
        for (final name in namesIn('${root.path}${sep}share_plus'))
          name.split('-')[1],
      };

      test('open share sheets of one account clean up only their own '
          'file', () async {
        final (sharing, sheets, opened) = openSheets([
          'first',
          'second',
        ], () => 'account-a');
        final first = export(sharing(), kind: 'first');
        final second = export(sharing(), kind: 'second');
        await untilOpen(opened, 2);
        sheets['first']!.complete(ShareResultStatus.dismissed);
        expect(await first, ShareResultStatus.dismissed);
        expect(exportsIn('account-a'), {'second': 'new second'});
        expect(copiedKinds(), {'second'}, reason: 'its sheet is still open');
        sheets['second']!.complete(ShareResultStatus.success);
        expect(await second, ShareResultStatus.success);
        expect(exportsIn('account-a'), {'second': 'new second'});
      });

      test('shares of two accounts keep to their own files', () async {
        var current = 'account-a';
        final (sharing, sheets, opened) = openSheets([
          'first',
          'second',
        ], () => current);
        final first = export(sharing(), kind: 'first');
        await untilOpen(opened, 1);
        // Stale by the time the other account shares.
        seedAccountA();
        final theirs = seedAged(
          '${account('account-b')}${sep}oweloop-b-1.csv',
          hours: 25,
        );
        current = 'account-b';
        final second = export(
          sharing(),
          accountId: 'account-b',
          kind: 'second',
        );
        await untilOpen(opened, 2);
        expect(
          theirs.existsSync(),
          isFalse,
          reason: 'account-b pruned its own',
        );
        expect(
          namesIn(account('account-a')),
          allOf(hasLength(4), containsAll([...stale, fresh])),
          reason: 'account-b never prunes account-a',
        );
        sheets['first']!.complete(ShareResultStatus.dismissed);
        expect(await first, ShareResultStatus.dismissed);
        expect(namesIn(account('account-a')), {...stale, fresh});
        expect(exportsIn('account-b'), {'second': 'new second'});
        sheets['second']!.complete(ShareResultStatus.success);
        expect(await second, ShareResultStatus.success);
        expect(exportsIn('account-b'), {'second': 'new second'});
      });

      test('a share held in its prune while another account shares stops '
          'without writing', () async {
        seedAccountA();
        final theirs = seedAged(
          '${account('account-b')}${sep}oweloop-b-1.csv',
          hours: 25,
        );
        var current = 'account-a';
        ExportSharing sharing() => service(shared, () => current);
        await expectLater(
          overlap(_Step.file, () => export(sharing(), kind: 'first'), () async {
            current = 'account-b';
            await export(sharing(), accountId: 'account-b', kind: 'second');
            expect(theirs.existsSync(), isFalse);
            expect(File(mine(blocked)).existsSync(), isTrue);
          }),
          throwsA(
            isA<StateError>().having(
              (e) => e.message,
              'message',
              'Account changed. Generate a new export.',
            ),
          ),
        );
        expect(namesIn(account('account-a')), {fresh});
        expect(exportsIn('account-b'), {'second': 'new second'});
      });
    });

    group('while one share is open', () {
      // On Android a second handoff empties the plugin's cache folder, which
      // holds the first one's copy, and takes over its result callback.
      final refused = throwsA(isA<ShareInProgressException>());
      late Duration now;
      late String current;
      late List<String> opened;
      late List<Completer<ShareResultStatus>> sheets;
      late ExportSharing sharing;
      // What the next temporary folder lookup, the first step, waits for.
      Completer<void>? holdFolder;
      setUp(() {
        now = Duration.zero;
        current = 'account-a';
        opened = [];
        sheets = [];
        holdFolder = null;
        sharing = ExportSharing(
          currentAccountId: () => current,
          temporaryDirectory: () async {
            final hold = holdFolder;
            holdFolder = null;
            await hold?.future;
            return root;
          },
          transport: (params) async {
            opened.add(params.files!.single.path);
            final sheet = Completer<ShareResultStatus>();
            sheets.add(sheet);
            return ShareResult('', await sheet.future);
          },
          uptime: () => now,
        );
      });
      Future<void> untilOpen(int count) async {
        final waited = Stopwatch()..start();
        while (opened.length < count) {
          if (waited.elapsed > const Duration(seconds: 10)) {
            fail('Expected $count share sheets, found ${opened.length}.');
          }
          await pumpEventQueue();
        }
      }

      Future<ShareResultStatus> receipt(String accountId) => sharing.shareFile(
        accountId: accountId,
        kind: 'receipt',
        extension: 'pdf',
        mimeType: 'application/pdf',
        bytes: Uint8List(1),
        title: 'receipt',
        origin: Rect.zero,
      );

      test('another is refused, never queued, and the first is '
          'undisturbed', () async {
        final first = export(sharing);
        // Still preparing, then with its sheet open.
        await expectLater(export(sharing, kind: 'second'), refused);
        await untilOpen(1);
        await expectLater(receipt('account-a'), refused);
        expect(File(opened.single).existsSync(), isTrue);
        sheets.single.complete(ShareResultStatus.success);
        expect(await first, ShareResultStatus.success);
        await pumpEventQueue();
        expect(opened, hasLength(1), reason: 'a refused share never opens');
        expect(exportsIn('account-a'), {'expenses': 'new expenses'});
        final next = receipt('account-a');
        await untilOpen(2);
        sheets.last.complete(ShareResultStatus.success);
        expect(await next, ShareResultStatus.success);
      });

      test('another account is refused too, and nothing of its share opens '
          'later', () async {
        final first = export(sharing);
        await untilOpen(1);
        current = 'account-b';
        await expectLater(export(sharing, accountId: 'account-b'), refused);
        sheets.single.complete(ShareResultStatus.dismissed);
        expect(await first, ShareResultStatus.dismissed);
        await pumpEventQueue();
        expect(opened, hasLength(1));
        expect(Directory(account('account-b')).existsSync(), isFalse);
      });

      test('a stale request hears about the account, not the open '
          'share', () async {
        final first = export(sharing);
        await untilOpen(1);
        current = 'account-b';
        await expectLater(export(sharing), throwsStateError);
        sheets.single.complete(ShareResultStatus.success);
        await first;
      });

      for (final ending in ['a dismissal', 'an error', 'a stopped request']) {
        test('$ending lets the next one start', () async {
          if (ending == 'a stopped request') {
            final hold = holdFolder = Completer();
            final first = export(sharing);
            final stopped = expectLater(first, throwsStateError);
            current = 'account-b';
            hold.complete();
            await stopped;
          } else {
            final first = export(sharing);
            await untilOpen(1);
            if (ending == 'an error') {
              final failed = expectLater(first, throwsStateError);
              sheets.single.completeError(StateError('no sheet'));
              await failed;
            } else {
              sheets.single.complete(ShareResultStatus.dismissed);
              await first;
            }
          }
          final before = opened.length;
          final next = export(sharing, accountId: current);
          await untilOpen(before + 1);
          sheets.last.complete(ShareResultStatus.success);
          expect(await next, ShareResultStatus.success);
        });
      }

      test('a result that never comes stops blocking after the limit, counted '
          'from the handoff', () async {
        final hold = holdFolder = Completer();
        final first = export(sharing);
        await pumpEventQueue();
        now = const Duration(minutes: 1);
        hold.complete();
        await untilOpen(1);
        now += ExportSharing.shareLimit - const Duration(seconds: 1);
        await expectLater(export(sharing, kind: 'second'), refused);
        now += const Duration(seconds: 1);
        final second = export(sharing, kind: 'second');
        await untilOpen(2);
        // The first ends late: it removes its own file only, and does not free
        // the slot the second now holds.
        sheets.first.complete(ShareResultStatus.dismissed);
        expect(await first, ShareResultStatus.dismissed);
        expect(exportsIn('account-a'), {'second': 'new second'});
        await expectLater(export(sharing, kind: 'third'), refused);
        sheets.last.complete(ShareResultStatus.success);
        expect(await second, ShareResultStatus.success);
      });

      test('the limit is the two minutes the message promises, on a clock that '
          'moves', () async {
        expect(ExportSharing.shareLimit, const Duration(minutes: 2));
        expect(shareInProgressMessage, contains('two minutes'));
        final uptime = service().uptime;
        final before = uptime();
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(uptime(), greaterThan(before));
      });

      // The open share is held in the service, so a new one would not see it.
      test('the app keeps one service when the account changes and while no '
          'page reads it', () async {
        final session = Session();
        final container = ProviderContainer(
          overrides: [
            authRepositoryProvider.overrideWithValue(session.auth),
            profileRepositoryProvider.overrideWithValue(session.profiles),
          ],
        );
        addTearDown(container.dispose);
        final app = container.read(exportSharingProvider);
        // The first read starts restoring the signed-in account.
        expect(app.currentAccountId(), isNull);
        await pumpEventQueue();
        expect(app.currentAccountId(), testUser.id);
        expect(container.read(exportSharingProvider), same(app));
        for (final (change, account) in [
          (SessionChange.switchAccount, otherUser.id),
          (SessionChange.signOut, null),
        ]) {
          session.emitNow(change);
          await pumpEventQueue();
          expect(app.currentAccountId(), account);
          expect(container.read(exportSharingProvider), same(app));
        }
      });

      test('a preparation that outlives the limit never opens over the share '
          'that replaced it', () async {
        final hold = holdFolder = Completer();
        final first = export(sharing);
        final late = expectLater(first, refused);
        now = ExportSharing.shareLimit;
        final second = export(sharing, kind: 'second');
        await untilOpen(1);
        hold.complete();
        await late;
        expect(opened, hasLength(1));
        expect(exportsIn('account-a'), {'second': 'new second'});
        sheets.single.complete(ShareResultStatus.success);
        expect(await second, ShareResultStatus.success);
      });
    });
  });
}

/// The awaited steps of the cleanup of one file, in order.
enum _Step { date, copy, file }

/// Lists the account directory at [directory] with the file at [blocked]
/// first, or last when [blockedLast], and the rest by path, so the order the
/// cleanup visits is fixed; [listed] records the names in that order. Deleting
/// [deniedCopy] fails as denied, and with [denyAccountFile] so does deleting
/// [blocked] itself. With [undatedAccountFile], reading the age of [blocked]
/// fails instead. With [denyListing], listing fails, and with [denyNewFile] so
/// does deleting a file opened by name. [denied] counts these failures.
/// [onDelete] and each [hook] run, and are awaited, before that step of
/// [blocked]; [missing] holds the steps that then found their file gone.
/// [opened] holds paths in [directory] opened by name; [onWrite] runs after
/// such a file is written. Everything else is real.
final class _Cleanup extends IOOverrides {
  _Cleanup(
    this.directory,
    this.blocked, {
    required this.blockedLast,
    this.deniedCopy,
    this.denyAccountFile = false,
    this.undatedAccountFile = false,
    this.denyListing = false,
    this.denyNewFile = false,
    this.onWrite,
    FutureOr<void> Function()? onDelete,
  }) {
    if (onDelete != null) hook(_Step.file, onDelete);
  }
  final String directory, blocked;
  final String? deniedCopy;
  final bool blockedLast, denyAccountFile, undatedAccountFile;
  final bool denyListing, denyNewFile;
  final void Function()? onWrite;
  final _hooks = <_Step, FutureOr<void> Function()>{};
  final missing = <_Step>[];
  final listed = <String>[], followedLinks = <bool>[], opened = <String>{};
  int denied = 0;
  void hook(_Step step, FutureOr<void> Function() run) => _hooks[step] = run;

  Future<T> run<T>(_Step step, Future<T> Function() real) async {
    // In the root zone, so a hook uses the real file system.
    await Zone.root.run(() => _hooks[step]?.call());
    try {
      return await real();
    } on PathNotFoundException {
      missing.add(step);
      rethrow;
    }
  }

  /// The plugin's copy of [blocked], built without `File` or `Directory`,
  /// which would call back into these overrides.
  late final _blockedCopy = () {
    final sep = Platform.pathSeparator;
    final parts = blocked.split(sep);
    final root = parts.sublist(0, parts.length - 3);
    return [...root, 'share_plus', parts.last].join(sep);
  }();

  @override
  File createFile(String path) {
    if (path.startsWith(directory)) {
      opened.add(path);
      if (denyNewFile || onWrite != null) {
        return _AccountFile(super.createFile(path), this);
      }
    }
    if (path == deniedCopy) return _Denied(path, this);
    return path == _blockedCopy
        ? _BlockedCopy(super.createFile(path), this)
        : super.createFile(path);
  }

  @override
  Directory createDirectory(String path) => path == directory
      ? _OrderedListing(super.createDirectory(path), this)
      : super.createDirectory(path);
}

class _Denied implements File {
  _Denied(this.path, this.overrides);
  @override
  final String path;
  final _Cleanup overrides;
  @override
  Future<File> delete({bool recursive = false}) async {
    overrides.denied++;
    throw FileSystemException('Access is denied', path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _BlockedCopy implements File {
  _BlockedCopy(this.real, this.overrides);
  final File real;
  final _Cleanup overrides;
  @override
  String get path => real.path;
  @override
  Future<File> delete({bool recursive = false}) async {
    await overrides.run(_Step.copy, real.delete);
    return this;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _OrderedListing implements Directory {
  _OrderedListing(this.real, this.overrides);
  final Directory real;
  final _Cleanup overrides;
  @override
  String get path => real.path;
  @override
  Directory get parent => real.parent;
  @override
  Future<bool> exists() => real.exists();
  @override
  Future<Directory> create({bool recursive = false}) =>
      real.create(recursive: recursive);
  @override
  List<FileSystemEntity> listSync({
    bool recursive = false,
    bool followLinks = true,
  }) {
    overrides.followedLinks.add(followLinks);
    if (overrides.denyListing) {
      overrides.denied++;
      throw FileSystemException('Directory listing failed', path);
    }
    final entities = real.listSync(
      recursive: recursive,
      followLinks: followLinks,
    );
    final rest = entities.where((e) => e.path != overrides.blocked).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    final blocked = [
      for (final entity in entities)
        if (entity.path == overrides.blocked)
          entity is File ? _AccountFile(entity, overrides) : entity,
    ];
    final ordered = overrides.blockedLast
        ? [...rest, ...blocked]
        : [...blocked, ...rest];
    overrides.listed.addAll(ordered.map((e) => e.uri.pathSegments.last));
    return ordered;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _AccountFile implements File {
  _AccountFile(this.real, this.overrides);
  final File real;
  final _Cleanup overrides;
  @override
  String get path => real.path;
  @override
  Uri get uri => real.uri;
  @override
  Future<DateTime> lastModified() async {
    if (!overrides.undatedAccountFile) {
      return overrides.run(_Step.date, real.lastModified);
    }
    overrides.denied++;
    throw FileSystemException('Cannot retrieve modification time', path);
  }

  @override
  Future<File> delete({bool recursive = false}) async {
    await overrides.run(_Step.file, () async {
      if (!overrides.denyAccountFile &&
          !overrides.undatedAccountFile &&
          !overrides.denyNewFile) {
        return real.delete();
      }
      overrides.denied++;
      throw FileSystemException('Access is denied', path);
    });
    return this;
  }

  @override
  Future<File> writeAsBytes(
    List<int> bytes, {
    FileMode mode = FileMode.write,
    bool flush = false,
  }) async {
    await real.writeAsBytes(bytes, mode: mode, flush: flush);
    overrides.onWrite?.call();
    return this;
  }

  @override
  Future<bool> exists() => real.exists();

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
