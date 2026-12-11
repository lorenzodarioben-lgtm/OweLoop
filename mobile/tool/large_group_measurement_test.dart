// Standalone client-side measurement for large-group snapshots. It lives
// outside test/, so the default `flutter test` run and CI never execute it.
//
// It replays captured local HTTP response bodies through a real
// SupabaseClient (with an in-process HTTP transport) into the app's own
// repositories and domain code, then reports decode/mapping time and the
// heap retained by each materialized result. scripts/benchmark-http-local.mjs
// captures the bodies when OWELOOP_PERF_PAYLOAD_DIR is set; usage and the
// capture procedure are in docs/performance.md.
//
//   flutter test --enable-vmservice tool/large_group_measurement_test.dart \
//     --dart-define=OWELOOP_PERF_PAYLOAD_DIR=<directory>
//
// The directory holds the four raw response bodies: balances.json,
// members.json, expenses.json and settlements.json. The run fails without the
// VM service (--enable-vmservice), which forces a full GC before each heap
// reading, or when either heap instrument control is out of range.
import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oweloop/features/balances/data/supabase_balances_repository.dart';
import 'package:oweloop/features/balances/domain/balance_models.dart';
import 'package:oweloop/features/expenses/data/supabase_expenses_repository.dart';
import 'package:oweloop/features/expenses/domain/ledger_csv.dart';
import 'package:oweloop/features/groups/data/supabase_groups_repository.dart';
import 'package:oweloop/features/repayments/domain/repayment_suggestion_models.dart';
import 'package:oweloop/features/settlements/data/supabase_settlements_repository.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

const _payloadDirectory = String.fromEnvironment('OWELOOP_PERF_PAYLOAD_DIR');
const _repetitions = int.fromEnvironment(
  'OWELOOP_PERF_REPETITIONS',
  defaultValue: 5,
);
const _groupId = '00000000-0000-4000-8000-000000000001';
const _currencyCode = 'AUD';

const _rpcFiles = <String, String>{
  'get_group_balance_snapshot': 'balances.json',
  'get_group_member_snapshot': 'members.json',
  'get_group_expense_export_snapshot': 'expenses.json',
  'get_group_settlement_export_snapshot': 'settlements.json',
};

// Rows the benchmark-http-local.mjs fixture produces for each snapshot.
const _expectedRows = <String, int>{
  'get_group_balance_snapshot': 1000,
  'get_group_member_snapshot': 1000,
  'get_group_expense_export_snapshot': 2000,
  'get_group_settlement_export_snapshot': 1000,
};

class _HeapProbe {
  _HeapProbe._(this._socket, this._isolateId, this._responses);

  final WebSocket _socket;
  final String _isolateId;
  final Stream<dynamic> _responses;
  int _nextId = 0;

  static Future<_HeapProbe?> connect() async {
    final info = await developer.Service.getInfo();
    final uri = info.serverWebSocketUri;
    final isolateId = developer.Service.getIsolateId(Isolate.current);
    if (uri == null || isolateId == null) return null;
    final socket = await WebSocket.connect(uri.toString());
    return _HeapProbe._(socket, isolateId, socket.asBroadcastStream());
  }

  /// Heap bytes in use after a full garbage collection of this isolate group.
  Future<int> heapAfterGc() async {
    final id = '${_nextId++}';
    final reply = _responses
        .map((message) => jsonDecode(message as String) as Map)
        .firstWhere((message) => message['id'] == id);
    _socket.add(
      jsonEncode({
        'jsonrpc': '2.0',
        'id': id,
        'method': 'getAllocationProfile',
        'params': {'isolateId': _isolateId, 'gc': true},
      }),
    );
    final message = await reply;
    final error = message['error'];
    if (error != null) throw StateError('VM service error: $error');
    final usage = (message['result'] as Map)['memoryUsage'] as Map;
    return usage['heapUsage'] as int;
  }

  Future<void> close() => _socket.close();
}

