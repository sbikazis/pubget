import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/home/models/home_models.dart';
import 'package:pubget/features/home/providers/home_provider.dart';
import 'package:pubget/features/home/repositories/home_repository.dart';
import 'package:pubget/features/social/models/public_profile.dart';

void main() {
  test('displayOrder pins promoted groups and sinks empty sections', () async {
    // Master Spec §5.2.1: promoted groups are always first, even when empty.
    final provider = HomeProvider(repository: _OrderRepository());
    addTearDown(provider.dispose);
    provider.load('u1');
    for (final kind in provider.sectionOrder) {
      provider.ensureLoaded(kind);
    }
    await Future<void>.delayed(Duration.zero);
    await Future<void>.delayed(Duration.zero);

    expect(provider.section(HomeSectionKind.risingGroups).hasContent, isTrue);
    expect(
      provider.section(HomeSectionKind.promotedGroups).state,
      LoadingState.empty,
    );
    expect(provider.displayOrder.first, HomeSectionKind.promotedGroups);
    expect(
      provider.displayOrder.indexOf(HomeSectionKind.risingGroups),
      lessThan(
        provider.displayOrder.indexOf(HomeSectionKind.recommendedGroups),
      ),
    );
  });

  test('a thrown section repository error becomes a visible retryable error', () async {
    final repository = _OrderRepository()..throwOnRising = true;
    final provider = HomeProvider(repository: repository, rotationSeed: 1);
    addTearDown(provider.dispose);

    provider.load('u1');
    provider.ensureLoaded(HomeSectionKind.risingGroups);
    await Future<void>.delayed(Duration.zero);

    expect(provider.section(HomeSectionKind.risingGroups).state, LoadingState.error);
    expect(
      provider.section(HomeSectionKind.risingGroups).failure,
      isNotNull,
    );
  });

  test('a thrown discovery prefetch does not escape as an unhandled error', () async {
    final repository = _OrderRepository()..throwOnDiscoveryFeed = true;
    final provider = HomeProvider(repository: repository, rotationSeed: 1);
    addTearDown(provider.dispose);

    provider.load('u1');
    await Future<void>.delayed(Duration.zero);

    // The promoted section remains independently loadable after prefetch fails.
    await Future<void>.delayed(Duration.zero);
    expect(provider.section(HomeSectionKind.promotedGroups).state, LoadingState.empty);
  });

  test('displayOrder rotates remaining sections between visits', () {
    // Master Spec §5.2.3: the order after the pinned sections changes by visit.
    final first = HomeProvider(repository: _OrderRepository(), rotationSeed: 1);
    final next = HomeProvider(repository: _OrderRepository(), rotationSeed: 2);
    addTearDown(first.dispose);
    addTearDown(next.dispose);

    expect(first.displayOrder.first, HomeSectionKind.promotedGroups);
    expect(next.displayOrder.first, HomeSectionKind.promotedGroups);
    expect(
      first.displayOrder.skip(1).toList(),
      isNot(next.displayOrder.skip(1).toList()),
    );
  });
}

final class _OrderRepository implements HomeRepository {
  bool throwOnRising = false;
  bool throwOnDiscoveryFeed = false;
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
  }) async => const Success(<Group>[]);

  @override
  Future<Result<List<Group>>> getRecommendedGroups({
    int limit = 10,
    Group? after,
  }) async => const Success(<Group>[]);

  @override
  Future<Result<List<Group>>> getRisingGroups({
    int limit = 10,
    Group? after,
  }) async {
    if (throwOnRising) throw StateError('rising query failed');
    return Success(<Group>[_group('rising')]);
  }

  @override
  Future<Result<DiscoveryFeed>> getHomeSections({
    String? section,
    int limit = 8,
  }) async {
    if (throwOnDiscoveryFeed) throw StateError('discovery prefetch failed');
    return const Success(DiscoveryFeed());
  }

  @override
  Future<Result<DiscoverySearchResults>> search(String query) async =>
      const Success(DiscoverySearchResults());

  @override
  Future<Result<DiscoveryFeed>> getDiscoveryFeed({
    String? section,
    String? cursor,
    int limit = 8,
  }) async {
    if (throwOnDiscoveryFeed) throw StateError('discovery prefetch failed');
    return const Success(DiscoveryFeed());
  }
}

Group _group(String id) => Group(
  id: id,
  name: 'Rising',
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
);
