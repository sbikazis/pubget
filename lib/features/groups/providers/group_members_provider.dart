import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/group_authority.dart';
import '../models/group_models.dart';
import '../repositories/group_members_repository.dart';

final class GroupMembersProvider extends ChangeNotifier {
  GroupMembersProvider({required GroupMembersRepository repository})
    : _repository = repository;

  final GroupMembersRepository _repository;
  List<GroupMember> _members = const <GroupMember>[];
  List<JoinRequest> _requests = const <JoinRequest>[];
  List<GroupRoleDefinition> _roles = const <GroupRoleDefinition>[];
  List<GroupBan> _bans = const <GroupBan>[];
  List<RankAuditEvent> _audit = const <RankAuditEvent>[];
  List<MemberWarningRecord> _warnings = const <MemberWarningRecord>[];
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  String? _groupId;
  bool _hasMore = true;
  bool _disposed = false;
  int _groupEpoch = 0;
  int _membersEpoch = 0;
  int _requestsEpoch = 0;
  int _rolesEpoch = 0;
  int _bansEpoch = 0;
  int _historyEpoch = 0;

  List<GroupMember> get members => _members;
  List<JoinRequest> get requests => _requests;
  List<GroupRoleDefinition> get roles => _roles;
  List<GroupBan> get bans => _bans;
  List<RankAuditEvent> get audit => _audit;
  List<MemberWarningRecord> get warnings => _warnings;
  LoadingState get state => _state;
  Failure? get failure => _failure;
  bool get hasMore => _hasMore;

  List<RankOccupancy> get rankOccupancy => computeRankOccupancy(_members);

  void _resetForGroup(String groupId) {
    if (_groupId == groupId) return;
    _groupEpoch += 1;
    _membersEpoch += 1;
    _requestsEpoch += 1;
    _rolesEpoch += 1;
    _bansEpoch += 1;
    _historyEpoch += 1;
    _groupId = groupId;
    _members = const <GroupMember>[];
    _requests = const <JoinRequest>[];
    _roles = const <GroupRoleDefinition>[];
    _bans = const <GroupBan>[];
    _audit = const <RankAuditEvent>[];
    _warnings = const <MemberWarningRecord>[];
    _hasMore = true;
    _failure = null;
  }

