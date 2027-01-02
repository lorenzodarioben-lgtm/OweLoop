// What the real gotrue client does, over a real SupabaseClient whose HTTP is
// faked (the technique of DeleteHarness in test/fakes/account_delete_fakes.dart).
// These pin the SDK facts that AuthenticationController's stream-error and
// sign-out handling, and the faithful FakeAuthRepository, rest on.
//
// Not here, because each takes 7 to 60 s of real retry backoff: an offline or
// 5xx refresh keeping the session and emitting only a stream error
// (gotrue_client.dart:1533-1545, AuthRetryableFetchException ->
// notifyException), the replay of that real error to a late subscriber, and
// an offline profile load (PostgREST retries a GET). The error replay is
// pinned below through the same notifyException call those paths make.
import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oweloop/features/authentication/data/supabase_auth_repository.dart';
import 'package:oweloop/features/authentication/domain/auth_models.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../fakes/account_delete_fakes.dart'
    show FailingPkceStorage, expiredToken, sessionJson;
import '../../fakes/authentication_fakes.dart';

const _account = '11111111-1111-1111-1111-111111111111';

enum _Net { offline, revoked, ok }

class _Rig {
  _Rig(this.net, {bool pkceFails = false}) {
    client = SupabaseClient(
      'http://localhost:60421',
      'public-test-key',
      authOptions: AuthClientOptions(
        autoRefreshToken: false,
        pkceAsyncStorage: pkceFails
            ? FailingPkceStorage()
            : _MemoryPkceStorage(),
      ),
      httpClient: MockClient((request) async {
        final path = request.url.path;
        if (!path.startsWith('/auth/v1/')) return http.Response('', 404);
        requests.add(path);
        switch (net) {
          case _Net.offline:
            throw const _SocketExceptionLike('Failed host lookup');
          case _Net.revoked:
            return http.Response(
              jsonEncode({
                'code': 'refresh_token_not_found',
                'message': 'Invalid Refresh Token: Refresh Token Not Found',
              }),
              400,
              headers: {'x-supabase-api-version': '2024-01-01'},
            );
          case _Net.ok:
            if (path == '/auth/v1/logout') return http.Response('', 204);
            if (path == '/auth/v1/user') {
              final session =
                  jsonDecode(sessionJson(_account)) as Map<String, Object?>;
              return http.Response(
                jsonEncode(session['user']),
                200,
                headers: {'content-type': 'application/json'},
              );
            }
            return http.Response(
              sessionJson(_account, token: 'fresh-$_account'),
              200,
              headers: {'content-type': 'application/json'},
            );
        }
      }),
    );
    repository = SupabaseAuthRepository(client);
  }

  final _Net net;
  late final SupabaseClient client;
  late final SupabaseAuthRepository repository;
  final requests = <String>[];
  final events = <String>[];
  final errors = <Object>[];
  StreamSubscription<AuthSessionEvent>? _subscription;

  void listen() {
    _subscription = repository.authEvents.listen(
      (event) => events.add('${event.type.name}:${event.user?.id ?? '-'}'),
      onError: (Object error) => errors.add(error),
    );
  }

  Future<void> dispose() async {
    await _subscription?.cancel();
    await client.dispose();
  }
}

/// PKCE storage that works, as a device's does; sign-up needs one.
class _MemoryPkceStorage extends GotrueAsyncStorage {
  final _items = <String, String>{};

  @override
  Future<String?> getItem({required String key}) async => _items[key];

  @override
  Future<void> setItem({required String key, required String value}) async =>
      _items[key] = value;

  @override
  Future<void> removeItem({required String key}) async => _items.remove(key);
}

class _SocketExceptionLike implements Exception {
  const _SocketExceptionLike(this.message);

  final String message;

  @override
  String toString() => 'SocketException: $message';
}

