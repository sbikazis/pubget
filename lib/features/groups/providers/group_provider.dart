import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/group_authority.dart';
import '../models/group_models.dart';
import '../repositories/group_repository.dart';

enum LeaveState { idle, pending, confirmed, reverted }

final class GroupProvider extends ChangeNotifier {
  GroupProvider({required GroupRepository repository})
    : _repository = repository;

  final GroupRepository _repository;
  Group? _group;
  GroupMember? _membership;
  List<Group> _searchResults = const <Group>[];
  List<Group> _joinedGroups = const <Group>[];
  StreamSubscription<Result<List<Group>>>? _joinedSubscription;
  String? _joinedUserId;
  LoadingState _state = LoadingState.initial;
  LoadingState _joinedState = LoadingState.initial;
  Failure? _failure;
  Failure? _joinedFailure;
  LeaveState _leaveState = LeaveState.idle;
  Future<void>? _leaveOperation;
  bool _viewerBanned = false;
  bool _pendingRequest = false;
  bool _creating = false;
  bool _disposed = false;
  int _loadEpoch = 0;

  Group? get group => _group;
  GroupMember? get membership => _membership;
  List<Group> get searchResults => _searchResults;
  List<Group> get joinedGroups => _joinedGroups;
  LoadingState get state => _state;
  LoadingState get joinedState => _joinedState;
  Failure? get failure => _failure;
  Failure? get joinedFailure => _joinedFailure;
  LeaveState get leaveState => _leaveState;
  Future<void>? get leaveOperation => _leaveOperation;
  bool get isMember => _membership != null;

  /// Mikado rank or document founder id match (ownership fallback).
  bool get isFounder =>
      _membership?.role == PubgetRank.mikado ||
      (_group != null &&
          _membership != null &&
          _group!.founderId == _membership!.uid);
  PubgetRank? get viewerRank => _membership?.role;
  Set<GroupPermission> get viewerPermissions => memberPermissions(_membership);
  bool get hasEntryHub =>
      viewerRank != null && rankHasAdminEntryHub(viewerRank!);
  bool get usesFullDashboard =>
      viewerRank != null && rankUsesFullDashboard(viewerRank!);
  bool get canManageEvents => memberCanManageEvents(_membership);
  bool get canCreateEvents => memberCanCreateEvents(_membership);
  bool get canManageSettings => memberCanManageSettings(_membership);
  bool get canManageMembers => memberCanManageMembers(_membership);
  bool get canInvite => GroupAuthority.canInvite(_membership);
  bool get canUnban => GroupAuthority.canUnban(_membership);
  bool get canManageRoles => GroupAuthority.canManageRoles(_membership);
  bool get canWarn => GroupAuthority.canWarn(_membership);
  bool get canViewBannedMembers =>
      GroupAuthority.canViewBannedMembers(_membership);
  int get unreadCount => _joinedGroups.where((group) => group.hasUnread).length;

  /// Unread in groups founded by [userId] — backs the "My Groups" tab badge.
  int foundedUnreadCount(String userId) =>
      foundedGroups(userId).where((group) => group.hasUnread).length;

  /// Unread in groups joined but not founded by [userId] — backs the "Joined"
  /// tab badge so it never duplicates the "My Groups" badge.
  int memberUnreadCount(String userId) =>
      memberGroups(userId).where((group) => group.hasUnread).length;
  bool get viewerBanned => _viewerBanned;
  bool get pendingRequest => _pendingRequest;
  bool get creating => _creating;
  List<Group> foundedGroups(String userId) => _joinedGroups
      .where((group) => group.founderId == userId)
      .toList(growable: false);
  List<Group> memberGroups(String userId) => _joinedGroups
      .where((group) => group.founderId != userId)
      .toList(growable: false);

  Future<Result<List<RoleplayCharacter>>> loadReserved(
    String groupId,
  ) async {
    try {
      return await _repository.reservedCharacters(groupId);
    } on Object {
      return const FailureResult<List<RoleplayCharacter>>(
        UnknownError(
          'Reserved characters could not be loaded. Please try again.',
        ),
      );
    }
  }

