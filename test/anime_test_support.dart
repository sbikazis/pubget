import 'dart:async';

import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/features/anime/data/anime_http_client.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/repositories/anime_repository.dart';
import 'package:pubget/features/anime/repositories/anime_library_repository.dart';

const sampleAnimeJson = '''
{
  "mal_id": 52991,
  "url": "https://myanimelist.net/anime/52991",
  "images": {
    "jpg": {
      "image_url": "https://example.test/thumb.jpg",
      "large_image_url": "https://example.test/large.jpg"
    }
  },
  "trailer": {"url": "https://youtube.test/watch?v=abc"},
  "title": "Frieren",
  "title_english": "Frieren: Beyond Journey's End",
  "title_japanese": "葬送のフリーレン",
  "title_synonyms": ["Sousou no Frieren"],
  "type": "TV",
  "source": "Manga",
  "episodes": 28,
  "status": "Finished Airing",
  "airing": false,
  "aired": {"from": "2023-09-29T00:00:00+00:00", "to": "2024-03-22T00:00:00+00:00"},
  "duration": "24 min per ep",
  "score": 9.3,
  "rank": 1,
  "popularity": 80,
  "synopsis": "An elf travels.",
  "season": "fall",
  "year": 2023,
  "broadcast": {"string": "Fridays at 23:00 (JST)"},
  "producers": [{"mal_id": 1, "name": "Aniplex"}],
  "studios": [{"mal_id": 11, "name": "Madhouse"}],
  "genres": [{"mal_id": 2, "name": "Adventure"}],
  "themes": [{"mal_id": 72, "name": "Reincarnation"}],
  "demographics": [],
  "explicit_genres": [],
  "external": [{"name": "Official Site", "url": "https://frieren.test"}]
}
''';

const samplePageJson = '''
{
  "pagination": {"last_visible_page": 2, "has_next_page": true, "current_page": 1},
  "data": [$sampleAnimeJson]
}
''';

const sampleCharactersJson = '''
{
  "data": [
    {
      "character": {
        "mal_id": 10,
        "name": "Frieren",
        "url": "https://myanimelist.net/character/10",
        "images": {"jpg": {"image_url": "https://example.test/char.jpg"}}
      },
      "role": "Main",
      "favorites": 9000,
      "voice_actors": [
        {
          "language": "Japanese",
          "person": {
            "mal_id": 44,
            "name": "Ueda, Reina",
            "images": {"jpg": {"image_url": "https://example.test/va.jpg"}}
          }
        }
      ]
    }
  ]
}
''';

Anime sampleAnime({
  String id = '52991',
  String title = 'Frieren',
  String type = 'TV',
}) => Anime(
  id: id,
  title: title,
  providerIds: <String>['jikan:$id'],
  alternativeTitles: const <String>["Frieren: Beyond Journey's End"],
  type: type,
  status: 'Finished Airing',
  score: 9.3,
  year: 2023,
  season: AnimeSeason.fall,
  images: const AnimeImages(thumbnailUrl: 'https://example.test/thumb.jpg'),
);

final class FakeAnimeHttpClient implements AnimeHttpClient {
  FakeAnimeHttpClient({Map<String, AnimeHttpResponse>? responses})
    : responses = Map<String, AnimeHttpResponse>.from(
        responses ?? const <String, AnimeHttpResponse>{},
      );

  final Map<String, AnimeHttpResponse> responses;
  final List<Uri> calls = <Uri>[];
  Object? throwError;
  int failuresBeforeSuccess = 0;
  bool alwaysThrow = false;

