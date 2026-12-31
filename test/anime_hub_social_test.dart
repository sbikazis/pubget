import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/models/anime_rating_models.dart';
import 'package:pubget/features/anime/providers/anime_hub_social_provider.dart';
import 'package:pubget/features/anime/providers/anime_providers.dart';
import 'package:pubget/features/anime/repositories/anime_hub_social_repository.dart';

import 'anime_test_support.dart';

void main() {
  test('details, rankings, and profile panel load fixture ratings', () async {
    final repository = _FakeHubSocialRepository();
    final social = AnimeHubSocialProvider(repository: repository);
    addTearDown(social.dispose);

    await social.loadAnime('16498');
    expect(social.stats?.averageScore, 8.8);
    expect(social.stats?.ratingCount, 12);
    expect(social.myRating?.overall, 9.0);
    expect(social.reviews.single.comment, 'Masterpiece.');

    final saved = await social.saveRating(
      criteria: const AnimeCriteriaScores(
        story: 10,
        art: 9,
        characters: 9,
        action: 8,
        sound: 8,
        enjoyment: 10,
      ),
      title: 'Attack on Titan',
      comment: 'Even better on rewatch.',
    );
    expect(saved.isSuccess, isTrue);
    expect(social.myRating?.comment, 'Even better on rewatch.');

    await social.loadTopRated();
    expect(social.topState, LoadingState.loaded);
    expect(social.topRated.single.animeId, '16498');
    expect(social.statsFor('16498')?.hasRatings, isTrue);
    expect(
      AnimeDisplayedScore.resolve(
        malScore: 7.2,
        community: social.statsFor('16498'),
      )?.badge,
      'A',
    );
    expect(
      AnimeDisplayedScore.resolveAll(
        malScore: 7.2,
        community: social.statsFor('16498'),
      ).map((item) => item.badge).toList(),
      <String>['A', 'M'],
    );
    expect(
      AnimeDisplayedScore.resolve(malScore: 7.2, community: null)?.badge,
      'M',
    );
    expect(
      AnimeDisplayedScore.resolveAll(malScore: 7.2, community: null)
          .map((item) => item.badge)
          .toList(),
      <String>['M'],
    );
    expect(
      AnimeDisplayedScore.resolveAll(
        malScore: 7.2,
        community: const AnimeCommunityStats(animeId: 'x'),
      ).map((item) => item.badge).toList(),
      <String>['M'],
    );

    await social.loadPopularCharacters();
    expect(social.popularCharacters.single.favoritesCount, 42);

    await social.loadUser('alice');
    expect(social.userRatings.single.overall, 9.0);
    expect(social.userList.single.status, AnimeListStatus.watching);
    expect(social.userCharacters.single.characterId, 'erwin');
  });

  test('late rating completion cannot switch the social panel back to an old anime', () async {
    final repository = _FakeHubSocialRepository();
    final social = AnimeHubSocialProvider(repository: repository);
    addTearDown(social.dispose);
    await social.loadAnime('16498');

    final gate = Completer<Result<AnimeReview>>();
    repository.ratingGate = gate;
    final save = social.saveRating(
      criteria: const AnimeCriteriaScores(
        story: 8,
        art: 8,
        characters: 8,
        action: 8,
        sound: 8,
        enjoyment: 8,
      ),
      title: 'Attack on Titan',
    );
    await Future<void>.delayed(Duration.zero);

    await social.loadAnime('52991');
    gate.complete(
      const Success(
        AnimeReview(
          animeId: '16498',
          userId: 'alice',
          title: 'Attack on Titan',
          overall: 8,
        ),
      ),
    );
    await save;

    expect(social.stats?.animeId, '52991');
    expect(social.myRating?.animeId, '16498');
  });

  test('character discussion failures are retained for truthful UI feedback', () async {
    final repository = _FakeHubSocialRepository()
      ..discussionListResult = FailureResult<List<CharacterDiscussion>>(
        const NetworkError('Discussion service is unavailable.'),
      )
      ..discussionPostResult = FailureResult<CharacterDiscussion>(
        const PermissionError('You cannot post here.'),
      );
    final social = AnimeHubSocialProvider(repository: repository);
    addTearDown(social.dispose);

    await social.loadCharacterDiscussion('luffy');
    expect(social.discussionState, LoadingState.error);
    expect(
      social.discussionFailure?.message,
      'Discussion service is unavailable.',
    );

    final posted = await social.postCharacterDiscussion(
      characterId: 'luffy',
      text: 'A theory',
    );
    expect(posted.isSuccess, isFalse);
    expect(social.discussionFailure?.message, 'You cannot post here.');

    repository.discussionPostResult = const Success(
      CharacterDiscussion(
        id: 'discussion-2',
        characterId: 'luffy',
        userId: 'alice',
        username: 'Alice',
        text: 'A theory',
      ),
    );
    final retried = await social.postCharacterDiscussion(
      characterId: 'luffy',
      text: 'A theory',
    );
    expect(retried.isSuccess, isTrue);
    expect(social.discussionFailure, isNull);
  });

  test('recommendations clear on logout and ignore stale account loads', () async {
    final social = AnimeHubSocialProvider(
      repository: _FakeHubSocialRepository(),
    );
    final animeRepository = FakeAnimeRepository();
    final recommendations = AnimeRecommendationProvider(
      social: social,
      repository: animeRepository,
      userId: 'alice',
    );
    addTearDown(recommendations.dispose);
    addTearDown(social.dispose);

    await recommendations.load();
    expect(recommendations.recommendations, isNotEmpty);

    recommendations.bindUser('');
    expect(recommendations.state, LoadingState.empty);
    expect(recommendations.recommendations, isEmpty);

    final gate = Completer<void>();
    animeRepository.gate = gate;
    recommendations.bindUser('alice');
    final staleLoad = recommendations.load();
    await Future<void>.delayed(const Duration(milliseconds: 1));
    expect(animeRepository.detailsCalls, greaterThan(0));

    recommendations.bindUser('');
    gate.complete();
    await staleLoad;
    expect(recommendations.state, LoadingState.empty);
    expect(recommendations.recommendations, isEmpty);
  });

  test('thrown social reads leave retryable states and clear prior account data', () async {
    final repository = _FakeHubSocialRepository();
    final social = AnimeHubSocialProvider(repository: repository);
    addTearDown(social.dispose);

    await social.loadUser('alice');
    expect(social.userList, isNotEmpty);

    repository.throwUserReads = true;
    await social.loadUser('bob');
    expect(social.userState, LoadingState.error);
    expect(social.userList, isEmpty);
    expect(social.userRatings, isEmpty);

    repository.throwUserReads = false;
    await social.loadUser('bob');
    expect(social.userState, LoadingState.loaded);
    expect(social.userList, isNotEmpty);

    repository.throwAnimeReads = true;
    await social.loadAnime('16498');
    expect(social.animeState, LoadingState.error);
    expect(social.animeFailure, isNotNull);

    repository.throwAnimeReads = false;
    await social.loadAnime('16498');
    expect(social.animeState, LoadingState.loaded);
  });

  test('late rating completion cannot cross an authentication switch', () async {
    final repository = _FakeHubSocialRepository();
    final social = AnimeHubSocialProvider(repository: repository);
    addTearDown(social.dispose);
    social.bindUser('alice');
    await social.loadAnime('16498');

    final gate = Completer<Result<AnimeReview>>();
    repository.ratingGate = gate;
    final save = social.saveRating(
      criteria: const AnimeCriteriaScores(
        story: 8,
        art: 8,
        characters: 8,
        action: 8,
        sound: 8,
        enjoyment: 8,
      ),
      title: 'Attack on Titan',
    );
    await Future<void>.delayed(Duration.zero);

    social.bindUser('bob');
    gate.complete(
      const Success(
        AnimeReview(
          animeId: '16498',
          userId: 'alice',
          title: 'Attack on Titan',
          overall: 8,
        ),
      ),
    );
    await save;

    expect(social.myRating, isNull);
    expect(social.saving, isFalse);
  });

  test('partial user library failures remain isolated to their own tab', () async {
    final repository = _FakeHubSocialRepository()..failUserList = true;
    final social = AnimeHubSocialProvider(repository: repository);
    addTearDown(social.dispose);

    await social.loadUser('alice');

    expect(social.userState, LoadingState.loaded);
    expect(social.userListState, LoadingState.offline);
    expect(social.userListFailure, isNotNull);
    expect(social.userRatingsState, LoadingState.loaded);
    expect(social.userCharactersState, LoadingState.loaded);
  });

  test('unweighted mean of the six default criteria', () {
    const scores = AnimeCriteriaScores(
      story: 8,
      art: 9,
      characters: 10,
      action: 7,
      sound: 8,
      enjoyment: 9,
    );
    expect(scores.overall, closeTo(8.5, 0.0001));
    expect(scores.toMap().keys, hasLength(6));
  });
}