void main() {
  test('the latest event is replayed to a new subscriber asynchronously, '
      'as its first event', () async {
    final rig = _Rig(_Net.ok);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(sessionJson(_account));

    rig.listen();

    expect(rig.events, isEmpty);
    await pumpEventQueue();
    expect(rig.events, ['signedIn:$_account']);
  });

  test('a later event is delivered asynchronously, not during the '
      'notification', () async {
    final rig = _Rig(_Net.ok);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(sessionJson(_account));
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    // ignore: invalid_use_of_internal_member
    rig.client.auth.notifyAllSubscribers(AuthChangeEvent.userUpdated);

    expect(rig.events, isEmpty);
    await pumpEventQueue();
    expect(rig.events, ['userUpdated:$_account']);
  });

  test('the latest stream error is replayed to a new subscriber', () async {
    // The currentUser check below shows only that notifyException itself
    // does not clear the session; the refresh path that keeps it is not
    // exercised here.
    final rig = _Rig(_Net.ok);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(sessionJson(_account));

    // The call the retryable-refresh path makes (gotrue_client.dart:1544).
    // ignore: invalid_use_of_internal_member
    rig.client.auth.notifyException(
      AuthRetryableFetchException(message: 'offline'),
    );
    rig.listen();
    await pumpEventQueue();

    expect(rig.errors.single, isA<AuthRetryableFetchException>());
    expect(rig.events, isEmpty);
    expect(rig.client.auth.currentUser?.id, _account);
  });

  test('a revoked refresh token removes the session and emits signedOut '
      'with no user, and no stream error', () async {
    final rig = _Rig(_Net.revoked);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(
      sessionJson(_account, token: expiredToken(_account)),
    );
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    await expectLater(
      rig.client.auth.refreshSession(),
      throwsA(isA<AuthApiException>()),
    );
    await pumpEventQueue();

    expect(rig.client.auth.currentUser, isNull);
    expect(rig.events, ['signedOut:-']);
    expect(rig.errors, isEmpty);
  });

  test('an offline sign-out removes the session and emits signedOut, then '
      'throws', () async {
    final rig = _Rig(_Net.offline);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(sessionJson(_account));
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    final signOut = rig.repository.signOut();
    final userWhileSigningOut = rig.client.auth.currentUser;
    await expectLater(signOut, throwsA(isA<AuthRetryableFetchException>()));
    await pumpEventQueue();

    expect(userWhileSigningOut, isNull);
    expect(rig.requests, ['/auth/v1/logout']);
    expect(rig.events, ['signedOut:-']);
    expect(rig.errors, isEmpty);
    expect(await rig.repository.restoreSession(), isNull);
  });

  test('a sign-out whose PKCE storage removal fails removes the session but '
      'emits no signedOut, then throws', () async {
    final rig = _Rig(_Net.ok, pkceFails: true);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(sessionJson(_account));
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    await expectLater(rig.repository.signOut(), throwsA(isA<StateError>()));
    await pumpEventQueue();

    expect(rig.client.auth.currentUser, isNull);
    expect(rig.events, isEmpty);
    expect(rig.errors, isEmpty);
    expect(await rig.repository.restoreSession(), isNull);
  });

  test('a password sign-in stores the session and emits signedIn', () async {
    final rig = _Rig(_Net.ok);
    addTearDown(rig.dispose);
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    final user = await rig.repository.signIn(
      email: 'member@example.test',
      password: 'long-enough',
    );
    await pumpEventQueue();

    expect(user.id, _account);
    expect(rig.events, ['signedIn:$_account']);
    expect((await rig.repository.restoreSession())?.id, _account);
  });

  test('a password update emits userUpdated for the same user', () async {
    final rig = _Rig(_Net.ok);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(sessionJson(_account));
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    await rig.repository.updatePassword(password: 'new-long-password');
    await pumpEventQueue();

    expect(rig.events, ['userUpdated:$_account']);
  });

  test('CONTROL (instrument): with the network up an expired session '
      'refreshes and emits tokenRefreshed', () async {
    final rig = _Rig(_Net.ok);
    addTearDown(rig.dispose);
    await rig.client.auth.setInitialSession(
      sessionJson(_account, token: expiredToken(_account)),
    );
    rig.listen();
    await pumpEventQueue();
    rig.events.clear();

    await rig.client.auth.refreshSession();
    await pumpEventQueue();

    expect(rig.events, ['tokenRefreshed:$_account']);
    expect(rig.errors, isEmpty);
  });

  group('FakeAuthRepository does what the SDK does', () {
    // Each case runs one scenario on the real client and on the fake, and
    // compares what a listener and restoreSession observe, so the fake
    // cannot drift from the SDK facts above unnoticed.
    const user = AuthenticatedUser(
      id: _account,
      email: '$_account@example.test',
    );

    ({List<String> events, List<Object> errors}) record(
      Stream<AuthSessionEvent> stream,
    ) {
      final events = <String>[];
      final errors = <Object>[];
      final subscription = stream.listen(
        (event) => events.add('${event.type.name}:${event.user?.id ?? '-'}'),
        onError: (Object error) => errors.add(error),
      );
      addTearDown(subscription.cancel);
      return (events: events, errors: errors);
    }

    test('sign-in', () async {
      final rig = _Rig(_Net.ok);
      addTearDown(rig.dispose);
      final fake = FakeAuthRepository(signInUser: user);
      addTearDown(fake.dispose);
      final real = record(rig.repository.authEvents);
      final faked = record(fake.authEvents);
      await pumpEventQueue();

      await rig.repository.signIn(email: user.email, password: 'long-enough');
      await fake.signIn(email: user.email, password: 'long-enough');
      await pumpEventQueue();

      expect(real.events, ['signedIn:$_account']);
      expect(faked.events, real.events);
      expect(
        (await fake.restoreSession())?.id,
        (await rig.repository.restoreSession())?.id,
      );
    });

    test('an immediate-session sign-up', () async {
      final rig = _Rig(_Net.ok);
      addTearDown(rig.dispose);
      final fake = FakeAuthRepository(
        signUpResult: SignUpResult.authenticated(user: user),
      );
      addTearDown(fake.dispose);
      final real = record(rig.repository.authEvents);
      final faked = record(fake.authEvents);
      await pumpEventQueue();

      final realResult = await rig.repository.signUp(
        email: user.email,
        password: 'long-enough',
      );
      await fake.signUp(email: user.email, password: 'long-enough');
      await pumpEventQueue();

      expect(realResult.disposition, SignUpDisposition.authenticated);
      expect(real.events, ['signedIn:$_account']);
      expect(faked.events, real.events);
      expect(
        (await fake.restoreSession())?.id,
        (await rig.repository.restoreSession())?.id,
      );
    });

    for (final storageFails in [false, true]) {
      test('a sign-out that fails '
          '${storageFails ? 'in PKCE storage' : 'on the network'}', () async {
        final rig = _Rig(
          storageFails ? _Net.ok : _Net.offline,
          pkceFails: storageFails,
        );
        addTearDown(rig.dispose);
        await rig.client.auth.setInitialSession(sessionJson(_account));
        final fake = FakeAuthRepository(restoredUser: user);
        storageFails
            ? fake.signOutStorageError = StateError('storage unavailable')
            : fake.signOutError = AuthRetryableFetchException(
                message: 'offline',
              );
        addTearDown(fake.dispose);
        final real = record(rig.repository.authEvents);
        final faked = record(fake.authEvents);
        await pumpEventQueue();
        real.events.clear();

        Future<String> outcome(Future<void> signOut) =>
            signOut.then((_) => 'returned', onError: (Object e) => 'threw');
        final realOutcome = await outcome(rig.repository.signOut());
        final fakeOutcome = await outcome(fake.signOut());
        await pumpEventQueue();

        expect(realOutcome, 'threw');
        expect(fakeOutcome, realOutcome);
        expect(real.events, storageFails ? isEmpty : ['signedOut:-']);
        expect(faked.events, real.events);
        expect(await rig.repository.restoreSession(), isNull);
        expect(await fake.restoreSession(), isNull);
      });
    }

    test('a password update', () async {
      final rig = _Rig(_Net.ok);
      addTearDown(rig.dispose);
      await rig.client.auth.setInitialSession(sessionJson(_account));
      final fake = FakeAuthRepository(restoredUser: user);
      addTearDown(fake.dispose);
      final real = record(rig.repository.authEvents);
      final faked = record(fake.authEvents);
      await pumpEventQueue();
      real.events.clear();

      await rig.repository.updatePassword(password: 'new-long-password');
      await fake.updatePassword(password: 'new-long-password');
      await pumpEventQueue();

      expect(real.events, ['userUpdated:$_account']);
      expect(faked.events, real.events);
    });

    test(
      'a new listener gets the latest event, after listen returns',
      () async {
        final rig = _Rig(_Net.ok);
        addTearDown(rig.dispose);
        await rig.client.auth.setInitialSession(sessionJson(_account));
        final fake = FakeAuthRepository()
          ..emit(
            const AuthSessionEvent(
              type: AuthSessionEventType.signedIn,
              user: user,
            ),
          );
        addTearDown(fake.dispose);

        final real = record(rig.repository.authEvents);
        final faked = record(fake.authEvents);
        expect(real.events, isEmpty);
        expect(faked.events, isEmpty);
        await pumpEventQueue();

        expect(real.events, ['signedIn:$_account']);
        expect(faked.events, real.events);
        expect(
          (await fake.restoreSession())?.id,
          (await rig.repository.restoreSession())?.id,
        );
      },
    );

    test(
      'a new listener gets the latest error, and the session stays',
      () async {
        final rig = _Rig(_Net.ok);
        addTearDown(rig.dispose);
        await rig.client.auth.setInitialSession(sessionJson(_account));
        final fake = FakeAuthRepository(restoredUser: user);
        addTearDown(fake.dispose);
        final error = AuthRetryableFetchException(message: 'offline');
        // ignore: invalid_use_of_internal_member
        rig.client.auth.notifyException(error);
        fake.emitError(error);

        final real = record(rig.repository.authEvents);
        final faked = record(fake.authEvents);
        await pumpEventQueue();

        expect(real.errors, [error]);
        expect(faked.errors, real.errors);
        expect(faked.events, real.events);
        expect(
          (await fake.restoreSession())?.id,
          (await rig.repository.restoreSession())?.id,
        );
      },
    );

    test('a later event reaches a listener asynchronously', () async {
      final rig = _Rig(_Net.ok);
      addTearDown(rig.dispose);
      await rig.client.auth.setInitialSession(sessionJson(_account));
      final fake = FakeAuthRepository(restoredUser: user);
      addTearDown(fake.dispose);
      final real = record(rig.repository.authEvents);
      final faked = record(fake.authEvents);
      await pumpEventQueue();
      real.events.clear();

      // ignore: invalid_use_of_internal_member
      rig.client.auth.notifyAllSubscribers(AuthChangeEvent.userUpdated);
      fake.emit(
        const AuthSessionEvent(
          type: AuthSessionEventType.userUpdated,
          user: user,
        ),
      );
      expect(real.events, isEmpty);
      expect(faked.events, isEmpty);
      await pumpEventQueue();

      expect(real.events, ['userUpdated:$_account']);
      expect(faked.events, real.events);
    });
  });
}