  @override
  Future<AnimeHttpResponse> get(
    Uri uri, {
    Duration? timeout,
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    calls.add(uri);
    if (failuresBeforeSuccess > 0) {
      failuresBeforeSuccess -= 1;
      throw throwError ?? TimeoutException('timeout');
    }
    if (alwaysThrow && throwError != null) {
      throw throwError!;
    }
    final keys = responses.keys.toList()
      ..sort((a, b) => b.length.compareTo(a.length));
    for (final key in keys) {
      if (uri.path == key ||
          uri.path.endsWith(key) ||
          uri.path.endsWith('/$key')) {
        return responses[key]!;
      }
    }
    return const AnimeHttpResponse(statusCode: 404, body: '{}');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class FakeAnimeRepository implements AnimeRepository {
  FakeAnimeRepository({
    this.page,
    this.details,
    this.characters = const <AnimeCharacter>[],
    this.genres = const <AnimeGenre>[],
    this.seasons = const <AnimeSeasonYear>[],
    this.failure,
    this.detailsFailure,
    this.charactersFailure,
    this.characterDetailsFailure,
    this.nextPageFailure,
    this.filterSearchByQuery = false,
  });

  AnimePage? page;
  Anime? details;
  List<AnimeCharacter> characters;
  List<AnimeGenre> genres;
  List<AnimeSeasonYear> seasons;
  Failure? failure;
  Failure? detailsFailure;
  Failure? charactersFailure;
  Object? charactersError;
  Failure? characterDetailsFailure;
  Object? characterDetailsError;
  String? characterDetailsReturnedId;
  Failure? nextPageFailure;
  Object? summariesError;
  bool filterSearchByQuery;
  Completer<void>? gate;
  Completer<void>? characterDetailsGate;
  int searchCalls = 0;
  String lastQuery = '';
  int detailsCalls = 0;
  int trendingCalls = 0;
  int popularCalls = 0;
  int topCalls = 0;
  int airingCalls = 0;
  int upcomingCalls = 0;
  int thisSeasonCalls = 0;
  int charactersCalls = 0;
  int characterDetailsCalls = 0;
  int genresCalls = 0;
  int genreCalls = 0;
  int seasonsCalls = 0;
  int seasonListCalls = 0;
  final List<int> requestedPages = <int>[];
  AnimeSearchFilter? lastFilter;

  Future<Result<AnimePage>> _pageResult(int pageNumber) async {
    if (gate != null) await gate!.future;
    requestedPages.add(pageNumber);
    if (pageNumber > 1 && nextPageFailure != null) {
      return FailureResult<AnimePage>(nextPageFailure!);
    }
    if (failure != null) return FailureResult<AnimePage>(failure!);
    final base = page ??
        AnimePage(
          items: <Anime>[sampleAnime()],
          page: pageNumber,
          hasNextPage: pageNumber < 2,
        );
    return Success(
      AnimePage(
        items: base.items
            .map(
              (item) => Anime(
                id: pageNumber == 1 ? item.id : '${item.id}-p$pageNumber',
                title: item.title,
                type: item.type,
                status: item.status,
                score: item.score,
                popularity: item.popularity,
                year: item.year,
                genres: item.genres,
                images: item.images,
              ),
            )
            .toList(growable: false),
        page: pageNumber,
        hasNextPage: base.hasNextPage && pageNumber < 2,
      ),
    );
  }

  @override
  Future<Result<AnimePage>> searchAnime(
    String query, {
    int page = 1,
    int limit = 20,
    AnimeSearchFilter? filter,
  }) async {
    searchCalls++;
    lastQuery = query;
    lastFilter = filter;
    final result = await _pageResult(page);
    final needle = query.trim().toLowerCase();
    if (!filterSearchByQuery || needle.isEmpty) return result;
    return result.fold(
      onSuccess: (found) {
        final items = found.items
            .where(
              (item) =>
                  item.title.toLowerCase().contains(needle) ||
                  item.alternativeTitles.any(
                    (title) => title.toLowerCase().contains(needle),
                  ),
            )
            .toList(growable: false);
        return Success(
          found.copyWith(items: items, hasNextPage: items.isNotEmpty && found.hasNextPage),
        );
      },
      onFailure: (failure) => FailureResult<AnimePage>(failure),
    );
  }

  @override
  Future<Result<Anime>> getAnimeDetails(String id) async {
    detailsCalls++;
    if (gate != null) await gate!.future;
    if (detailsFailure != null) {
      return FailureResult<Anime>(detailsFailure!);
    }
    if (id == 'missing' || id.isEmpty) {
      return const FailureResult<Anime>(
        NotFoundError(AnimeStrings.detailsMissing),
      );
    }
    return Success<Anime>(details ?? sampleAnime(id: id));
  }

  @override
  Future<Result<List<Anime>>> getAnimeSummaries(
    List<String> animeIds, {
    int chunkSize = 100,
  }) async {
    if (summariesError != null) throw summariesError!;
    return Success(animeIds.map((id) => sampleAnime(id: id)).toList());
  }

  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) async {
    trendingCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) async {
    popularCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) async {
    topCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) async {
    airingCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) async {
    upcomingCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) async {
    thisSeasonCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) async {
    charactersCalls++;
    if (charactersError != null) throw charactersError!;
    if (charactersFailure != null) {
      return FailureResult<List<AnimeCharacter>>(charactersFailure!);
    }
    return Success<List<AnimeCharacter>>(characters);
  }

  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) async {
    characterDetailsCalls++;
    if (characterDetailsGate != null) await characterDetailsGate!.future;
    if (characterDetailsError != null) throw characterDetailsError!;
    if (characterDetailsFailure != null) {
      return FailureResult<AnimeCharacter>(characterDetailsFailure!);
    }
    final match = characters.where((item) => item.id == characterId);
    final preview = match.isEmpty ? null : match.first;
    return Success<AnimeCharacter>(
      AnimeCharacter(
        id: characterDetailsReturnedId ?? characterId,
        name: preview?.name ?? 'Frieren',
        imageUrl: preview?.imageUrl,
        role: preview?.role,
        about: 'An elf mage.',
        nameKanji: 'フリーレン',
        nicknames: const <String>['Frieren'],
        favorites: 9,
        url: 'https://myanimelist.net/character/10',
        voiceActors: preview?.voiceActors ?? const <VoiceActor>[],
        animeography: const <CharacterAppearance>[
          CharacterAppearance(
            id: '52991',
            title: 'Frieren',
            role: 'Main',
          ),
        ],
      ),
    );
  }

  @override
  Future<Result<List<AnimeGenre>>> getGenres() async {
    genresCalls++;
    if (gate != null) await gate!.future;
    if (failure != null) return FailureResult<List<AnimeGenre>>(failure!);
    return Success<List<AnimeGenre>>(
      genres.isEmpty
          ? const <AnimeGenre>[AnimeGenre(id: '1', name: 'Action')]
          : genres,
    );
  }

  @override
  Future<Result<AnimePage>> getByGenre(
    String genreId, {
    int page = 1,
    int limit = 20,
  }) async {
    genreCalls++;
    return _pageResult(page);
  }

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) async {
    return _pageResult(page);
  }

  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() async {
    seasonsCalls++;
    if (gate != null) await gate!.future;
    if (failure != null) {
      return FailureResult<List<AnimeSeasonYear>>(failure!);
    }
    return Success<List<AnimeSeasonYear>>(
      seasons.isEmpty
          ? const <AnimeSeasonYear>[
              AnimeSeasonYear(
                year: 2026,
                seasons: <AnimeSeason>[
                  AnimeSeason.winter,
                  AnimeSeason.spring,
                  AnimeSeason.summer,
                  AnimeSeason.fall,
                ],
              ),
            ]
          : seasons,
    );
  }

