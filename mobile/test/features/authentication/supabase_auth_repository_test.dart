import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oweloop/features/authentication/data/supabase_auth_repository.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

// The controller ignores a signedOut event that carries a user (a stale event
// delivered after another session became current). These tests pin the real
// mapping that decides which user an event carries, over a real gotrue client
// whose HTTP is faked.
void main() {
  test('a local sign-out is delivered as signedOut with no user', () async {
    final harness = _Harness();
    await harness.signIn('account-a');
    final events = await harness.listen();

    await harness.repository.signOut();
    await pumpEventQueue();

    expect(events.map(_describe), [
      'signedIn:account-a', // the initial session the stream replays
      'signedOut:-',
    ]);
    expect(harness.logouts, ['Bearer token-account-a']);
  });

  test('a signedOut emitted after another session became current carries '
      'that session', () async {
    // gotrue awaits PKCE storage between removing the session and emitting
    // signedOut; another account signs in during that await.
    late _Harness harness;
    harness = _Harness(duringPkceRemoval: () => harness.signIn('account-b'));
    await harness.signIn('account-a');
    final events = await harness.listen();

    await harness.repository.signOut();
    await pumpEventQueue();

    expect(events.map(_describe), [
      'signedIn:account-a',
      'signedIn:account-b',
      'signedOut:account-b',
    ]);
  });

  test('a signedOut delivered after another session became current carries '
      'that session', () async {
    final harness = _Harness();
    await harness.signIn('account-a');
    final events = await harness.listen();
    await pumpEventQueue();

    // Hold delivery so the signedOut (emitted with no session) reaches the
    // mapping only after account B is current.
    harness.subscription.pause();
    await harness.repository.signOut();
    await harness.signIn('account-b');
    harness.subscription.resume();
    await pumpEventQueue();

    expect(events.map(_describe), [
      'signedIn:account-a',
      'signedOut:account-b',
      'signedIn:account-b',
    ]);
  });

  test('an event that carries a session keeps its own user when delivered '
      'after another account became current', () async {
    final harness = _Harness();
    final events = await harness.listen();
    await pumpEventQueue();

    harness.subscription.pause();
    await harness.signIn('account-a');
    await harness.signIn('account-b');
    harness.subscription.resume();
    await pumpEventQueue();

    expect(events.map(_describe), ['signedIn:account-a', 'signedIn:account-b']);
  });
}

String _describe(AuthSessionEvent event) =>
    '${event.type.name}:${event.user?.id ?? '-'}';

/// The real repository over a real client whose HTTP is faked. Only local
/// sign-out reaches Auth; any other request fails the test.
class _Harness {
  _Harness({Future<void> Function()? duringPkceRemoval}) {
    client = SupabaseClient(
      'http://localhost:60421',
      'public-test-key',
      authOptions: AuthClientOptions(
        autoRefreshToken: false,
        pkceAsyncStorage: _PkceStorage(duringPkceRemoval),
      ),
      httpClient: MockClient((request) async {
        if (request.url.path == '/auth/v1/logout') {
          logouts.add(request.headers['Authorization'] ?? '');
          return http.Response('', 204, request: request);
        }
        fail('unexpected request ${request.method} ${request.url}');
      }),
    );
    // Registered before listen() adds its cancel, so it runs after it (LIFO).
    addTearDown(client.dispose);
    repository = SupabaseAuthRepository(client);
  }

  late final SupabaseClient client;
  late final SupabaseAuthRepository repository;
  late final StreamSubscription<AuthSessionEvent> subscription;

  /// The Authorization header of each sign-out sent to Auth.
  final List<String> logouts = [];

  Future<void> signIn(String account) =>
      client.auth.setInitialSession(_sessionJson(account));

  /// Subscribes to the mapped events; the list fills as they are delivered.
  Future<List<AuthSessionEvent>> listen() async {
    final events = <AuthSessionEvent>[];
    subscription = repository.authEvents.listen(
      events.add,
      onError: (Object error) => fail('unexpected auth error $error'),
    );
    addTearDown(subscription.cancel);
    return events;
  }
}

/// PKCE storage that holds no verifier and runs [_duringRemoval] inside the
/// removal gotrue awaits during a local sign-out.
class _PkceStorage extends GotrueAsyncStorage {
  _PkceStorage(this._duringRemoval);

  final Future<void> Function()? _duringRemoval;

  @override
  Future<String?> getItem({required String key}) async => null;

  @override
  Future<void> setItem({required String key, required String value}) async {}

  @override
  Future<void> removeItem({required String key}) async =>
      _duringRemoval?.call();
}

String _sessionJson(String account) => jsonEncode({
  'access_token': 'token-$account',
  'refresh_token': 'refresh-$account',
  'token_type': 'bearer',
  'user': {
    'id': account,
    'aud': 'authenticated',
    'email': '$account@example.test',
    'created_at': '2026-01-01T00:00:00Z',
    'app_metadata': <String, Object>{},
    'user_metadata': <String, Object>{},
  },
});
