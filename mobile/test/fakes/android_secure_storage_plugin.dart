import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// A model of the Android side of flutter_secure_storage 11.2.0, installed on
/// its method channel so the real Dart library sends it the options it would
/// send a device. Values are kept as plain text; an entry named in
/// [unreadable] fails to decrypt, as a value written under a lost key does.
///
/// Behaviour copied from the plugin source:
/// - One storage object per `<namespace>|<key prefix>`, created on first use
///   (`FlutterSecureStoragePlugin.getOrCreateStorage`). It keeps the options
///   of the first call that created it, including `resetOnError`
///   (`FlutterSecureStorage.initialize` returns early once initialised).
/// - Stored keys are `<prefix>_<key>`. `readAll` decrypts every stored entry
///   whose key contains the prefix, and names it by removing the first match
///   of the regular expression `<prefix>_` (`readAllUnsafe`).
/// - A decrypt failure with `resetOnError` deletes the key (`read`) or every
///   key containing the prefix (`readAll`, through `deleteAll`), then
///   retries; without it the call fails (`handleStorageError`).
/// - `containsKey` and `delete` never decrypt. `deleteAll` deletes every
///   stored entry whose key contains the prefix, without decrypting.
/// - Each object initialises on its first call. An initialisation that fails,
///   as a key that cannot be unwrapped or algorithm markers that do not match
///   do, fails the call without `resetOnError`; with it, the plugin deletes
///   the prefix's entries and the shared key (`deleteAllDataAndKeys`), so
///   every other entry is then undecryptable, and carries on.
class AndroidSecureStoragePlugin {
  static const defaultPrefix =
      'VGhpcyBpcyB0aGUgcHJlZml4IGZvciBhIHNlY3VyZSBzdG9yYWdlCg';
  static const _channel = MethodChannel(
    'plugins.it_nomads.com/flutter_secure_storage',
  );

  /// The default data file's entries, by stored key.
  final Map<String, String> stored = {};

  /// Stored keys whose values fail to decrypt.
  final Set<String> unreadable = {};

  /// Each call as `<method> <storage object>`, the object named by
  /// `<namespace>|<key prefix>`.
  final List<String> calls = [];

  /// The prefix of each `deleteAll`, explicit or after a failed decrypt.
  final List<String> wipes = [];

  /// Key prefixes whose storage object fails to initialise.
  final Set<String> failInitialise = {};

  /// The storage objects, by name, in the order they initialised.
  final List<String> initialised = [];

  final Map<String, _Storage> _storages = {};

  void install() => TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, _handle);

  void uninstall() => TestDefaultBinaryMessengerBinding
      .instance
      .defaultBinaryMessenger
      .setMockMethodCallHandler(_channel, null);

  /// Stores [value] under the default prefix, as the app's default storage
  /// would, optionally unreadable.
  void seed(String key, String value, {bool readable = true}) {
    stored['${defaultPrefix}_$key'] = value;
    if (!readable) unreadable.add('${defaultPrefix}_$key');
  }

  /// The entries the app's default storage would name, by app key.
  Map<String, String> get defaultEntries => {
    for (final entry in stored.entries)
      if (entry.key.startsWith('${defaultPrefix}_'))
        entry.key.substring(defaultPrefix.length + 1): entry.value,
  };

  _Storage _storageFor(Map<Object?, Object?> options) {
    String option(String name) => (options[name] as String?) ?? '';
    final namespace = option('storageNamespace');
    final prefix = option('preferencesKeyPrefix').isEmpty
        ? defaultPrefix
        : option('preferencesKeyPrefix');
    final name =
        '${namespace.isEmpty ? 'FlutterSecureStorage' : 'ns:$namespace'}'
        '|$prefix';
    if (namespace.isNotEmpty) {
      throw UnsupportedError('This model has one data file.');
    }
    // Java's Boolean.parseBoolean, with the plugin's default of false.
    return _storages.putIfAbsent(
      name,
      () => _Storage(name, prefix, option('resetOnError') == 'true'),
    );
  }

  Future<Object?> _handle(MethodCall call) async {
    final arguments = call.arguments as Map<Object?, Object?>;
    final storage = _storageFor(
      (arguments['options'] as Map<Object?, Object?>?) ?? const {},
    );
    calls.add('${call.method} ${storage.name}');
    if (!storage.initialised) {
      if (failInitialise.contains(storage.prefix)) {
        if (!storage.resetOnError) {
          throw PlatformException(
            code: 'Exception encountered',
            message: 'Key mismatch after algorithm change',
          );
        }
        _deleteAll(storage);
        unreadable.addAll(stored.keys);
      }
      storage.initialised = true;
      initialised.add(storage.name);
    }
    final key = '${storage.prefix}_${arguments['key']}';
    switch (call.method) {
      case 'write':
        stored[key] = arguments['value']! as String;
        unreadable.remove(key);
        return null;
      case 'read':
        if (!stored.containsKey(key)) return null;
        if (unreadable.contains(key)) {
          if (!storage.resetOnError) throw _decryptFailure();
          stored.remove(key);
          unreadable.remove(key);
          return null;
        }
        return stored[key];
      case 'readAll':
        final matching = stored.keys.where((k) => k.contains(storage.prefix));
        if (matching.any(unreadable.contains)) {
          if (!storage.resetOnError) throw _decryptFailure();
          _deleteAll(storage);
          return <String, String>{};
        }
        return {
          for (final k in matching.toList())
            k.replaceFirst(RegExp('${storage.prefix}_'), ''): stored[k],
        };
      case 'containsKey':
        return stored.containsKey(key);
      case 'delete':
        stored.remove(key);
        unreadable.remove(key);
        return null;
      case 'deleteAll':
        _deleteAll(storage);
        return null;
    }
    throw MissingPluginException(call.method);
  }

  void _deleteAll(_Storage storage) {
    wipes.add(storage.prefix);
    stored.removeWhere((k, _) => k.contains(storage.prefix));
    unreadable.removeWhere((k) => k.contains(storage.prefix));
  }

  PlatformException _decryptFailure() => PlatformException(
    code: 'Exception encountered',
    message: 'Decryption failed',
  );
}

class _Storage {
  _Storage(this.name, this.prefix, this.resetOnError);
  final String name;
  final String prefix;
  final bool resetOnError;
  bool initialised = false;
}
