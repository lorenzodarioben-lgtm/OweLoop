import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:oweloop/app/router.dart';
import 'package:oweloop/features/authentication/data/supabase_auth_repository.dart';
import 'package:oweloop/features/authentication/domain/app_profile.dart';
import 'package:oweloop/features/authentication/state/authentication_controller.dart';
import 'package:oweloop/features/authentication/state/authentication_providers.dart';
import 'package:oweloop/features/authentication/state/authentication_state.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'account_delete_fakes.dart' show sessionJson;
import 'authentication_fakes.dart';

const accountA = '11111111-1111-1111-1111-111111111111';
const accountB = '22222222-2222-2222-2222-222222222222';

/// The keys supabase_flutter 2.16.0 uses for http://10.0.2.2:61421.
const sessionKey = 'flutter.sb-10-auth-token';
const verifierKey = 'flutter.supabase.auth.token-code-verifier';

const _channel = MethodChannel('plugins.flutter.io/shared_preferences');

/// The real Supabase.initialize with its default storage, as main.dart runs
/// it, over a faked shared_preferences platform channel and faked HTTP. A
/// [launch] keeps the device's data and drops everything held in memory.
class SavedSessionDevice {
  final saved = <String, Object>{};

  /// Keys whose removal throws.
  final failing = <String>{};

  /// Keys whose removal answers false and keeps the value, as Android does
  /// when the write to disk fails.
  final refusing = <String>{};

  /// The next removal of a key, or the next `getAll`, waits for its
  /// completer, and every later call waits behind it.
  final hold = <String, Completer<void>>{};
  Future<void> _queue = Future.value();

  /// The next network request of a sign-out, or of a sign-in, waits for its
  /// completer.
  Completer<void>? holdLogout;
  Completer<void>? holdSignIn;
  bool refuseSignIn = false;

  /// The scope of each sign-out sent to the server.
  final logoutScopes = <String?>[];

  /// What the server answers to an account deletion.
  bool confirmsDeletion = true;

  /// The limit on removing the saved session, in place of the app's own.
  Duration? timeLimit;
  bool offline = false;

  late AuthenticationController controller;
  ProviderContainer? _container;
  ProviderContainer get container => _container!;

  GoTrueClient get auth => Supabase.instance.client.auth;

  String? get savedAccount {
    final session = saved[sessionKey] as String?;
    if (session == null) return null;
    return [
      accountA,
      accountB,
    ].singleWhere((id) => session.contains('refresh-$id'));
  }

  /// One call at a time, in the order sent, as the platform answers them.
  Future<Object?> _handle(MethodCall call) {
    final result = _queue.then((_) => _answerStorage(call));
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<Object?> _answerStorage(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>?;
    final key = arguments?['key'] as String?;
    switch (call.method) {
      case 'getAll' || 'getAllWithParameters':
        await hold.remove('getAll')?.future;
        return {...saved};
      case 'setString':
        saved[key!] = arguments!['value']!;
        return true;
      case 'remove':
        await hold.remove(key)?.future;
        if (failing.contains(key)) {
          throw PlatformException(code: 'storage', message: 'unavailable');
        }
        if (refusing.contains(key)) return false;
        saved.remove(key);
        return true;
    }
    throw UnimplementedError(call.method);
  }

  Future<http.Response> _answer(http.Request request) async {
    final path = request.url.path;
    if (path == '/auth/v1/logout') {
      logoutScopes.add(request.url.queryParameters['scope']);
      final held = holdLogout;
      holdLogout = null;
      await held?.future;
      if (offline) throw http.ClientException('Failed host lookup');
      return http.Response('', 204);
    }
    if (path == '/functions/v1/delete-account') {
      return http.Response(
        '{"deleted":$confirmsDeletion}',
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    if (path == '/auth/v1/token') {
      final held = holdSignIn;
      holdSignIn = null;
      await held?.future;
      if (refuseSignIn) {
        return http.Response(
          '{"code":"invalid_credentials","message":"Invalid login credentials"}',
          400,
          headers: {'x-supabase-api-version': '2024-01-01'},
        );
      }
      final account = request.body.contains('b@example.test')
          ? accountB
          : accountA;
      return http.Response(
        sessionJson(account),
        200,
        headers: {'content-type': 'application/json'},
      );
    }
    fail('unexpected request ${request.method} ${request.url}');
  }

  /// Starts the app on this device, ending the previous run if any.
  Future<void> launch() async {
    await exit();
    await Supabase.initialize(
      url: 'http://10.0.2.2:61421',
      publishableKey: 'public-test-key',
      httpClient: MockClient(_answer),
      authOptions: const FlutterAuthClientOptions(
        authFlowType: AuthFlowType.pkce,
        // No deep-link plugin and no refresh timer in a unit test.
        detectSessionInUri: false,
        autoRefreshToken: false,
      ),
    );
    final container = _container = ProviderContainer(
      overrides: [
        if (timeLimit case final limit?)
          authRepositoryProvider.overrideWithValue(
            SupabaseAuthRepository.withDefaultStorage(
              Supabase.instance.client,
              timeLimit: limit,
            ),
          ),
        profileRepositoryProvider.overrideWithValue(
          FakeProfileRepository()
            ..loadHandler = () async => AppProfile(
              id: auth.currentUser!.id,
              displayName: 'Member',
              onboardingCompletedAt: DateTime.utc(2026),
            ),
        ),
      ],
    );
    controller = container.read(authenticationControllerProvider);
    await pumpEventQueue();
  }

  Future<void> exit() async {
    final container = _container;
    if (container == null) return;
    _container = null;
    container.dispose();
    await Supabase.instance.dispose();
    SharedPreferences.resetStatic();
  }

  Future<void> signIn(String email) async {
    await controller.signIn(email: email, password: 'long-enough');
    await pumpEventQueue();
  }

  /// Completes once [test] holds, checked at each change of the controller.
  Future<void> until(bool Function() test) async {
    if (test()) return;
    final done = Completer<void>();
    void check() {
      if (!done.isCompleted && test()) done.complete();
    }

    controller.addListener(check);
    await done.future;
    controller.removeListener(check);
  }

  void expectSignedOut() {
    expect(controller.state.status, AuthenticationStatus.signedOut);
    expect(controller.authenticatedSession, isNull);
    expect(
      authenticationRedirect(
        authenticationState: controller.state,
        location: AppRoutes.home,
      ),
      AppRoutes.signIn,
    );
  }
}

/// A device on which the app runs, signed in as [accountA]. Call it from
/// `setUp`.
Future<SavedSessionDevice> startSavedSessionDevice() async {
  SharedPreferences.resetStatic();
  final device = SavedSessionDevice();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, device._handle);
  addTearDown(() async {
    await device.exit();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_channel, null);
  });
  await device.launch();
  await device.signIn('a@example.test');
  expect(device.controller.state.status, AuthenticationStatus.authenticated);
  expect(device.savedAccount, accountA);
  return device;
}