  Future<Result<Group>> create(GroupDraft draft) async {
    if (_creating) {
      return const FailureResult<Group>(
        ValidationError('Group creation is already in progress.'),
      );
    }
    _creating = true;
    _start();
    late final Result<Group> result;
    try {
      result = await _repository.createGroup(draft);
    } on Object {
      _creating = false;
      const failure = UnknownError(
        'The group could not be created. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<Group>(failure);
    }
    _creating = false;
    result.fold(
      onSuccess: (group) {
        _group = group;
        _membership = GroupMember(
          uid: group.founderId,
          role: PubgetRank.mikado,
        );
        _state = LoadingState.loaded;
        notifyListeners();
      },
      onFailure: _setFailure,
    );
    return result;
  }

  Future<void> load({required String groupId, required String userId}) async {
    final epoch = ++_loadEpoch;
    _group = null;
    _membership = null;
    _viewerBanned = false;
    _pendingRequest = false;
    _promoting = false;
    _start();
    try {
      final results = await Future.wait<Object>([
        _repository.getGroup(groupId),
        _repository.getMembership(groupId, userId),
        _repository.isBanned(groupId: groupId, userId: userId),
        _repository.hasPendingRequest(groupId: groupId, userId: userId),
      ]);
      if (_disposed || epoch != _loadEpoch) return;
      final groupResult = results[0] as Result<Group>;
      final membershipResult = results[1] as Result<GroupMember?>;
      final bannedResult = results[2] as Result<bool>;
      final pendingResult = results[3] as Result<bool>;
      if (!groupResult.isSuccess) {
        _setFailure(groupResult.failureOrNull!);
        return;
      }
      if (!membershipResult.isSuccess) {
        _setFailure(membershipResult.failureOrNull!);
        return;
      }
      if (!bannedResult.isSuccess) {
        _setFailure(bannedResult.failureOrNull!);
        return;
      }
      if (!pendingResult.isSuccess) {
        _setFailure(pendingResult.failureOrNull!);
        return;
      }
      _group = groupResult.valueOrNull;
      _membership = membershipResult.valueOrNull;
      _viewerBanned = bannedResult.valueOrNull ?? false;
      _pendingRequest = pendingResult.valueOrNull ?? false;
      _state = LoadingState.loaded;
      notifyListeners();
    } on Object {
      if (_disposed || epoch != _loadEpoch) return;
      _setFailure(
        const UnknownError('The group could not be loaded. Please retry.'),
      );
    }
  }

  Future<void> search(String query) async {
    _start();
    try {
      final result = await _repository.searchGroups(query);
      if (_disposed) return;
      result.fold(
        onSuccess: (groups) {
          _searchResults = groups;
          _state = groups.isEmpty ? LoadingState.empty : LoadingState.loaded;
          notifyListeners();
        },
        onFailure: _setFailure,
      );
    } on Object {
      _setFailure(
        const UnknownError('Groups could not be searched. Please try again.'),
      );
    }
  }

  Future<void> loadJoined(String userId) => openJoined(userId);

  Future<void> openJoined(String userId) async {
    if (_joinedUserId == userId && _joinedSubscription != null) return;
    await _joinedSubscription?.cancel();
    _joinedUserId = userId;
    _joinedFailure = null;
    _joinedState = LoadingState.loading;
    _safeNotify();
    final first = Completer<void>();
    try {
      _joinedSubscription = _repository.watchJoinedGroups(userId).listen(
        (result) {
          if (_disposed || _joinedUserId != userId) return;
          result.fold(
            onSuccess: (groups) {
              _joinedGroups = groups;
              _joinedFailure = null;
              _joinedState =
                  groups.isEmpty ? LoadingState.empty : LoadingState.loaded;
            },
            onFailure: (failure) {
              _joinedFailure = failure;
              _joinedState = failure is NetworkError
                  ? LoadingState.offline
                  : LoadingState.error;
            },
          );
          if (!first.isCompleted) first.complete();
          _safeNotify();
        },
        onError: (_) {
          if (_disposed || _joinedUserId != userId) return;
          _joinedFailure = const UnknownError(
            'Joined groups could not be loaded. Please retry.',
          );
          _joinedState = LoadingState.error;
          if (!first.isCompleted) first.complete();
          _safeNotify();
        },
        onDone: () {
          if (_disposed ||
              _joinedUserId != userId ||
              first.isCompleted) {
            return;
          }
          _joinedFailure = const UnknownError(
            'The joined groups stream ended before data arrived.',
          );
          _joinedState = LoadingState.error;
          first.complete();
          _safeNotify();
        },
      );
    } on Object {
      if (!_disposed && _joinedUserId == userId) {
        _joinedFailure = const UnknownError(
          'Joined groups could not be opened. Please retry.',
        );
        _joinedState = LoadingState.error;
        if (!first.isCompleted) first.complete();
        _safeNotify();
      }
    }
    await first.future;
  }

  Future<void> closeJoined() async {
    await _joinedSubscription?.cancel();
    _joinedSubscription = null;
    _joinedUserId = null;
    _joinedGroups = const <Group>[];
    _joinedFailure = null;
    _joinedState = LoadingState.initial;
    if (!_disposed) notifyListeners();
  }

  Future<Result<void>> join(
    String groupId, {
    required String userId,
    String? inviteId,
    GroupJoinPayload? join,
  }) async {
    final epoch = _loadEpoch;
    _start();
    try {
      final result = await _repository.joinGroup(
        groupId: groupId,
        inviteId: inviteId,
        join: join,
      );
      if (_disposed || epoch != _loadEpoch) return result;
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
        return result;
      }
      // The callable confirms the mutation; membership is then read from the
      // authoritative membership document rather than fabricated locally.
      final membershipResult = await _repository.getMembership(groupId, userId);
      if (_disposed || epoch != _loadEpoch) return result;
      if (!membershipResult.isSuccess) {
        _setFailure(membershipResult.failureOrNull!);
        return FailureResult<void>(membershipResult.failureOrNull!);
      }
      final membership = membershipResult.valueOrNull;
      if (membership == null) {
        const failure = UnknownError(
          'Membership was not available after joining.',
        );
        _setFailure(failure);
        return const FailureResult<void>(failure);
      }
      _membership = membership;
      try {
        final groupResult = await _repository.getGroup(groupId);
        if (!_disposed && epoch == _loadEpoch && groupResult.isSuccess) {
          _group = groupResult.valueOrNull;
        }
      } on Object {
        // Membership is already confirmed. Keep it, and let the details page
        // retry the non-critical group metadata read.
      }
      if (_disposed || epoch != _loadEpoch) return result;
      _state = LoadingState.loaded;
      _safeNotify();
      return result;
    } on Object {
      if (_disposed || epoch != _loadEpoch) {
        return const FailureResult<void>(
          UnknownError('The group changed before joining finished.'),
        );
      }
      const failure = UnknownError(
        'Joining the group failed. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  Future<Result<void>> requestToJoin(
    String groupId, {
    GroupJoinPayload? join,
  }) async {
    final epoch = _loadEpoch;
    _start();
    try {
      final result = await _repository.requestToJoin(
        groupId: groupId,
        join: join,
      );
      if (_disposed || epoch != _loadEpoch) return result;
      result.fold(
        onSuccess: (_) {
          _pendingRequest = true;
          _state = LoadingState.loaded;
          _safeNotify();
        },
        onFailure: _setFailure,
      );
      return result;
    } on Object {
      if (_disposed || epoch != _loadEpoch) {
        return const FailureResult<void>(
          UnknownError('The group changed before the request finished.'),
        );
      }
      const failure = UnknownError(
        'The join request could not be sent. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  Future<Result<void>> updateSettings({
    required String groupId,
    required GroupSettingsUpdate settings,
  }) async {
    final epoch = _loadEpoch;
    _failure = null;
    _state = LoadingState.refreshing;
    _safeNotify();
    try {
      final result = await _repository.updateGroupSettings(
        groupId: groupId,
        settings: settings,
      );
      if (_disposed || epoch != _loadEpoch) return result;
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
        return result;
      }
      try {
        final groupResult = await _repository.getGroup(groupId);
        if (!_disposed &&
            epoch == _loadEpoch &&
            groupResult.isSuccess &&
            groupResult.valueOrNull != null) {
          _group = groupResult.valueOrNull;
        }
      } on Object {
        // The server update succeeded; use its confirmed fields locally while
        // a subsequent details read can refresh the remaining metadata.
      }
      if (_disposed || epoch != _loadEpoch) return result;
      final current = _group;
      if (current != null && current.id == groupId) {
        _group = current.copyWith(
          name: settings.name,
          description: settings.description,
          rules: settings.rules,
          joinPolicy: settings.joinPolicy,
          isSearchable: settings.isSearchable,
        );
      }
      _state = LoadingState.loaded;
      _safeNotify();
      return result;
    } on Object {
      if (_disposed || epoch != _loadEpoch) {
        return const FailureResult<void>(
          UnknownError('The group changed before settings were saved.'),
        );
      }
      const failure = UnknownError(
        'Group settings could not be saved. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  bool _promoting = false;
  bool get promoting => _promoting;

  Future<Result<void>> promote(String groupId) async {
    if (_promoting) {
      return const FailureResult<void>(
        ValidationError('Promotion is already in progress.'),
      );
    }
    final epoch = _loadEpoch;
    _promoting = true;
    _failure = null;
    _safeNotify();
    try {
      final result = await _repository.promoteGroup(groupId);
      if (_disposed || epoch != _loadEpoch) return result;
      if (!result.isSuccess) {
        _setFailure(result.failureOrNull!);
        return result;
      }
      try {
        final groupResult = await _repository.getGroup(groupId);
        if (!_disposed &&
            epoch == _loadEpoch &&
            groupResult.isSuccess &&
            groupResult.valueOrNull != null) {
          _group = groupResult.valueOrNull;
        }
      } on Object {
        // The promotion result is authoritative; metadata can be refreshed
        // when the group page next loads.
      }
      if (_disposed || epoch != _loadEpoch) return result;
      _state = LoadingState.loaded;
      _safeNotify();
      return result;
    } on Object {
      if (_disposed || epoch != _loadEpoch) {
        return const FailureResult<void>(
          UnknownError('The group changed before promotion finished.'),
        );
      }
      const failure = UnknownError(
        'The group could not be promoted. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        _promoting = false;
        _safeNotify();
      }
    }
  }

  Future<Result<void>> disband(String groupId) async {
    final epoch = _loadEpoch;
    _start();
    try {
      final result = await _repository.disbandGroup(groupId);
      if (_disposed || epoch != _loadEpoch) return result;
      result.fold(
        onSuccess: (_) {
          _group = null;
          _membership = null;
          _state = LoadingState.empty;
          _safeNotify();
        },
        onFailure: _setFailure,
      );
      return result;
    } on Object {
      if (_disposed || epoch != _loadEpoch) {
        return const FailureResult<void>(
          UnknownError('The group changed before disbanding finished.'),
        );
      }
      const failure = UnknownError(
        'The group could not be disbanded. Please try again.',
      );
      _setFailure(failure);
      return const FailureResult<void>(failure);
    }
  }

  void leaveOptimistically(String groupId) {
    if (_membership == null || _leaveState == LeaveState.pending) return;
    final previous = _membership;
    _membership = null;
    _leaveState = LeaveState.pending;
    notifyListeners();
    final operation = _confirmLeave(groupId, previous!);
    _leaveOperation = operation;
    unawaited(operation);
  }

  Future<void> _confirmLeave(String groupId, GroupMember previous) async {
    final epoch = _loadEpoch;
    try {
      final result = await _repository.leaveGroup(groupId);
      if (_disposed || epoch != _loadEpoch) return;
      result.fold(
        onSuccess: (_) {
          _leaveState = LeaveState.confirmed;
          _failure = null;
          _safeNotify();
        },
        onFailure: (failure) {
          _membership = previous;
          _leaveState = LeaveState.reverted;
          _failure = failure;
          _state = failure is NetworkError
              ? LoadingState.offline
              : LoadingState.error;
          _safeNotify();
        },
      );
    } on Object {
      if (_disposed || epoch != _loadEpoch) return;
      _membership = previous;
      _leaveState = LeaveState.reverted;
      _failure = const UnknownError(
        'Leaving the group failed. Your membership was restored.',
      );
      _state = LoadingState.error;
      _safeNotify();
    }
  }

  void _start() {
    _failure = null;
    _state = LoadingState.loading;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  void _setFailure(Failure failure) {
    if (_disposed) return;
    _failure = failure;
    _state = failure is NetworkError
        ? LoadingState.offline
        : LoadingState.error;
    _safeNotify();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_joinedSubscription?.cancel());
    super.dispose();
  }
}
