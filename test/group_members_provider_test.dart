import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/groups/providers/group_members_provider.dart';
import 'package:pubget/features/groups/repositories/group_members_repository.dart';

void main() {
  test('a thrown member roster read becomes a recoverable error', () async {
    final provider = GroupMembersProvider(
      repository: _ThrowingGroupMembersRepository(),
    );
    addTearDown(provider.dispose);

    await provider.load('group-1');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isA<UnknownError>());
    expect(provider.members, isEmpty);
  });

  test('a thrown join-request read becomes a recoverable error', () async {
    final provider = GroupMembersProvider(
      repository: _ThrowingGroupMembersRepository(),
    );
    addTearDown(provider.dispose);

    await provider.loadRequests('group-1');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isA<UnknownError>());
  });

  test('deciding a join request refreshes the request queue, not members', () async {
    final repository = _JoinRequestRepository();
    final provider = GroupMembersProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.loadRequests('group-1');
    final result = await provider.decideRequest('user-1', accept: false);

    expect(result.isSuccess, isTrue);
    expect(repository.requestReads, 2);
    expect(repository.rejectCalls, 1);
    expect(repository.memberReads, 0);
    expect(provider.requests, isEmpty);
    expect(provider.state, LoadingState.empty);
  });

  test('a thrown member action returns a typed failure', () async {
    final provider = GroupMembersProvider(
      repository: _ThrowingGroupMembersRepository(),
    );
    addTearDown(provider.dispose);
    await provider.load('group-1');

    final result = await provider.kick('member-1');

    expect(result.isSuccess, isFalse);
    expect(result.failureOrNull, isA<UnknownError>());
    expect(provider.state, LoadingState.error);
  });
}

final class _ThrowingGroupMembersRepository
    implements GroupMembersRepository {
  @override
  Future<Result<List<GroupMember>>> getMembers(
    String groupId, {
    int limit = 25,
    String? afterUid,
  }) async {
    throw StateError('member service unavailable');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}


final class _JoinRequestRepository implements GroupMembersRepository {
  int requestReads = 0;
  int rejectCalls = 0;
  int memberReads = 0;

  @override
  Future<Result<List<JoinRequest>>> getJoinRequests(String groupId) async {
    requestReads += 1;
    return const Success<List<JoinRequest>>(<JoinRequest>[]);
  }

  @override
  Future<Result<void>> rejectJoinRequest({
    required String groupId,
    required String uid,
  }) async {
    rejectCalls += 1;
    return const Success<void>(null);
  }

  @override
  Future<Result<List<GroupMember>>> getMembers(
    String groupId, {
    int limit = 25,
    String? afterUid,
  }) async {
    memberReads += 1;
    return const Success<List<GroupMember>>(<GroupMember>[]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) =>
      super.noSuchMethod(invocation);
}
