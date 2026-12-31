import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/repositories/anime_repository.dart';
import 'package:pubget/features/anime/repositories/provider_chain_anime_repository.dart';

import 'anime_test_support.dart';

void main() {
  final page = AnimePage(
    items: <Anime>[const Anime(id: '1', title: 'A')],
  );

  test('uses the primary provider on success', () async {
    final primary = FakeAnimeRepository(page: page);
    final secondary = FakeAnimeRepository(page: AnimePage.empty);
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );
    final result = await chain.getPopular();
    expect(result, isA<Success<dynamic>>());
    expect(chain.status.value, AnimeProviderStatus.primary);
  });

  test('an injected status notifier is shared with the UI layer', () async {
    final shared = ValueNotifier(AnimeProviderStatus.primary);
    addTearDown(shared.dispose);
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[
        FakeAnimeRepository(failure: const TimeoutError()),
        FakeAnimeRepository(page: page),
      ],
      status: shared,
    );
    await chain.getPopular();
    expect(shared.value, AnimeProviderStatus.secondary);
    expect(chain.status, same(shared));
  });

  test('falls back to the secondary provider on a transient failure', () async {
    final primary = FakeAnimeRepository(failure: const TimeoutError());
    final secondary = FakeAnimeRepository(page: page);
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );
    final result = await chain.getTop();
    expect(result, isA<Success<dynamic>>());
    expect((result as Success).value.items.first.id, '1');
    expect(chain.status.value, AnimeProviderStatus.secondary);
    expect(chain.lastFailure, isA<TimeoutError>());
  });

  test(
    'does not contact the secondary provider on a permanent failure',
    () async {
      final primary = FakeAnimeRepository(
        detailsFailure: const NotFoundError(),
      );
      final secondary = FakeAnimeRepository(
        details: const Anime(id: '9', title: 'B'),
      );
      final chain = ProviderChainAnimeRepository(
        providers: <AnimeRepository>[primary, secondary],
      );
      final result = await chain.getAnimeDetails('404-anime');
      expect(result, isA<FailureResult<dynamic>>());
      expect((result as FailureResult).failure, isA<NotFoundError>());
      expect(chain.status.value, AnimeProviderStatus.unavailable);
      expect(secondary.detailsCalls, 0);
    },
  );

  test('anime details fall back to AniList for a native-only canonical ID', () async {
    final primary = FakeAnimeRepository(detailsFailure: const NotFoundError());
    final secondary = FakeAnimeRepository(
      details: const Anime(id: 'anilist:42', title: 'Native-only anime'),
    );
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );

    final result = await chain.getAnimeDetails('anilist:42');

    expect(result.valueOrNull?.id, 'anilist:42');
    expect(secondary.detailsCalls, 1);
    expect(chain.status.value, AnimeProviderStatus.secondary);
  });

  test('character details fall back when provider IDs are not shared', () async {
    final primary = FakeAnimeRepository(
      characterDetailsFailure: const NotFoundError(),
    );
    final secondary = FakeAnimeRepository();
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );

    final result = await chain.getCharacterDetails('anilist-native-id');

    expect(result, isA<Success<dynamic>>());
    expect(primary.characterDetailsCalls, 1);
    expect(secondary.characterDetailsCalls, 1);
    expect(chain.status.value, AnimeProviderStatus.secondary);
  });

  test('reports unavailable when every provider fails', () async {
    final primary = FakeAnimeRepository(failure: const TimeoutError());
    final secondary = FakeAnimeRepository(failure: const UnavailableError());
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );

    final result = await chain.getPopular();

    expect(result, isA<FailureResult<dynamic>>());
    expect((result as FailureResult).failure, isA<UnavailableError>());
    expect(chain.status.value, AnimeProviderStatus.unavailable);
    expect(chain.lastFailure, isA<UnavailableError>());
  });

  test('uses the last thrown provider failure instead of an older result', () async {
    final primary = FakeAnimeRepository(failure: const TimeoutError());
    final secondary = _ThrowingRepository();
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );

    final result = await chain.getPopular();

    expect(result, isA<FailureResult<dynamic>>());
    expect((result as FailureResult).failure, isA<UnknownError>());
    expect(chain.lastFailure, isA<UnknownError>());
    expect(chain.status.value, AnimeProviderStatus.unavailable);
  });

  test('recovers to primary once it starts succeeding again', () async {
    var calls = 0;
    final primary = _FlakyRepository(() {
      calls += 1;
      return calls == 1
          ? const FailureResult<AnimePage>(UnavailableError())
          : Success(page);
    });
    final secondary = FakeAnimeRepository(failure: const UnavailableError());
    final chain = ProviderChainAnimeRepository(
      providers: <AnimeRepository>[primary, secondary],
    );
    final first = await chain.getPopular();
    expect(first, isA<FailureResult<dynamic>>());
    expect(chain.status.value, AnimeProviderStatus.unavailable);
    expect(chain.lastFailure, isA<UnavailableError>());
    final second = await chain.getPopular();
    expect(second, isA<Success<dynamic>>());
    expect(chain.status.value, AnimeProviderStatus.primary);
  });
}

