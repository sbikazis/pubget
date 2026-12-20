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
