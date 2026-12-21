import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/models/anime_rating_models.dart';
import 'package:pubget/features/anime/providers/anime_hub_social_provider.dart';
import 'package:pubget/features/anime/providers/anime_recommendation_provider.dart';
import 'package:pubget/features/anime/repositories/anime_hub_social_repository.dart';

import 'anime_test_support.dart';

final class _EmptyAnimeSocialRepository extends Fake
    implements AnimeHubSocialRepository {
  @override
  Future<Result<List<AnimeReview>>> listUserRatings(String userId) async =>
      const Success<List<AnimeReview>>(<AnimeReview>[]);

  @override
  Future<Result<List<AnimeListEntry>>> listUserAnimeList(String userId) async =>
      const Success<List<AnimeListEntry>>(<AnimeListEntry>[]);

  @override
  Future<Result<List<AnimeCustomList>>> listUserCustomAnimeLists(
    String userId,
  ) async => const Success<List<AnimeCustomList>>(<AnimeCustomList>[]);

  @override
  Future<Result<List<CharacterFavorite>>> listUserCharacterFavorites(
    String userId,
  ) async => const Success<List<CharacterFavorite>>(<CharacterFavorite>[]);
}

void main() {
  test('profile favorites are account-scoped and excluded from suggestions', () async {
    final social = AnimeHubSocialProvider(
      repository: _EmptyAnimeSocialRepository(),
    );
    final repository = FakeAnimeRepository();
    final provider = AnimeRecommendationProvider(
      social: social,
      repository: repository,
      userId: 'member-a',
      loadSignals: (userId) async {
        expect(userId, 'member-a');
        return const AnimeRecommendationSignals(
          profileFavoriteAnimeIds: <String>['52991'],
        );
      },
    );
    addTearDown(provider.dispose);
    addTearDown(social.dispose);

    await provider.load();

    expect(provider.recommendations, isEmpty);
  });

  test('stale recommendation signals cannot replace a newer account', () async {
    final firstAccountSignals = Completer<AnimeRecommendationSignals>();
    final social = AnimeHubSocialProvider(
      repository: _EmptyAnimeSocialRepository(),
    );
    final provider = AnimeRecommendationProvider(
      social: social,
      repository: FakeAnimeRepository(),
      userId: 'member-a',
      loadSignals: (userId) {
        if (userId == 'member-a') return firstAccountSignals.future;
        return Future<AnimeRecommendationSignals>.value(
          const AnimeRecommendationSignals(),
        );
      },
    );
    addTearDown(provider.dispose);
    addTearDown(social.dispose);

    final firstLoad = provider.load();
    await Future<void>.delayed(Duration.zero);
    provider.bindUser('member-b');
    await Future<void>.delayed(Duration.zero);
    firstAccountSignals.complete(
      const AnimeRecommendationSignals(
        profileFavoriteAnimeIds: <String>['52991'],
      ),
    );
    await firstLoad;
    await Future<void>.delayed(Duration.zero);

    expect(provider.userId, 'member-b');
    expect(provider.recommendations, isNotEmpty);
    expect(provider.recommendations.first.anime.id, '52991');
  });
}