final class _ThrowingRepository implements AnimeRepository {
  Never _throw() => throw StateError('secondary provider failed');

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) async =>
      _throw();

  Never _missing() => throw UnimplementedError();

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<AnimePage>> searchAnime(String query, {int page = 1, int limit = 20, AnimeSearchFilter? filter}) => _missing();
  @override
  Future<Result<Anime>> getAnimeDetails(String id) => _missing();
  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<List<Anime>>> getAnimeSummaries(List<String> ids, {int chunkSize = 100}) => _missing();
  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) => _missing();
  @override
  Future<Result<List<AnimeStaff>>> getStaff(String animeId) => _missing();
  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) => _missing();
  @override
  Future<Result<List<AnimeGenre>>> getGenres() => _missing();
  @override
  Future<Result<AnimePage>> getByGenre(String genreId, {int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<List<AnimeStudio>>> getStudios({int limit = 25}) => _missing();
  @override
  Future<Result<AnimePage>> getByStudio(String studioId, {int page = 1, int limit = 20}) => _missing();
  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() => _missing();
  @override
  Future<Result<AnimePage>> getBySeason({required int year, required AnimeSeason season, int page = 1, int limit = 20}) => _missing();
}

final class _FlakyRepository implements AnimeRepository {
  _FlakyRepository(this._handler);

  final Result<AnimePage> Function() _handler;

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) =>
      Future.value(_handler());

  Never _missing() => throw UnimplementedError();

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) =>
      _missing();

  @override
  Future<Result<AnimePage>> searchAnime(
    String query, {
    int page = 1,
    int limit = 20,
    AnimeSearchFilter? filter,
  }) => _missing();

  @override
  Future<Result<Anime>> getAnimeDetails(String id) => _missing();

  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) =>
      _missing();

  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) =>
      _missing();

  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) =>
      _missing();

  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) =>
      _missing();

  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) =>
      _missing();

  @override
  Future<Result<List<Anime>>> getAnimeSummaries(
    List<String> ids, {
    int chunkSize = 100,
  }) => _missing();

  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) =>
      _missing();

  @override
  Future<Result<List<AnimeStaff>>> getStaff(String animeId) => _missing();

  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) =>
      _missing();

  @override
  Future<Result<List<AnimeGenre>>> getGenres() => _missing();

  @override
  Future<Result<AnimePage>> getByGenre(
    String genreId, {
    int page = 1,
    int limit = 20,
  }) => _missing();

  @override
  Future<Result<List<AnimeStudio>>> getStudios({int limit = 25}) => _missing();

  @override
  Future<Result<AnimePage>> getByStudio(
    String studioId, {
    int page = 1,
    int limit = 20,
  }) => _missing();

  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() => _missing();

  @override
  Future<Result<AnimePage>> getBySeason({
    required int year,
    required AnimeSeason season,
    int page = 1,
    int limit = 20,
  }) => _missing();
}
