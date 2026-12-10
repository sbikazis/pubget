import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/home/models/home_models.dart';
import 'package:pubget/features/home/providers/home_provider.dart';
import 'package:pubget/features/home/repositories/home_repository.dart';
import 'package:pubget/features/social/models/public_profile.dart';

void main() {
  test('concurrent refresh calls share one partial refresh', () async {
    // Master Spec §5.5: no full reload, no duplicate concurrent requests.
    final repository = _CountingRepository();
    final provider = HomeProvider(repository: repository, rotationSeed: 0);
    addTearDown(provider.dispose);

    provider.load('u1');
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);
    final before = repository.promotedCalls;

    final first = provider.refresh();
    final second = provider.refresh();
    expect(identical(first, second), isTrue);
    await first;

    // Only the section with content is refreshed; empty/initial sections are
    // deliberately left alone.
    expect(repository.promotedCalls - before, 1);
    expect(repository.feedCalls, 1);
  });
}

final class _CountingRepository implements HomeRepository {
  int promotedCalls = 0;
  int feedCalls = 0;

  @override
  Future<Result<List<Group>>> getCommunityActivity({
    int limit = 10,
    Group? after,
  }) async => const Success(<Group>[]);

  @override
  Future<Result<List<PublicProfile>>> getRecommendedPeople({
    required String userId,
    int limit = 10,
    PublicProfile? after,
  }) async => const Success(<PublicProfile>[]);

  @override
  Future<Result<List<Group>>> getPromotedGroups({
    int limit = 10,
    Group? after,
  }) async {
    promotedCalls += 1;
    return Success(<Group>[
      Group(
        id: 'promoted',
        name: 'Promoted',
        description: '',
        type: GroupType.public,
        animeId: null,
        founderId: 'u1',
        membersCount: 3,
        maxMembers: 100,
        joinPolicy: JoinPolicy.open,
        isSearchable: true,
        createdAt: DateTime(2026),
        chatBackgroundUrl: null,
        rules: '',
        activityScore: 12,
      ),
    ]);
  }

  @override
  Future<Result<List<Group>>> getRecommendedGroups({
    int limit = 10,
    Group? after,
  }) async => const Success(<Group>[]);

  @override
  Future<Result<List<Group>>> getRisingGroups({
    int limit = 10,
    Group? after,
  }) async => const Success(<Group>[]);

  @override
  Future<Result<DiscoveryFeed>> getHomeSections({
    String? section,
    int limit = 8,
  }) async => const Success(DiscoveryFeed());

  @override
  Future<Result<DiscoverySearchResults>> search(String query) async =>
      const Success(DiscoverySearchResults());

  @override
  Future<Result<DiscoveryFeed>> getDiscoveryFeed({
    String? section,
    String? cursor,
    int limit = 8,
  }) async {
    feedCalls += 1;
    return const Success(DiscoveryFeed());
  }
}