SupabaseClient _replayClient(Map<String, List<int>> bodies) => SupabaseClient(
  'http://localhost:60421',
  'public-measurement-key',
  authOptions: const AuthClientOptions(autoRefreshToken: false),
  httpClient: MockClient((request) async {
    final name = request.url.pathSegments.last;
    final body = bodies[name];
    if (request.method != 'POST' || body == null) {
      return http.Response('unexpected request', 404, request: request);
    }
    return http.Response.bytes(
      body,
      200,
      request: request,
      headers: {'content-type': 'application/json; charset=utf-8'},
    );
  }),
);

double _median(List<double> values) {
  final sorted = [...values]..sort();
  final middle = sorted.length ~/ 2;
  return sorted.length.isOdd
      ? sorted[middle]
      : (sorted[middle - 1] + sorted[middle]) / 2;
}

Future<List<double>> _time(
  int repetitions,
  Future<void> Function() body,
) async {
  final samples = <double>[];
  for (var index = 0; index < repetitions; index++) {
    final stopwatch = Stopwatch()..start();
    await body();
    stopwatch.stop();
    samples.add(stopwatch.elapsedMicroseconds / 1000);
  }
  return samples;
}

void main() {
  test(
    'large-group snapshot decode, mapping and retained heap',
    () async {
      if (_payloadDirectory.isEmpty) {
        fail(
          'Set --dart-define=OWELOOP_PERF_PAYLOAD_DIR to the payload folder.',
        );
      }
      final bodies = <String, List<int>>{
        for (final entry in _rpcFiles.entries)
          entry.key: File(
            '$_payloadDirectory${Platform.pathSeparator}${entry.value}',
          ).readAsBytesSync(),
      };
      final client = _replayClient(bodies);
      addTearDown(client.dispose);
      final balancesRepository = SupabaseBalancesRepository(client);
      final groupsRepository = SupabaseGroupsRepository(client);
      final expensesRepository = SupabaseExpensesRepository(client);
      final settlementsRepository = SupabaseSettlementsRepository(client);

      // Each step applies the domain calls that GroupBalancesController,
      // RepaymentSuggestionsSection, GroupDetailController and
      // GroupExportScreen make on the repository result.
      final steps = <String, Future<Object> Function()>{
        'get_group_balance_snapshot': () async {
          final balances = await balancesRepository.loadGroupBalances(
            groupId: _groupId,
            currencyCode: _currencyCode,
          );
          final ordered = GroupBalance.ordered(balances);
          return [
            ordered,
            GroupBalanceSummary.fromBalances(ordered),
            DebtSimplifier.suggest(ordered),
          ];
        },
        'get_group_member_snapshot': () =>
            groupsRepository.loadGroupMembers(_groupId),
        'get_group_expense_export_snapshot': () async => LedgerCsv.expenses(
          await expensesRepository.loadPostedExpenses(_groupId),
        ),
        'get_group_settlement_export_snapshot': () async =>
            LedgerCsv.settlements(
              await settlementsRepository.loadGroupSettlements(
                groupId: _groupId,
                currencyCode: _currencyCode,
              ),
            ),
      };
      // Domain lists only, to separate the mapped records from the CSV text.
      final domainOnly = <String, Future<Object> Function()>{
        'get_group_expense_export_snapshot': () =>
            expensesRepository.loadPostedExpenses(_groupId),
        'get_group_settlement_export_snapshot': () =>
            settlementsRepository.loadGroupSettlements(
              groupId: _groupId,
              currencyCode: _currencyCode,
            ),
      };
      // Records each repository maps, compared with the fixture below.
      final mappedRows = <String, int>{
        'get_group_balance_snapshot':
            (await balancesRepository.loadGroupBalances(
              groupId: _groupId,
              currencyCode: _currencyCode,
            )).length,
        'get_group_member_snapshot': (await groupsRepository.loadGroupMembers(
          _groupId,
        )).length,
        'get_group_expense_export_snapshot':
            (await expensesRepository.loadPostedExpenses(_groupId)).length,
        'get_group_settlement_export_snapshot':
            (await settlementsRepository.loadGroupSettlements(
              groupId: _groupId,
              currencyCode: _currencyCode,
            )).length,
      };

      final probe = await _HeapProbe.connect();
      if (probe == null) {
        fail('The VM service is unavailable: run with --enable-vmservice.');
      }
      addTearDown(probe.close);
      final held = <Object?>[];
      // Three samples per value; each reading follows two full collections.
      Future<List<int>> retained(Future<Object?> Function() build) async {
        final samples = <int>[];
        for (var index = 0; index < 3; index++) {
          held.clear();
          await probe.heapAfterGc();
          final before = await probe.heapAfterGc();
          held.add(await build());
          await probe.heapAfterGc();
          final after = await probe.heapAfterGc();
          held.clear();
          samples.add(after - before);
        }
        return samples;
      }

      // Instrument controls, checked before any measurement is believed:
      // holding nothing must read under 64 KiB, and holding a known 8 MiB
      // buffer must read within 1% of 8,388,608 bytes.
      const knownBytes = 8 << 20;
      final controls = {
        'control_nothing_bytes': await retained(() async => null),
        'control_8_mib_bytes': await retained(
          () async => Uint8List(knownBytes),
        ),
      };
      // ignore: avoid_print
      print(jsonEncode(controls));
      for (final sample in controls['control_nothing_bytes']!) {
        expect(
          sample.abs(),
          lessThan(64 * 1024),
          reason: 'Holding nothing must not register as retained heap.',
        );
      }
      for (final sample in controls['control_8_mib_bytes']!) {
        expect(
          sample,
          inInclusiveRange(knownBytes * 0.99, knownBytes * 1.01),
          reason: 'A held 8 MiB buffer must register as about 8 MiB.',
        );
      }

      final results = <Map<String, Object?>>[];
      for (final entry in _rpcFiles.entries) {
        final name = entry.key;
        final body = bodies[name]!;
        final rows = (jsonDecode(utf8.decode(body)) as List).length;
        final decodeMs = await _time(_repetitions, () async {
          jsonDecode(utf8.decode(body));
        });
        final pipelineMs = await _time(_repetitions, () async {
          await steps[name]!();
        });
        final domainStep = domainOnly[name];
        results.add({
          'rpc': name,
          'rows': rows,
          'utf8_bytes': body.length,
          'json_decode_ms': decodeMs,
          'json_decode_median_ms': _median(decodeMs),
          'repository_and_domain_ms': pipelineMs,
          'repository_and_domain_median_ms': _median(pipelineMs),
          'retained_decoded_json_bytes': await retained(
            () async => jsonDecode(utf8.decode(body)) as Object,
          ),
          'retained_domain_bytes': domainStep == null
              ? await retained(steps[name]!)
              : await retained(domainStep),
          if (domainStep != null)
            'retained_csv_bytes': await retained(steps[name]!),
        });
      }

      // The output is the measurement. Besides the instrument controls, the
      // test asserts that the payloads and the repositories' mapped lists hold
      // exactly the fixture's row counts, so a truncated or wrong payload fails.
      for (final result in results) {
        // ignore: avoid_print
        print(jsonEncode(result));
      }
      // ignore: avoid_print
      print(
        jsonEncode({
          'scope':
              'flutter test VM on the host (JIT, not a device); replayed local '
              'HTTP bodies; real SupabaseClient, repositories and domain code',
          'repetitions': _repetitions,
          'heap_probe':
              'VM service getAllocationProfile(gc: true) heapUsage delta',
          'dart': Platform.version,
          'process_max_rss_bytes': ProcessInfo.maxRss,
        }),
      );
      expect({
        for (final result in results) result['rpc']: result['rows'],
      }, equals(_expectedRows));
      expect(mappedRows, equals(_expectedRows));
    },
    timeout: const Timeout(Duration(minutes: 10)),
  );
}
