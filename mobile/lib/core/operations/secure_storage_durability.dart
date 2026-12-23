import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// The one secure-storage configuration of the app. Every store that keeps
/// financial recovery records, unsent drafts, deleted-account cleanup
/// records or device preferences uses it; a source test fails if `lib/`
/// constructs `FlutterSecureStorage` anywhere else.
///
/// Threat: on Android, flutter_secure_storage 11.2.0 keeps one native
/// storage object per `<namespace>|<key prefix>`, so all of these stores
/// share the default object, and the options of the call whose
/// initialisation first succeeds govern that object for the rest of the
/// process. One exception: an error thrown outside the storage callbacks
/// after initialisation reaches the method runner's catch-all
/// (`FlutterSecureStoragePlugin.java:275`), which reads the failing call's
/// own options and, with `resetOnError`, deletes every entry of the prefix
/// and reports success; so every call, not only the first, must leave it
/// off. With the plugin's default `resetOnError`, a value that cannot be
/// decrypted is deleted and read as absent, a `readAll` that meets one
/// deletes every entry, and a failed initialisation deletes the key every
/// entry is encrypted with. An unreadable record of an unresolved financial
/// request would then read as "nothing pending", and a new request could be
/// sent in place of it. With `resetOnError` off those calls fail instead and
/// the data stays on disk. A single construction that left it on, in any
/// store, would bind the shared object whenever it happened to initialise it
/// first.
///
/// Only `resetOnError` differs from the plugin's defaults: the data file,
/// key prefix, cipher algorithms and therefore the stored ciphertext stay
/// as they were, and the disk fence below is unchanged.
const appSecureStorage = FlutterSecureStorage(
  aOptions: AndroidOptions(resetOnError: false),
);

/// flutter_secure_storage 11.2.0 acknowledges Android SharedPreferences.apply
/// before disk completion. The native fence waits for those queued writes off
/// the UI thread. No key, credential or financial payload crosses this channel.
Future<void> flushSecureStorage({
  bool? android,
  MethodChannel channel = const MethodChannel('oweloop/secure_storage'),
  Duration timeout = const Duration(seconds: 15),
}) async {
  if (!(android ?? Platform.isAndroid)) return;
  if (await channel.invokeMethod<bool>('flush').timeout(timeout) != true) {
    throw StateError('Secure storage persistence was not confirmed.');
  }
}