final class _FakeHubSocialRepository implements AnimeHubSocialRepository {
  bool throwUserReads = false;
  bool throwAnimeReads = false;
  bool failUserList = false;
  Completer<Result<AnimeReview>>? ratingGate;
  Result<List<CharacterDiscussion>> discussionListResult =
      const Success<List<CharacterDiscussion>>(<CharacterDiscussion>[]);
  Result<CharacterDiscussion> discussionPostResult = const Success(
    CharacterDiscussion(
      id: 'discussion-1',
      characterId: 'luffy',
      userId: 'alice',
      username: 'Alice',
      text: 'A theory',
    ),
  );
  Result<void> discussionDeleteResult = const Success<void>(null);

  AnimeReview mine = const AnimeReview(
    animeId: '16498',
    userId: 'alice',
    username: 'Alice',
    title: 'Attack on Titan',
    overall: 9.0,
    comment: 'Masterpiece.',
    criteria: AnimeCriteriaScores(
      story: 9,
      art: 9,
      characters: 10,
      action: 8,
      sound: 8,
      enjoyment: 10,
    ),
  );

  @override
  Future<Result<AnimeCommunityStats?>> getAnimeStats(String animeId) async {
    if (throwAnimeReads) throw StateError('anime social read failed');
    return
      Success(
        AnimeCommunityStats(
          animeId: animeId,
          title: 'Attack on Titan',
          averageScore: 8.8,
          ratingCount: 12,
        ),
      );
  }

