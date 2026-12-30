import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../state/authentication_providers.dart';

abstract interface class AccountRepository {
  Future<Map<String, dynamic>> exportPersonalData();
  Future<List<String>> deletionBlockers();

  /// Deletes [accountId], the account the caller confirmed, only while it
  /// is the device's current session; otherwise sends nothing and throws.
  /// Once the server confirms the deletion, and before any local sign-out,
  /// awaits [onDeletionConfirmed], for a limited time; an error it throws is
  /// ignored, because the deletion stays confirmed. Returns normally only
  /// after a confirmed deletion, without waiting for the local sign-out to
  /// finish; any other outcome throws without calling it.
  Future<void> deleteAccount(
    String password, {
    required String accountId,
    required Future<void> Function() onDeletionConfirmed,
  });
}

class SupabaseAccountRepository implements AccountRepository {
  SupabaseAccountRepository(
    this.client, {
    this.onSignedOut,
    this.confirmationLimit = const Duration(seconds: 20),
  });
  final SupabaseClient client;

  /// Called with the deleted account once its local session is gone. The
  /// SDK's own signedOut event waits for the device storage, and does not come
  /// at all if that fails.
  final void Function(String accountId)? onSignedOut;

  /// How long the confirmation callback can hold up the sign-out. Longer than
  /// the 15 s limit of the disk fence (`flushSecureStorage`) it can wait for.
  final Duration confirmationLimit;
  @override
  Future<Map<String, dynamic>> exportPersonalData() async =>
      Map<String, dynamic>.from(
        await client.rpc('export_personal_data') as Map,
      );
  @override
  Future<List<String>> deletionBlockers() async {
    final rows = await client.rpc('get_account_deletion_blockers');
    return (rows as List)
        .map((dynamic row) => '${row['group_name']}: ${row['reason']}')
        .toList();
  }

  @override
  Future<void> deleteAccount(
    String password, {
    required String accountId,
    required Future<void> Function() onDeletionConfirmed,
  }) async {
    // The function deletes whichever account the sent token authenticates.
    // The caller confirmed accountId, but the device's session can change
    // before its app state learns of it, so the session read here must still
    // be accountId's. Without an explicit header the client reads the token
    // at send time, after awaits, so it could belong to a session that
    // became current since this read. Send the token of the session read
    // here instead.
    var session = client.auth.currentSession;
    if (session == null || session.user.id != accountId) {
      throw const AccountOperationException(_notConfirmed);
    }
    if (session.isExpired) {
      final refreshed = (await client.auth.refreshSession(
        session.refreshToken,
      )).session;
      if (refreshed == null || refreshed.user.id != accountId) {
        throw const AccountOperationException(_notConfirmed);
      }
      session = refreshed;
    }
    final response = await client.functions.invoke(
      'delete-account',
      headers: {'Authorization': 'Bearer ${session.accessToken}'},
      body: {'password': password},
    );
    if (response.status != 200 ||
        response.data is! Map ||
        response.data['deleted'] != true) {
      throw const AccountOperationException(_notConfirmed);
    }
    // Before the sign-out, so that what the callback persists is not lost
    // to an app exit during the sign-out.
    try {
      await onDeletionConfirmed().timeout(confirmationLimit);
    } catch (_) {}
    // Auth may already have removed the server session. Clear the local copy
    // only while it still belongs to the deleted account: a local sign-out
    // ends whichever session is current, and another account may have
    // signed in while the deletion or the callback was in flight.
    final currentId = client.auth.currentUser?.id;
    if (currentId != null && currentId != accountId) return;
    // The deletion is confirmed, and that is what this method reports. gotrue
    // removes the local session before its first await (gotrue 2.26.0
    // gotrue_client.dart:979-1011). What follows can fail or never finish:
    // the device storage, then Auth, which can reject the deleted user's
    // token. Neither changes the result, so neither is waited for. With no
    // session left there is nothing to sign out, only the app to tell.
    if (currentId != null) {
      client.auth.signOut(scope: SignOutScope.local).ignore();
    }
    onSignedOut?.call(accountId);
  }
}

const _notConfirmed =
    'Account deletion is not confirmed. Check your connection and account status before retrying.';

class AccountOperationException implements Exception {
  const AccountOperationException(this.message);
  final String message;
}

final accountRepositoryProvider = Provider<AccountRepository>(
  (ref) => SupabaseAccountRepository(
    Supabase.instance.client,
    onSignedOut: (accountId) => ref
        .read(authenticationControllerProvider)
        .deletedAccountSignedOut(accountId),
  ),
);
