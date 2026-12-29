import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oweloop/core/operations/export_sharing.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/expenses/data/receipts_repository.dart';
import 'package:oweloop/features/expenses/presentation/expense_receipts_section.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../fakes/authentication_fakes.dart';
import '../../fakes/receipts_fakes.dart';

final webp = receiptWebp, pdf = receiptPdf, png = receiptPng;

void main() {
  group('selection accepts WebP and PDF by extension and leading bytes', () {
    test('valid files keep their declared type', () async {
      final image = await ReceiptUpload.read(
        XFile.fromData(webp, path: 'Receipt.WEBP'),
      );
      expect(image.mime, 'image/webp');
      expect(image.bytes, webp);
      final document = await ReceiptUpload.read(
        XFile.fromData(pdf, path: 'receipt.pdf'),
      );
      expect(document.mime, 'application/pdf');
      expect(document.id, isNot(image.id));
    });
    test('content that does not match the extension is refused', () async {
      final riffWithoutWebp = Uint8List.fromList(webp)
        ..setAll(8, ascii.encode('AVI '));
      for (final (bytes, name) in [
        (png, 'receipt.webp'),
        (riffWithoutWebp, 'receipt.webp'),
        (webp, 'receipt.pdf'),
        (png, 'receipt.pdf'),
        (pdf, 'receipt.png'),
        (pdf, 'receipt.gif'),
        (pdf, 'receipt'),
      ]) {
        await expectLater(
          ReceiptUpload.read(XFile.fromData(bytes, path: name)),
          throwsFormatException,
          reason: name,
        );
      }
    });
    test('the Flutter engine decodes WebP without another package', () async {
      final codec = await ui.instantiateImageCodec(webp);
      final frame = await codec.getNextFrame();
      expect((frame.image.width, frame.image.height), (1, 1));
      frame.image.dispose();
      codec.dispose();
    });
    test('downloaded bytes must start like a PDF before handoff', () {
      expect(hasPdfHeader(pdf), isTrue);
      expect(hasPdfHeader(png), isFalse);
      expect(hasPdfHeader(Uint8List.fromList(ascii.encode('%PDF'))), isFalse);
    });
  });

  group('upload maps only the marked gateway rejection', () {
    final upload = ReceiptUpload(id: 'id', bytes: pdf, mime: 'application/pdf');
    Future<void> respond(int status, String body, {String? type}) {
      final client = SupabaseClient(
        'http://localhost:54321',
        'public-anon-key',
        authOptions: const AuthClientOptions(autoRefreshToken: false),
        httpClient: MockClient(
          (request) async => http.Response(
            body,
            status,
            headers: {'content-type': type ?? 'application/json'},
          ),
        ),
      );
      addTearDown(client.dispose);
      return SupabaseReceiptsRepository(client).upload('expense', upload);
    }

    const marked = '{"error":"Choose a file.","code":"receipt_rejected"}';

    test('a 400 with the marker is a rejection', () async {
      await expectLater(
        respond(400, marked),
        throwsA(isA<ReceiptRejectedException>()),
      );
    });
    test('everything else stays an unknown outcome', () async {
      for (final (status, body, type) in [
        (400, '{"error":"Choose a file."}', null),
        (400, '{"error":"x","code":"receipt_rejected_later"}', null),
        (400, marked, 'text/plain'),
        (409, marked, null),
        (500, marked, null),
        (401, '{"error":"Sign in again."}', null),
      ]) {
        await expectLater(
          respond(status, body, type: type),
          throwsA(isNot(isA<ReceiptRejectedException>())),
          reason: '$status $body $type',
        );
      }
    });
    test('a confirmed ready response completes', () async {
      await respond(200, '{"receipt_id":"id","state":"ready"}');
    });
  });

  group('private file sharing writes an account-private copy', () {
    late Directory root;
    setUp(() async {
      root = await Directory.systemTemp.createTemp('oweloop-receipt-test-');
    });
    tearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    const origin = ui.Rect.fromLTWH(0, 0, 10, 10);
    List<File> files() =>
        root.listSync(recursive: true).whereType<File>().toList();
    Future<ShareResultStatus> sharePdf(
      ExportSharing service, {
      String account = 'account-a',
      Uint8List? bytes,
      bool Function()? isCurrent,
      String kind = 'receipt',
      String extension = 'pdf',
      String mimeType = 'application/pdf',
    }) => service.shareFile(
      accountId: account,
      kind: kind,
      extension: extension,
      mimeType: mimeType,
      bytes: bytes ?? pdf,
      title: 'OweLoop receipt',
      origin: origin,
      isCurrent: isCurrent,
    );

    test(
      'shares exact bytes as application/pdf and keeps a completed copy',
      () async {
        String? path;
        final service = ExportSharing(
          currentAccountId: () => 'account-a',
          temporaryDirectory: () async => root,
          transport: (params) async {
            final file = params.files!.single;
            path = file.path;
            expect(file.mimeType, 'application/pdf');
            expect(
              params.fileNameOverrides!.single,
              matches(r'^oweloop-receipt-\d+\.pdf$'),
            );
            expect(params.title, 'OweLoop receipt');
            expect(await file.readAsBytes(), pdf);
            return const ShareResult('', ShareResultStatus.success);
          },
        );
        expect(await sharePdf(service), ShareResultStatus.success);
        final sep = Platform.pathSeparator;
        expect(
          path,
          startsWith('${root.path}${sep}oweloop_exports${sep}account-a$sep'),
        );
        expect(await File(path!).exists(), isTrue);
        // Export cleanup (account deletion, device settings) removes it too.
        await service.clearAccount('account-a');
        expect(files(), isEmpty);
      },
    );
    test('a share prunes copies older than 24 hours', () async {
      final folder = Directory(
        '${root.path}${Platform.pathSeparator}oweloop_exports${Platform.pathSeparator}account-a',
      )..createSync(recursive: true);
      final old = File('${folder.path}${Platform.pathSeparator}old.pdf')
        ..writeAsBytesSync(pdf)
        ..setLastModifiedSync(
          DateTime.now().subtract(const Duration(hours: 25)),
        );
      final service = ExportSharing(
        currentAccountId: () => 'account-a',
        temporaryDirectory: () async => root,
        transport: (params) async =>
            const ShareResult('', ShareResultStatus.success),
      );
      await sharePdf(service);
      expect(old.existsSync(), isFalse);
      expect(files(), hasLength(1));
    });
    test('a dismissed or failed handoff deletes the copy', () async {
      for (final fail in [false, true]) {
        String? path;
        final service = ExportSharing(
          currentAccountId: () => 'account-a',
          temporaryDirectory: () async => root,
          transport: (params) async {
            path = params.files!.single.path;
            if (fail) throw StateError('platform channel failed');
            return const ShareResult('', ShareResultStatus.dismissed);
          },
        );
        final result = sharePdf(service);
        if (fail) {
          await expectLater(result, throwsStateError);
        } else {
          expect(await result, ShareResultStatus.dismissed);
        }
        expect(await File(path!).exists(), isFalse, reason: 'fail=$fail');
      }
    });

    // Each account check runs both the account comparison and isCurrent: at
    // entry (1), after the prune (2) and after the write (3).
    for (final (label, failAt, byAccount) in [
      ('account mismatch at entry', 1, true),
      ('isCurrent false at entry', 1, false),
      ('account change before the write', 2, true),
      ('page left before the write', 2, false),
      ('account change during the write', 3, true),
      ('page left during the write', 3, false),
    ]) {
      test('$label sends nothing and leaves no file', () async {
        var accountChecks = 0, currentChecks = 0, directories = 0, shared = 0;
        final service = ExportSharing(
          currentAccountId: () => byAccount && ++accountChecks >= failAt
              ? 'account-b'
              : 'account-a',
          temporaryDirectory: () async {
            directories++;
            return root;
          },
          transport: (params) async {
            shared++;
            return const ShareResult('', ShareResultStatus.success);
          },
        );
        await expectLater(
          sharePdf(
            service,
            isCurrent: () => byAccount || ++currentChecks < failAt,
          ),
          throwsStateError,
        );
        expect(shared, 0);
        expect(files(), isEmpty);
        expect(directories, failAt == 1 ? 0 : 1);
      });
    }

    test('invalid names, types and sizes are refused before writing', () async {
      var shared = 0;
      ExportSharing service(String account) => ExportSharing(
        currentAccountId: () => account,
        temporaryDirectory: () async => root,
        transport: (params) async {
          shared++;
          return const ShareResult('', ShareResultStatus.success);
        },
      );
      for (final attempt in <Future<ShareResultStatus> Function()>[
        () => sharePdf(service('../a'), account: '../a'),
        () => sharePdf(service('account-a'), kind: 'Receipt'),
        () => sharePdf(service('account-a'), extension: 'p/df'),
        () => sharePdf(service('account-a'), mimeType: 'application/pdf\n'),
        () => sharePdf(service('account-a'), bytes: Uint8List(0)),
        () => sharePdf(
          service('account-a'),
          bytes: Uint8List(20 * 1024 * 1024 + 1),
        ),
      ]) {
        await expectLater(attempt(), throwsFormatException);
      }
      expect(shared, 0);
      expect(files(), isEmpty);
    });
  });

  Future<AuthenticationController> open(
    WidgetTester tester,
    ReceiptFake repo,
    ShareFake sharing,
  ) async {
    final auth = AuthenticationController(
      authRepository: FakeAuthRepository(restoredUser: testUser),
      profileRepository: FakeProfileRepository(
        currentProfile: completedTestProfile,
      ),
    );
    await auth.initialize();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authenticationControllerProvider.overrideWith((ref) => auth),
          receiptsRepositoryProvider.overrideWithValue(repo),
          exportSharingProvider.overrideWithValue(sharing),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: ExpenseReceiptsSection(expenseId: 'expense'),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return auth;
  }

  const handedOff =
      'PDF handed to another app. That app controls its own copy.';

  testWidgets('a ready WebP receipt previews in the app', (tester) async {
    final repo = ReceiptFake(mimes: ['image/webp'])..ready = true;
    final sharing = ShareFake();
    await open(tester, repo, sharing);
    expect(find.text('Open PDF receipt 1'), findsNothing);
    await tester.tap(find.text('View receipt 1'));
    await tester.pumpAndSettle();
    final image = tester.widget<Image>(find.byType(Image));
    final provider = (image.image as ResizeImage).imageProvider;
    expect((provider as MemoryImage).bytes, webp);
    expect(find.text('Close receipt image'), findsOneWidget);
    expect(sharing.calls, isEmpty);
  });

  testWidgets('a ready PDF opens externally and is never rendered', (
    tester,
  ) async {
    final repo = ReceiptFake(mimes: ['application/pdf'])..ready = true;
    final sharing = ShareFake();
    await open(tester, repo, sharing);
    expect(find.text('View receipt 1'), findsNothing);
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pumpAndSettle();
    final call = sharing.calls.single;
    expect(
      (call.accountId, call.kind, call.extension, call.mimeType),
      (testUser.id, 'receipt', 'pdf', 'application/pdf'),
    );
    expect(call.bytes, pdf);
    expect(call.isCurrent!(), isTrue);
    expect(find.byType(Image), findsNothing);
    expect(find.text(handedOff), findsOneWidget);
    // The notice does not block the next action.
    sharing.status = ShareResultStatus.dismissed;
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pumpAndSettle();
    expect(sharing.calls, hasLength(2));
    expect(
      find.text('PDF opening cancelled. The copy was removed.'),
      findsOneWidget,
    );
  });

  testWidgets('opening a PDF closes an image preview', (tester) async {
    final repo = ReceiptFake(mimes: ['image/webp', 'application/pdf'])
      ..ready = true;
    final sharing = ShareFake();
    await open(tester, repo, sharing);
    await tester.tap(find.text('View receipt 1'));
    await tester.pumpAndSettle();
    expect(find.byType(Image), findsOneWidget);
    await tester.tap(find.text('Open PDF receipt 2'));
    await tester.pumpAndSettle();
    expect(sharing.calls, hasLength(1));
    expect(find.byType(Image), findsNothing);
    expect(find.text('Close receipt image'), findsNothing);
  });

  testWidgets('a PDF receipt whose bytes are not a PDF is not handed off', (
    tester,
  ) async {
    final repo = ReceiptFake(mimes: ['application/pdf'])
      ..ready = true
      ..downloading = (Completer<Uint8List>()..complete(png));
    final sharing = ShareFake();
    await open(tester, repo, sharing);
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pumpAndSettle();
    expect(sharing.calls, isEmpty);
    expect(
      find.text(
        'Receipt could not be opened. Refresh to check current access.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('a PDF opened while another share is open says so', (
    tester,
  ) async {
    final repo = ReceiptFake(mimes: ['application/pdf'])..ready = true;
    final sharing = ShareFake()
      ..pending = (Completer()
        ..future.ignore()
        ..completeError(const ShareInProgressException()));
    await open(tester, repo, sharing);
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pumpAndSettle();
    expect(find.text(shareInProgressMessage), findsOneWidget);
    expect(find.textContaining('Receipt could not be opened'), findsNothing);
    // Nothing stays blocked once that share has ended.
    sharing.pending = null;
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pumpAndSettle();
    expect(find.text(handedOff), findsOneWidget);
    expect(find.text(shareInProgressMessage), findsNothing);
  });

  testWidgets('a PDF download finishing after sign-out is not handed off', (
    tester,
  ) async {
    final repo = ReceiptFake(mimes: ['application/pdf'])
      ..ready = true
      ..downloading = Completer<Uint8List>();
    final sharing = ShareFake();
    final auth = await open(tester, repo, sharing);
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pump();
    await auth.signOut();
    await tester.pumpAndSettle();
    repo.downloading!.complete(pdf);
    await tester.pumpAndSettle();
    expect(sharing.calls, isEmpty);
    expect(find.text('Open PDF receipt 1'), findsNothing);
  });

  testWidgets('a handoff completing after sign-out shows no notice', (
    tester,
  ) async {
    final repo = ReceiptFake(mimes: ['application/pdf'])..ready = true;
    final sharing = ShareFake()..pending = Completer<ShareResultStatus>();
    final auth = await open(tester, repo, sharing);
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pump();
    await tester.pump();
    expect(sharing.calls, hasLength(1));
    await auth.signOut();
    await tester.pumpAndSettle();
    expect(sharing.calls.single.isCurrent!(), isFalse);
    sharing.pending!.complete(ShareResultStatus.success);
    await tester.pumpAndSettle();
    expect(find.text(handedOff), findsNothing);
  });

  testWidgets('leaving the page makes a pending handoff stale', (tester) async {
    final repo = ReceiptFake(mimes: ['application/pdf'])..ready = true;
    final sharing = ShareFake()..pending = Completer<ShareResultStatus>();
    await open(tester, repo, sharing);
    await tester.tap(find.text('Open PDF receipt 1'));
    await tester.pump();
    await tester.pump();
    final isCurrent = sharing.calls.single.isCurrent!;
    expect(isCurrent(), isTrue);
    await tester.pumpWidget(const SizedBox());
    expect(isCurrent(), isFalse);
    sharing.pending!.complete(ShareResultStatus.success);
    await tester.pumpAndSettle();
  });
}