  @override
  Future<Result<AnimePage>> getBySeason({
    required int year,
    required AnimeSeason season,
    int page = 1,
    int limit = 20,
  }) async {
    seasonListCalls++;
    return _pageResult(page);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class FakeAnimeLibraryRepository implements AnimeLibraryRepository {
  final Map<String, AnimeListEntry> entries = <String, AnimeListEntry>{};

  @override
  Future<Result<AnimeListPage>> getList({
    AnimeListStatus? status,
    String? cursor,
    int limit = 20,
  }) async {
    final items = entries.values
        .where((entry) => status == null || entry.status == status)
        .toList(growable: false);
    return Success(AnimeListPage(items: items, hasMore: false));
  }

  @override
  Future<Result<AnimeListEntry>> setEntry({
    required String animeId,
    required AnimeListStatus status,
    String title = '',
    int? rating,
    bool? favorite,
  }) async {
    final previous = entries[animeId];
    final entry = AnimeListEntry(
      animeId: animeId,
      status: status,
      title: title,
      rating: rating,
      favorite: favorite ?? previous?.favorite ?? false,
    );
    entries[animeId] = entry;
    return Success(entry);
  }

  @override
  Future<Result<AnimeListEntry?>> setFavorite({
    required String animeId,
    required bool favorite,
    String title = '',
  }) async {
    final previous = entries[animeId];
    if (!favorite && previous == null) {
      return const Success<AnimeListEntry?>(null);
    }
    final entry = AnimeListEntry(
      animeId: animeId,
      status: previous?.status ?? AnimeListStatus.wantToWatch,
      title: title.isEmpty ? previous?.title ?? '' : title,
      rating: previous?.rating,
      favorite: favorite,
    );
    entries[animeId] = entry;
    return Success<AnimeListEntry?>(entry);
  }

  @override
  Future<Result<void>> syncFavorites({
    required List<String> favoriteAnimeIds,
    Map<String, String> titles = const <String, String>{},
  }) async {
    final requested = favoriteAnimeIds.toSet();
    for (final id in entries.keys.toList(growable: false)) {
      if (!requested.contains(id) && entries[id]!.favorite) {
        final current = entries[id]!;
        entries[id] = AnimeListEntry(
          animeId: id,
          status: current.status,
          title: current.title,
          rating: current.rating,
          favorite: false,
        );
      }
    }
    for (final id in favoriteAnimeIds) {
      final result = await setFavorite(
        animeId: id,
        favorite: true,
        title: titles[id] ?? '',
      );
      if (result.failureOrNull != null) return FailureResult<void>(result.failureOrNull!);
    }
    return const Success<void>(null);
  }

  @override
  Future<Result<void>> removeEntry(String animeId) async {
    entries.remove(animeId);
    return const Success<void>(null);
  }

  @override
  Future<Result<List<CharacterFavorite>>> getCharacterFavorites() async =>
      const Success<List<CharacterFavorite>>(<CharacterFavorite>[]);

  @override
  Future<Result<List<AnimeCustomList>>> getCustomLists({String? userId}) async =>
      const Success<List<AnimeCustomList>>(<AnimeCustomList>[]);

  @override
  Future<Result<List<CustomListMembership>>> getCustomListMembership(
    String animeId,
  ) async => const Success<List<CustomListMembership>>(
    <CustomListMembership>[],
  );

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