  @override
  Future<Result<AnimeReview?>> getMyRating(String animeId) async {
    if (throwAnimeReads) throw StateError('anime social read failed');
    return
      Success(mine);
  }

  @override
  Future<Result<List<AnimeReview>>> listReviews(
    String animeId, {
    int limit = 30,
  }) async {
    if (throwAnimeReads) throw StateError('anime social read failed');
    return Success(<AnimeReview>[mine]);
  }

  @override
  Future<Result<AnimeReview>> upsertRating({
    required String animeId,
    required AnimeCriteriaScores criteria,
    String title = '',
    String? imageUrl,
    String comment = '',
  }) async {
    mine = AnimeReview(
      animeId: animeId,
      userId: 'alice',
      username: 'Alice',
      title: title,
      imageUrl: imageUrl,
      criteria: criteria,
      overall: (criteria.overall * 10).round() / 10,
      comment: comment,
    );
    final gate = ratingGate;
    if (gate != null) return gate.future;
    return Success(mine);
  }

  @override
  Future<Result<void>> deleteRating(String animeId) async =>
      const Success<void>(null);

  @override
  Future<Result<void>> reportReview({
    required String animeId,
    required String targetUserId,
    required String reason,
    String details = '',
  }) async => const Success<void>(null);

  @override
  Future<Result<List<AnimeCommunityStats>>> listTopRated({int limit = 40}) async =>
      const Success(<AnimeCommunityStats>[
        AnimeCommunityStats(
          animeId: '16498',
          title: 'Attack on Titan',
          averageScore: 8.8,
          ratingCount: 12,
        ),
      ]);

  @override
  Future<Result<List<CharacterCommunityStats>>> listPopularCharacters({
    int limit = 40,
  }) async =>
      const Success(<CharacterCommunityStats>[
        CharacterCommunityStats(
          characterId: 'erwin',
          name: 'Erwin Smith',
          favoritesCount: 42,
        ),
      ]);

  @override
  Future<Result<CharacterCommunityStats?>> getCharacterStats(
    String characterId,
  ) async =>
      Success(
        CharacterCommunityStats(
          characterId: characterId,
          name: 'Erwin Smith',
          favoritesCount: 42,
        ),
      );

  @override
  Future<Result<List<AnimeReview>>> listUserRatings(String userId) async {
    if (throwUserReads) throw StateError('user social read failed');
    return
      Success(<AnimeReview>[mine]);
  }

  @override
  Future<Result<List<AnimeListEntry>>> listUserAnimeList(String userId) async {
    if (throwUserReads) throw StateError('user social read failed');
    if (failUserList) {
      return const FailureResult<List<AnimeListEntry>>(
        NetworkError('The public anime list is unavailable.'),
      );
    }
    return
      const Success(<AnimeListEntry>[
        AnimeListEntry(
          animeId: '16498',
          status: AnimeListStatus.watching,
          title: 'Attack on Titan',
        ),
      ]);
  }

  @override
  Future<Result<List<CharacterFavorite>>> listUserCharacterFavorites(
    String userId,
  ) async {
    if (throwUserReads) throw StateError('user social read failed');
    return
      const Success(<CharacterFavorite>[
        CharacterFavorite(characterId: 'erwin', name: 'Erwin Smith'),
      ]);
  }

  @override
  Future<Result<List<AnimeCustomList>>> listUserCustomAnimeLists(
    String userId,
  ) async {
    if (throwUserReads) throw StateError('user social read failed');
    return const Success<List<AnimeCustomList>>(<AnimeCustomList>[]);
  }

  @override
  Future<Result<List<CharacterDiscussion>>> listCharacterDiscussions(
    String characterId, {
    int limit = 30,
  }) async => discussionListResult;

  @override
  Future<Result<CharacterDiscussion>> postCharacterDiscussion({
    required String characterId,
    required String text,
  }) async => discussionPostResult;

  @override
  Future<Result<void>> deleteCharacterDiscussion({
    required String characterId,
    required String postId,
  }) async => discussionDeleteResult;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