  Future<void> load(String groupId) async {
    _resetForGroup(groupId);
    final groupEpoch = _groupEpoch;
    final epoch = ++_membersEpoch;
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();
    try {
      final result = await _repository.getMembers(groupId, limit: 500);
      if (_disposed || groupEpoch != _groupEpoch || epoch != _membersEpoch || _groupId != groupId) return;
      result.fold(
        onSuccess: (members) {
          _members = [...members]..sort(compareMembersByRankThenJoined);
          _hasMore = members.length == 500;
          _state = members.isEmpty ? LoadingState.empty : LoadingState.loaded;
          _failure = null;
          _safeNotify();
        },
        onFailure: _setFailure,
      );
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || epoch != _membersEpoch || _groupId != groupId) return;
      _setFailure(
        const UnknownError('Group members could not be loaded. Please retry.'),
      );
    }
  }

  Future<void> loadMore() async {
    final groupId = _groupId;
    if (groupId == null || !_hasMore || _members.isEmpty) return;
    final groupEpoch = _groupEpoch;
    final epoch = ++_membersEpoch;
    _state = LoadingState.loadingMore;
    _safeNotify();
    try {
      final result = await _repository.getMembers(
        groupId,
        limit: 100,
        afterUid: _members.last.uid,
      );
      if (_disposed || groupEpoch != _groupEpoch || epoch != _membersEpoch || _groupId != groupId) return;
      result.fold(
        onSuccess: (members) {
          _members = <GroupMember>[..._members, ...members]
            ..sort(compareMembersByRankThenJoined);
          _hasMore = members.length == 100;
          _state = LoadingState.loaded;
          _failure = null;
          _safeNotify();
        },
        onFailure: (failure) {
          _failure = failure;
          _state = _members.isEmpty
              ? _stateFor(failure)
              : LoadingState.loaded;
          _safeNotify();
        },
      );
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || epoch != _membersEpoch || _groupId != groupId) return;
      _failure = const UnknownError(
        'More group members could not be loaded. Please retry.',
      );
      _state = _members.isEmpty ? LoadingState.error : LoadingState.loaded;
      _safeNotify();
    }
  }

  Future<void> loadRequests(String groupId) async {
    _resetForGroup(groupId);
    final groupEpoch = _groupEpoch;
    final epoch = ++_requestsEpoch;
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();
    try {
      final result = await _repository.getJoinRequests(groupId);
      if (_disposed || groupEpoch != _groupEpoch || epoch != _requestsEpoch || _groupId != groupId) return;
      result.fold(
        onSuccess: (requests) {
          _requests = requests;
          _state = requests.isEmpty ? LoadingState.empty : LoadingState.loaded;
          _failure = null;
          _safeNotify();
        },
        onFailure: _setFailure,
      );
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || epoch != _requestsEpoch || _groupId != groupId) return;
      _setFailure(
        const UnknownError('Join requests could not be loaded. Please retry.'),
      );
    }
  }

  Future<void> loadRoles(String groupId) async {
    _resetForGroup(groupId);
    final groupEpoch = _groupEpoch;
    final epoch = ++_rolesEpoch;
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();
    try {
      final result = await _repository.getRoles(groupId);
      if (_disposed || groupEpoch != _groupEpoch || epoch != _rolesEpoch || _groupId != groupId) return;
      result.fold(
        onSuccess: (roles) {
          _roles = roles;
          _state = roles.isEmpty ? LoadingState.empty : LoadingState.loaded;
          _failure = null;
          _safeNotify();
        },
        onFailure: _setFailure,
      );
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || epoch != _rolesEpoch || _groupId != groupId) return;
      _setFailure(
        const UnknownError('Group roles could not be loaded. Please retry.'),
      );
    }
  }

  Future<Result<String>> createInvite(String toUid) async {
    final groupId = _groupId;
    if (groupId == null) {
      return const FailureResult<String>(
        UnknownError('No active group is selected.'),
      );
    }
    final groupEpoch = _groupEpoch;
    try {
      final result = await _repository.createInvite(
        groupId: groupId,
        toUid: toUid,
      );
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return result;
      }
      if (!result.isSuccess) _setFailure(result.failureOrNull!);
      return result;
    } on Object {
      const failure = UnknownError(
        'The invite could not be created. Please try again.',
      );
      if (!_disposed && groupEpoch == _groupEpoch && groupId == _groupId) {
        _setFailure(failure);
      }
      return const FailureResult<String>(failure);
    }
  }

  Future<Result<List<GroupMember>>> lookupInviteCandidates(
    String query,
  ) async {
    try {
      return await _repository.lookupInviteCandidates(query: query);
    } on Object {
      return const FailureResult<List<GroupMember>>(
        UnknownError('Invite candidates could not be loaded. Please retry.'),
      );
    }
  }

  Future<Result<void>> updateRolePermissions(
    PubgetRank role,
    Set<GroupPermission> permissions,
  ) async {
    final groupId = _groupId;
    if (groupId == null) {
      return const FailureResult<void>(
        UnknownError('No active group is selected.'),
      );
    }
    final groupEpoch = _groupEpoch;
    try {
      final result = await _repository.updateRolePermissions(
        groupId: groupId,
        role: role,
        permissions: permissions,
      );
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return result;
      }
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
      } else {
        await loadRoles(groupId);
      }
      return result;
    } on Object {
      const failure = UnknownError(
        'Role permissions could not be saved. Please retry.',
      );
      if (!_disposed && groupEpoch == _groupEpoch && groupId == _groupId) {
        _setFailure(failure);
      }
      return const FailureResult<void>(failure);
    }
  }

  Future<Result<void>> changeRole(String uid, PubgetRank role) => _act(
    () => _repository.changeRole(groupId: _groupId!, uid: uid, role: role),
  );

  Future<Result<void>> kick(String uid) =>
      _act(() => _repository.kickMember(groupId: _groupId!, uid: uid));

  Future<Result<void>> ban(String uid) =>
      _act(() => _repository.banMember(groupId: _groupId!, uid: uid));

  Future<Result<void>> warnMember({
    required String uid,
    required MemberWarningType type,
    required String details,
  }) => _act(
    () => _repository.warnMember(
      groupId: _groupId!,
      uid: uid,
      type: type.name,
      details: details,
    ),
  );

  Future<Result<void>> transferOwnership(String uid) async {
    final groupId = _groupId;
    if (groupId == null) {
      const failure = UnknownError('No active group is selected.');
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
    final groupEpoch = _groupEpoch;
    _state = LoadingState.refreshing;
    _safeNotify();
    try {
      final prepared = await _repository.prepareOwnershipTransfer(
        groupId: groupId,
        uid: uid,
      );
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return const FailureResult<void>(
          UnknownError('The group changed before ownership transfer finished.'),
        );
      }
      if (!prepared.isSuccess) {
        _setFailure(prepared.failureOrNull!);
        return FailureResult<void>(prepared.failureOrNull!);
      }
      return _act(
        () => _repository.transferOwnership(
          groupId: groupId,
          uid: uid,
          confirmationToken: prepared.valueOrNull!,
        ),
      );
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return const FailureResult<void>(
          UnknownError('The group changed before ownership transfer finished.'),
        );
      }
      const failure = UnknownError(
        'Ownership transfer could not be prepared. Please retry.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  Future<void> loadBans(String groupId) async {
    _resetForGroup(groupId);
    final groupEpoch = _groupEpoch;
    final epoch = ++_bansEpoch;
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();
    try {
      final result = await _repository.getBans(groupId);
      if (_disposed || groupEpoch != _groupEpoch || epoch != _bansEpoch || _groupId != groupId) return;
      result.fold(
        onSuccess: (bans) {
          _bans = bans;
          _state = bans.isEmpty ? LoadingState.empty : LoadingState.loaded;
          _failure = null;
          _safeNotify();
        },
        onFailure: _setFailure,
      );
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || epoch != _bansEpoch || _groupId != groupId) return;
      _setFailure(
        const UnknownError('Group bans could not be loaded. Please retry.'),
      );
    }
  }

  Future<Result<void>> unban(String uid) async {
    final groupId = _groupId;
    if (groupId == null) {
      const failure = UnknownError('No active group is selected.');
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
    final groupEpoch = _groupEpoch;
    _state = LoadingState.refreshing;
    _safeNotify();
    try {
      final result = await _repository.unbanMember(
        groupId: groupId,
        uid: uid,
      );
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return result;
      }
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
        return result;
      }
      await loadBans(groupId);
      return result;
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return const FailureResult<void>(
          UnknownError('The group changed before the action finished.'),
        );
      }
      const failure = UnknownError(
        'The member could not be unbanned. Please retry.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  Future<void> loadMemberHistory({
    required String groupId,
    required String targetUid,
  }) async {
    _resetForGroup(groupId);
    final groupEpoch = _groupEpoch;
    final epoch = ++_historyEpoch;
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();
    try {
      final audit = await _repository.getRankAudit(
        groupId,
        targetUid: targetUid,
      );
      final warnings = await _repository.getWarnings(
        groupId,
        targetUid: targetUid,
      );
      if (_disposed || groupEpoch != _groupEpoch || epoch != _historyEpoch || _groupId != groupId) return;
      if (!audit.isSuccess) {
        _setFailure(audit.failureOrNull!);
        return;
      }
      if (!warnings.isSuccess) {
        _setFailure(warnings.failureOrNull!);
        return;
      }
      _audit = audit.valueOrNull ?? const <RankAuditEvent>[];
      _warnings = warnings.valueOrNull ?? const <MemberWarningRecord>[];
      _state = LoadingState.loaded;
      _failure = null;
      _safeNotify();
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || epoch != _historyEpoch || _groupId != groupId) return;
      _setFailure(
        const UnknownError('Member history could not be loaded. Please retry.'),
      );
    }
  }

  Future<Result<void>> decideRequest(
    String uid, {
    required bool accept,
  }) async {
    final groupId = _groupId;
    if (groupId == null) {
      return const FailureResult<void>(
        UnknownError('No active group is selected.'),
      );
    }
    final groupEpoch = _groupEpoch;
    _state = LoadingState.refreshing;
    _failure = null;
    _safeNotify();
    try {
      final result = accept
          ? await _repository.acceptJoinRequest(groupId: groupId, uid: uid)
          : await _repository.rejectJoinRequest(groupId: groupId, uid: uid);
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return result;
      }
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
        return result;
      }
      await loadRequests(groupId);
      return result;
    } on Object {
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return const FailureResult<void>(
          UnknownError('The group changed before the request decision finished.'),
        );
      }
      const failure = UnknownError(
        'The join request decision failed. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  Future<Result<void>> _act(Future<Result<void>> Function() action) async {
    final groupId = _groupId;
    if (groupId == null) {
      return const FailureResult<void>(
        UnknownError('No active group is selected.'),
      );
    }
    final groupEpoch = _groupEpoch;
    _state = LoadingState.refreshing;
    _safeNotify();
    try {
      final result = await action();
      if (_disposed || groupEpoch != _groupEpoch || groupId != _groupId) {
        return result;
      }
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
        return result;
      }
      await load(groupId);
      return result;
    } on Object {
      const failure = UnknownError(
        'The group member action failed. Please try again.',
      );
      if (!_disposed && groupEpoch == _groupEpoch && groupId == _groupId) {
        _setFailure(failure);
      }
      return const FailureResult<void>(failure);
    }
  }

  LoadingState _stateFor(Failure failure) => failure is NetworkError
      ? LoadingState.offline
      : LoadingState.error;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _setFailure(Failure failure) {
    _failure = failure;
    _state = _stateFor(failure);
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    _groupEpoch += 1;
    _membersEpoch += 1;
    _requestsEpoch += 1;
    _rolesEpoch += 1;
    _bansEpoch += 1;
    _historyEpoch += 1;
    super.dispose();
  }
}
