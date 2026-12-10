import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/home/models/home_models.dart';
import 'package:pubget/features/home/providers/home_provider.dart';
import 'package:pubget/features/home/repositories/home_repository.dart';
import 'package:pubget/features/social/models/public_profile.dart';

void main() {
  test(
    'one Worker call fills real ranked sections and keeps empty ones honest',
    () async {
      final repository = _RankedRepository();
      final provider = HomeProvider(repository: repository, rotationSeed: 0);
      addTearDown(provider.dispose);
      provider.load('u1');

      provider.ensureLoaded(HomeSectionKind.animeOfWeek);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(repository.calls, 1);
      expect(
        provider.section(HomeSectionKind.animeOfWeek).state,
        LoadingState.loaded,
      );
      expect(provider.section(HomeSectionKind.animeOfWeek).items, hasLength(1));
      expect(
        provider.section(HomeSectionKind.popularCharacters).state,
        LoadingState.empty,
      );
      expect(
        provider.section(HomeSectionKind.popularCharacters).items,
        isEmpty,
      );

      provider.ensureLoaded(HomeSectionKind.popularCharacters);
      await Future<void>.delayed(Duration.zero);
      expect(repository.calls, 1);
    },
  );

  test(
    'a failed ranked fetch marks sections as errors without fake rows',
    () async {
      final repository = _RankedRepository(fail: true);
      final provider = HomeProvider(repository: repository, rotationSeed: 0);
      addTearDown(provider.dispose);
      provider.load('u1');

      provider.ensureLoaded(HomeSectionKind.freshestContent);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(
        provider.section(HomeSectionKind.animeOfWeek).state,
        LoadingState.error,
      );
      expect(provider.section(HomeSectionKind.freshestContent).items, isEmpty);
      expect(provider.rankedState, LoadingState.error);
    },
  );
}

final class _RankedRepository implements HomeRepository {
  _RankedRepository({this.fail = false});

  final bool fail;
  int calls = 0;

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
  }) async => const Success(<Group>[]);

  @override
  Future<Result<DiscoverySearchResults>> search(String query) async =>
      const Success(DiscoverySearchResults());

  @override
  Future<Result<DiscoveryFeed>> getDiscoveryFeed({
    String? section,
    String? cursor,
    int limit = 8,
  }) async => const Success(DiscoveryFeed());

  @override
  Future<Result<DiscoveryFeed>> getHomeSections({
    String? section,
    int limit = 8,
  }) async {
    calls += 1;
    if (fail) {
      return FailureResult(const UnknownError('backend down'));
    }
    return Success(
      DiscoveryFeed(
        sections: <String, DiscoverySectionPage>{
          'animeOfTheWeek': DiscoverySectionPage(
            items: <DiscoveryItem>[
              DiscoveryItem(
                id: 'a1',
                type: 'anime',
                targetId: 'a1',
                metadata: <String, dynamic>{
                  'title': 'Anime A',
                  'imageUrl': '',
                  'weeklyRatingCount': 3,
                },
              ),
            ],
          ),
        },
      ),
    );
  }
}
