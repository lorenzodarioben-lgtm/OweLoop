import 'dart:async';

import 'package:oweloop/features/expenses/domain/expense_models.dart';
import 'package:oweloop/features/groups/domain/group_models.dart';
import 'package:oweloop/features/guest_claims/domain/guest_claim_models.dart';
import 'package:oweloop/features/invitations/domain/invitation_models.dart';
import 'package:oweloop/features/settlements/domain/settlement_models.dart';

import 'expenses_fakes.dart';
import 'groups_fakes.dart';
import 'guest_claims_fakes.dart';
import 'invitations_fakes.dart';
import 'settlements_fakes.dart';

/// `action:account` for each mutation that reaches a recording fake, with the
/// account signed in when the request arrived.
class CallLog {
  /// Reports the signed-in account at call time.
  String? Function()? account;
  final List<String> calls = [];

  void record(String action) => calls.add('$action:${account?.call()}');
}

class RecordingGroupsRepository extends FakeGroupsRepository {
  RecordingGroupsRepository(this.log, {super.groups});

  final CallLog log;

  /// The next single-group load waits for this completer.
  Completer<void>? holdGroupLoad;

  /// The next group-list load waits for this completer.
  Completer<void>? holdGroupsLoad;

  @override
  Future<AppGroup?> loadAccessibleGroup(String groupId) async {
    final hold = holdGroupLoad;
    holdGroupLoad = null;
    if (hold != null) await hold.future;
    return super.loadAccessibleGroup(groupId);
  }

  @override
  Future<List<AppGroup>> loadCurrentUserGroups() async {
    final hold = holdGroupsLoad;
    holdGroupsLoad = null;
    if (hold != null) await hold.future;
    return super.loadCurrentUserGroups();
  }

  @override
  Future<AppGroup> renameGroup({
    required String groupId,
    required GroupRenameInput input,
  }) {
    log.record('rename');
    return super.renameGroup(groupId: groupId, input: input);
  }

  @override
  Future<AppGroup> archiveGroup(String groupId) {
    log.record('archive');
    return super.archiveGroup(groupId);
  }

  @override
  Future<AppGroup> reopenGroup(String groupId) {
    log.record('reopen');
    return super.reopenGroup(groupId);
  }

  @override
  Future<void> leaveGroup(String groupId) {
    log.record('leave');
    return super.leaveGroup(groupId);
  }

  @override
  Future<GroupMember> addGuestMember({
    required String groupId,
    required GuestCreationInput input,
  }) {
    log.record('guest');
    return super.addGuestMember(groupId: groupId, input: input);
  }

  @override
  Future<GroupMember> removeGroupMember({
    required String groupId,
    required String memberId,
  }) {
    log.record('remove');
    return super.removeGroupMember(groupId: groupId, memberId: memberId);
  }

  @override
  Future<GroupMember> setGroupMemberRole({
    required String groupId,
    required String memberId,
    required GroupRole role,
  }) {
    log.record('role');
    return super.setGroupMemberRole(
      groupId: groupId,
      memberId: memberId,
      role: role,
    );
  }

  @override
  Future<void> transferGroupOwnership({
    required String groupId,
    required String successorMemberId,
  }) {
    log.record('transfer');
    return super.transferGroupOwnership(
      groupId: groupId,
      successorMemberId: successorMemberId,
    );
  }
}

class RecordingSettlementsRepository extends FakeSettlementsRepository {
  RecordingSettlementsRepository(this.log);

  final CallLog log;

  @override
  Future<SettlementRecord> voidSettlement({
    required String settlementId,
    required String groupId,
    required String currencyCode,
  }) {
    log.record('void-settlement');
    return super.voidSettlement(
      settlementId: settlementId,
      groupId: groupId,
      currencyCode: currencyCode,
    );
  }
}

class RecordingExpensesRepository extends FakeExpensesRepository {
  RecordingExpensesRepository(this.log);

  final CallLog log;

  @override
  Future<ExpenseRecord> voidExpense({
    required String expenseId,
    required String currencyCode,
  }) {
    log.record('void-expense');
    return super.voidExpense(expenseId: expenseId, currencyCode: currencyCode);
  }
}

class RecordingGuestClaimsRepository extends FakeGuestClaimsRepository {
  RecordingGuestClaimsRepository(this.log);

  final CallLog log;

  @override
  Future<void> createClaimRequest({
    required String groupId,
    required String guestMemberId,
    required GuestClaimInput input,
  }) {
    log.record('claim');
    return super.createClaimRequest(
      groupId: groupId,
      guestMemberId: guestMemberId,
      input: input,
    );
  }

  @override
  Future<void> revokeClaimRequest(String claimRequestId) {
    log.record('revoke-claim');
    return super.revokeClaimRequest(claimRequestId);
  }
}

class RecordingInvitationsRepository extends FakeInvitationsRepository {
  RecordingInvitationsRepository(this.log);

  final CallLog log;

  @override
  Future<void> createInvitation({
    required String groupId,
    required GroupInvitationInput input,
  }) {
    log.record('invite');
    return super.createInvitation(groupId: groupId, input: input);
  }

  @override
  Future<void> revokeInvitation(String invitationId) {
    log.record('revoke-invitation');
    return super.revokeInvitation(invitationId);
  }
}
