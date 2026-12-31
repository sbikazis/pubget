import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../data/anime_http_client.dart';
import '../data/jikan_mapper.dart';
import '../models/anime_models.dart';
import 'anime_repository.dart';

final class JikanAnimeRepository implements AnimeRepository {
  JikanAnimeRepository({required AnimeHttpClient http, Uri? baseUri})
    : _http = http,
      _baseUri = baseUri ?? Uri.parse('https://api.jikan.moe/v4');

  final AnimeHttpClient _http;
  final Uri _baseUri;

  @override
  Future<Result<AnimePage>> searchAnime(
    String query, {
    int page = 1,
    int limit = 20,
    AnimeSearchFilter? filter,
  }) {
    final resolved = (filter ?? const AnimeSearchFilter()).copyWith(
      text: query,
    );
    if (!resolved.hasConstraints) {
      return Future<Result<AnimePage>>.value(const Success(AnimePage.empty));
    }
    final text = resolved.text.trim();
    if (text.isEmpty && resolved.year != null && resolved.season != null) {
      return _page(
        _uri('seasons/${resolved.year}/${resolved.season!.apiValue}', {
          'page': '$page',
          'limit': '${_limit(limit)}',
          'sfw': 'true',
          if (resolved.type != null) 'filter': resolved.type!.name,
        }),
        page: page,
        priority: AnimeRequestPriority.interactive,
        filter: resolved,
      );
    }
    return _page(
      _uri('anime', _searchQuery(resolved, page, limit)),
      page: page,
      priority: AnimeRequestPriority.interactive,
      filter: resolved,
    );
  }

  @override
  Future<Result<Anime>> getAnimeDetails(String id) async {
    final normalized = id.trim();
    if (normalized.isEmpty) {
      return const FailureResult(ValidationError('Anime id is required.'));
    }
    return _object(
      _uri('anime/${Uri.encodeComponent(normalized)}/full'),
      mapJikanAnime,
      const NotFoundError('This anime could not be found.'),
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<List<Anime>>> getAnimeSummaries(
    List<String> ids, {
    int chunkSize = 100,
  }) async {
    final cleaned = <String>[
      for (final id in ids)
        if (id.trim().isNotEmpty) id.trim(),
    ];
    if (cleaned.isEmpty) return const Success(<Anime>[]);
    if (cleaned.any((id) => id.startsWith('anilist:'))) {
      // Jikan only understands MAL ids. Let the provider chain send batches
      // containing explicitly namespaced AniList IDs to the backup provider.
      return const FailureResult(
        UnavailableError('This summary batch requires the AniList provider.'),
      );
    }
    if (cleaned.any((id) {
      final value = int.tryParse(id);
      return value == null || value <= 0;
    })) {
      return const FailureResult(
        ValidationError('Anime summary IDs must be positive MAL IDs.'),
      );
    }
    final unique = cleaned.toSet();
    final size = chunkSize.clamp(1, 100);
    final collected = <Anime>[];
    var failure = <Failure>[];
    for (var index = 0; index < unique.length; index += size) {
      final chunk = unique.toList().sublist(
        index,
        (index + size).clamp(0, unique.length),
      );
      final result = await _list<Anime>(
        _uri('anime/ids', <String, String>{'ids': chunk.join(',')}),
        mapJikanAnimeList,
        priority: AnimeRequestPriority.catalog,
      );
      result.fold(onSuccess: collected.addAll, onFailure: failure.add);
    }
    if (collected.isEmpty && failure.isNotEmpty) {
      return FailureResult<List<Anime>>(failure.first);
    }
    return Success<List<Anime>>(collected);
  }

  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) =>
      _page(
        _uri('top/anime', <String, String>{
          'filter': 'favorite',
          'page': '$page',
          'limit': '${_limit(limit)}',
        }),
        page: page,
      );

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) => _page(
    _uri('top/anime', <String, String>{
      'filter': 'bypopularity',
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) => _page(
    _uri('top/anime', <String, String>{
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) => _page(
    _uri('top/anime', <String, String>{
      'filter': 'airing',
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) =>
      _page(
        _uri('seasons/upcoming', <String, String>{
          'page': '$page',
          'limit': '${_limit(limit)}',
        }),
        page: page,
      );

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) => _page(
    _uri('anime', <String, String>{
      'sfw': 'true',
      'status': 'airing',
      'order_by': 'start_date',
      'sort': 'desc',
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) =>
      _page(
        _uri('seasons/now', <String, String>{
          'page': '$page',
          'limit': '${_limit(limit)}',
        }),
        page: page,
      );

  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) {
    final normalized = animeId.trim();
    if (normalized.isEmpty) {
      return Future<Result<List<AnimeCharacter>>>.value(
        const FailureResult(ValidationError('Anime id is required.')),
      );
    }
    return _list(
      _uri('anime/${Uri.encodeComponent(normalized)}/characters'),
      mapJikanCharacters,
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) {
    final normalized = characterId.trim();
    if (normalized.isEmpty) {
      return Future<Result<AnimeCharacter>>.value(
        const FailureResult(ValidationError('Character id is required.')),
      );
    }
    return _object(
      _uri('characters/${Uri.encodeComponent(normalized)}/full'),
      mapJikanCharacterFull,
      const NotFoundError('This character could not be found.'),
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<List<AnimeStaff>>> getStaff(String animeId) {
    final normalized = animeId.trim();
    if (normalized.isEmpty) {
      return Future<Result<List<AnimeStaff>>>.value(
        const FailureResult(ValidationError('Anime id is required.')),
      );
    }
    return _list(
      _uri('anime/${Uri.encodeComponent(normalized)}/staff'),
      mapJikanStaff,
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<List<AnimeGenre>>> getGenres() async {
    final genres = await _list(
      _uri('genres/anime', const <String, String>{'filter': 'genres'}),
      (raw) => mapJikanGenres(raw, kind: AnimeTagKind.genre),
    );
    return genres;
  }

  @override
  Future<Result<AnimePage>> getByGenre(
    String genreId, {
    int page = 1,
    int limit = 20,
  }) {
    final normalized = genreId.trim();
    if (normalized.isEmpty) {
      return Future<Result<AnimePage>>.value(
        const FailureResult(ValidationError('Genre id is required.')),
      );
    }
    return _page(
      _uri('anime', <String, String>{
        'genres': normalized,
        'page': '$page',
        'limit': '${_limit(limit)}',
        'order_by': 'members',
        'sort': 'desc',
        'sfw': 'true',
      }),
      page: page,
    );
  }

  @override
  Future<Result<List<AnimeStudio>>> getStudios({int limit = 25}) {
    return _list(
      _uri('producers', <String, String>{
        'page': '1',
        'limit': '${_limit(limit)}',
        'order_by': 'count',
        'sort': 'desc',
      }),
      mapJikanStudios,
    );
  }

  @override
  Future<Result<AnimePage>> getByStudio(
    String studioId, {
    int page = 1,
    int limit = 20,
  }) {
    final normalized = studioId.trim();
    if (normalized.isEmpty) {
      return Future<Result<AnimePage>>.value(
        const FailureResult(ValidationError('Studio id is required.')),
      );
    }
    return _page(
      _uri('anime', <String, String>{
        'producers': normalized,
        'page': '$page',
        'limit': '${_limit(limit)}',
        'order_by': 'members',
        'sort': 'desc',
        'sfw': 'true',
      }),
      page: page,
    );
  }

  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() {
    return _list(_uri('seasons'), mapJikanSeasons);
  }

  @override
  Future<Result<AnimePage>> getBySeason({
    required int year,
    required AnimeSeason season,
    int page = 1,
    int limit = 20,
  }) {
    if (year < 1917) {
      return Future<Result<AnimePage>>.value(
        const FailureResult(ValidationError('Season year is not valid.')),
      );
    }
    return _page(
      _uri('seasons/$year/${season.apiValue}', <String, String>{
        'page': '$page',
        'limit': '${_limit(limit)}',
        'sfw': 'true',
      }),
      page: page,
    );
  }

  Map<String, String> _searchQuery(
    AnimeSearchFilter filter,
    int page,
    int limit,
  ) {
    final query = <String, String>{
      'page': '$page',
      'limit': '${_limit(limit)}',
      'sfw': 'true',
      'order_by': switch (filter.sort) {
        AnimeSearchSort.members => 'members',
        AnimeSearchSort.title => 'title',
        AnimeSearchSort.newest => 'start_date',
        AnimeSearchSort.favorites => 'favorites',
      },
      'sort': filter.sort == AnimeSearchSort.title ? 'asc' : 'desc',
    };
    final text = filter.text.trim();
    if (text.isNotEmpty) query['q'] = text;
    final genreId = filter.genreId?.trim();
    if (genreId != null && genreId.isNotEmpty) query['genres'] = genreId;
    final studioId = filter.studioId?.trim();
    if (studioId != null && studioId.isNotEmpty) {
      query['producers'] = studioId;
    }
    if (filter.type != null) query['type'] = filter.type!.name;
    final status = filter.airing;
    if (status != null) {
      query['status'] = switch (status) {
        AnimeAiringFilter.airing => 'airing',
        AnimeAiringFilter.finished => 'complete',
        AnimeAiringFilter.upcoming => 'upcoming',
      };
    }
    final age = filter.ageRating;
    if (age != null) {
      query['rated'] = switch (age) {
        AnimeAgeFilter.allAges => 'g',
        AnimeAgeFilter.teens => 'pg13',
        AnimeAgeFilter.adult => 'r17',
      };
    }
    final minScore = filter.minScore;
    if (minScore != null) query['min_score'] = _scoreParam(minScore);
    final maxScore = filter.maxScore;
    if (maxScore != null) query['max_score'] = _scoreParam(maxScore);
    return query;
  }

  // Jikan expects the 0–10 score with a trailing `.0` trimmed for whole
  // numbers (`7`, `7.5`), matching the form the filter sheet produces.
  static String _scoreParam(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);

  Uri _uri(
    String path, [
    Map<String, String> query = const <String, String>{},
  ]) {
    return _baseUri.replace(
      path:
          '${_baseUri.path.endsWith('/') ? _baseUri.path : '${_baseUri.path}/'}$path',
      queryParameters: query.isEmpty ? null : query,
    );
  }

  int _limit(int limit) => limit.clamp(1, 25);

  Future<Result<AnimePage>> _page(
    Uri uri, {
    required int page,
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
    AnimeSearchFilter? filter,
  }) async {
    final payload = await _get(uri, priority: priority);
    return payload.fold(
      onSuccess: (body) {
        try {
          final rawItems = body['data'];
          if (rawItems is! List) {
            return const FailureResult<AnimePage>(
              MalformedDataError('Jikan returned an invalid anime page.'),
            );
          }
          final items = mapJikanAnimeList(rawItems);
          if (rawItems.isNotEmpty && items.isEmpty) {
            return const FailureResult<AnimePage>(
              MalformedDataError('Jikan returned no valid anime records.'),
            );
          }
          final pagination = mapJikanPagination(body['pagination']);
          final pageResult = AnimePage(
            items: items,
            page: pagination.page == 0 ? page : pagination.page,
            hasNextPage: pagination.hasNextPage,
          );
          return Success(
            filter == null ? pageResult : filter.constrain(pageResult),
          );
        } on Object catch (error) {
          return animeHttpFailure<AnimePage>(error);
        }
      },
      onFailure: FailureResult<AnimePage>.new,
    );
  }

  Future<Result<T>> _object<T>(
    Uri uri,
    T? Function(Object? raw) map,
    Failure missing, {
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    final payload = await _get(uri, priority: priority);
    return payload.fold(
      onSuccess: (body) {
        try {
          final raw = body['data'];
          final value = map(raw);
          if (value == null) {
            if (raw == null) return FailureResult<T>(missing);
            return const FailureResult<T>(
              MalformedDataError('Jikan returned an invalid detail record.'),
            );
          }
          return Success<T>(value);
        } on Object catch (error) {
          return animeHttpFailure<T>(error);
        }
      },
      onFailure: FailureResult<T>.new,
    );
  }

  Future<Result<List<T>>> _list<T>(
    Uri uri,
    List<T> Function(Object? raw) map, {
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    final payload = await _get(uri, priority: priority);
    return payload.fold(
      onSuccess: (body) {
        try {
          final rawItems = body['data'];
          if (rawItems is! List) {
            return const FailureResult<List<T>>(
              MalformedDataError('Jikan returned an invalid list payload.'),
            );
          }
          final items = map(rawItems);
          if (rawItems.isNotEmpty && items.isEmpty) {
            return const FailureResult<List<T>>(
              MalformedDataError('Jikan returned no valid records.'),
            );
          }
          return Success<List<T>>(items);
        } on Object catch (error) {
          return animeHttpFailure<List<T>>(error);
        }
      },
      onFailure: FailureResult<List<T>>.new,
    );
  }

  Future<Result<Map<String, dynamic>>> _get(
    Uri uri, {
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    try {
      final response = await _http.get(uri, priority: priority);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return animeHttpFailure<Map<String, dynamic>>(
          'http ${response.statusCode}',
          statusCode: response.statusCode,
          retryAfter: response.retryAfter,
        );
      }
      try {
        return Success(decodeAnimeJsonObject(response.body));
      } on Object catch (error) {
        return animeHttpFailure<Map<String, dynamic>>(error);
      }
    } on Object catch (error) {
      return animeHttpFailure<Map<String, dynamic>>(error);
    }
  }
}
).hasMatch(id))) {
      // Jikan only understands MAL ids. Let the provider chain send mixed
      // canonical ID batches to AniList rather than passing invalid strings.
      return const FailureResult(
        UnavailableError('This summary batch requires the AniList provider.'),
      );
    }
    final unique = cleaned.toSet();
    final size = chunkSize.clamp(1, 100);
    final collected = <Anime>[];
    var failure = <Failure>[];
    for (var index = 0; index < unique.length; index += size) {
      final chunk = unique.toList().sublist(
        index,
        (index + size).clamp(0, unique.length),
      );
      final result = await _list<Anime>(
        _uri('anime/ids', <String, String>{'ids': chunk.join(',')}),
        mapJikanAnimeList,
        priority: AnimeRequestPriority.catalog,
      );
      result.fold(onSuccess: collected.addAll, onFailure: failure.add);
    }
    if (collected.isEmpty && failure.isNotEmpty) {
      return FailureResult<List<Anime>>(failure.first);
    }
    return Success<List<Anime>>(collected);
  }

  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) =>
      _page(
        _uri('top/anime', <String, String>{
          'filter': 'favorite',
          'page': '$page',
          'limit': '${_limit(limit)}',
        }),
        page: page,
      );

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) => _page(
    _uri('top/anime', <String, String>{
      'filter': 'bypopularity',
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) => _page(
    _uri('top/anime', <String, String>{
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) => _page(
    _uri('top/anime', <String, String>{
      'filter': 'airing',
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) =>
      _page(
        _uri('seasons/upcoming', <String, String>{
          'page': '$page',
          'limit': '${_limit(limit)}',
        }),
        page: page,
      );

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) => _page(
    _uri('anime', <String, String>{
      'sfw': 'true',
      'status': 'airing',
      'order_by': 'start_date',
      'sort': 'desc',
      'page': '$page',
      'limit': '${_limit(limit)}',
    }),
    page: page,
  );

  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) =>
      _page(
        _uri('seasons/now', <String, String>{
          'page': '$page',
          'limit': '${_limit(limit)}',
        }),
        page: page,
      );

  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) {
    final normalized = animeId.trim();
    if (normalized.isEmpty) {
      return Future<Result<List<AnimeCharacter>>>.value(
        const FailureResult(ValidationError('Anime id is required.')),
      );
    }
    return _list(
      _uri('anime/${Uri.encodeComponent(normalized)}/characters'),
      mapJikanCharacters,
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) {
    final normalized = characterId.trim();
    if (normalized.isEmpty) {
      return Future<Result<AnimeCharacter>>.value(
        const FailureResult(ValidationError('Character id is required.')),
      );
    }
    return _object(
      _uri('characters/${Uri.encodeComponent(normalized)}/full'),
      mapJikanCharacterFull,
      const NotFoundError('This character could not be found.'),
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<List<AnimeStaff>>> getStaff(String animeId) {
    final normalized = animeId.trim();
    if (normalized.isEmpty) {
      return Future<Result<List<AnimeStaff>>>.value(
        const FailureResult(ValidationError('Anime id is required.')),
      );
    }
    return _list(
      _uri('anime/${Uri.encodeComponent(normalized)}/staff'),
      mapJikanStaff,
      priority: AnimeRequestPriority.interactive,
    );
  }

  @override
  Future<Result<List<AnimeGenre>>> getGenres() async {
    final genres = await _list(
      _uri('genres/anime', const <String, String>{'filter': 'genres'}),
      (raw) => mapJikanGenres(raw, kind: AnimeTagKind.genre),
    );
    return genres;
  }

  @override
  Future<Result<AnimePage>> getByGenre(
    String genreId, {
    int page = 1,
    int limit = 20,
  }) {
    final normalized = genreId.trim();
    if (normalized.isEmpty) {
      return Future<Result<AnimePage>>.value(
        const FailureResult(ValidationError('Genre id is required.')),
      );
    }
    return _page(
      _uri('anime', <String, String>{
        'genres': normalized,
        'page': '$page',
        'limit': '${_limit(limit)}',
        'order_by': 'members',
        'sort': 'desc',
        'sfw': 'true',
      }),
      page: page,
    );
  }

  @override
  Future<Result<List<AnimeStudio>>> getStudios({int limit = 25}) {
    return _list(
      _uri('producers', <String, String>{
        'page': '1',
        'limit': '${_limit(limit)}',
        'order_by': 'count',
        'sort': 'desc',
      }),
      mapJikanStudios,
    );
  }

  @override
  Future<Result<AnimePage>> getByStudio(
    String studioId, {
    int page = 1,
    int limit = 20,
  }) {
    final normalized = studioId.trim();
    if (normalized.isEmpty) {
      return Future<Result<AnimePage>>.value(
        const FailureResult(ValidationError('Studio id is required.')),
      );
    }
    return _page(
      _uri('anime', <String, String>{
        'producers': normalized,
        'page': '$page',
        'limit': '${_limit(limit)}',
        'order_by': 'members',
        'sort': 'desc',
        'sfw': 'true',
      }),
      page: page,
    );
  }

  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() {
    return _list(_uri('seasons'), mapJikanSeasons);
  }

  @override
  Future<Result<AnimePage>> getBySeason({
    required int year,
    required AnimeSeason season,
    int page = 1,
    int limit = 20,
  }) {
    if (year < 1917) {
      return Future<Result<AnimePage>>.value(
        const FailureResult(ValidationError('Season year is not valid.')),
      );
    }
    return _page(
      _uri('seasons/$year/${season.apiValue}', <String, String>{
        'page': '$page',
        'limit': '${_limit(limit)}',
        'sfw': 'true',
      }),
      page: page,
    );
  }

  Map<String, String> _searchQuery(
    AnimeSearchFilter filter,
    int page,
    int limit,
  ) {
    final query = <String, String>{
      'page': '$page',
      'limit': '${_limit(limit)}',
      'sfw': 'true',
      'order_by': switch (filter.sort) {
        AnimeSearchSort.members => 'members',
        AnimeSearchSort.title => 'title',
        AnimeSearchSort.newest => 'start_date',
        AnimeSearchSort.favorites => 'favorites',
      },
      'sort': filter.sort == AnimeSearchSort.title ? 'asc' : 'desc',
    };
    final text = filter.text.trim();
    if (text.isNotEmpty) query['q'] = text;
    final genreId = filter.genreId?.trim();
    if (genreId != null && genreId.isNotEmpty) query['genres'] = genreId;
    final studioId = filter.studioId?.trim();
    if (studioId != null && studioId.isNotEmpty) {
      query['producers'] = studioId;
    }
    if (filter.type != null) query['type'] = filter.type!.name;
    final status = filter.airing;
    if (status != null) {
      query['status'] = switch (status) {
        AnimeAiringFilter.airing => 'airing',
        AnimeAiringFilter.finished => 'complete',
        AnimeAiringFilter.upcoming => 'upcoming',
      };
    }
    final age = filter.ageRating;
    if (age != null) {
      query['rated'] = switch (age) {
        AnimeAgeFilter.allAges => 'g',
        AnimeAgeFilter.teens => 'pg13',
        AnimeAgeFilter.adult => 'r17',
      };
    }
    final minScore = filter.minScore;
    if (minScore != null) query['min_score'] = _scoreParam(minScore);
    final maxScore = filter.maxScore;
    if (maxScore != null) query['max_score'] = _scoreParam(maxScore);
    return query;
  }

  // Jikan expects the 0–10 score with a trailing `.0` trimmed for whole
  // numbers (`7`, `7.5`), matching the form the filter sheet produces.
  static String _scoreParam(double value) => value == value.roundToDouble()
      ? value.toStringAsFixed(0)
      : value.toStringAsFixed(1);

  Uri _uri(
    String path, [
    Map<String, String> query = const <String, String>{},
  ]) {
    return _baseUri.replace(
      path:
          '${_baseUri.path.endsWith('/') ? _baseUri.path : '${_baseUri.path}/'}$path',
      queryParameters: query.isEmpty ? null : query,
    );
  }

  int _limit(int limit) => limit.clamp(1, 25);

  Future<Result<AnimePage>> _page(
    Uri uri, {
    required int page,
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
    AnimeSearchFilter? filter,
  }) async {
    final payload = await _get(uri, priority: priority);
    return payload.fold(
      onSuccess: (body) {
        try {
          final rawItems = body['data'];
          if (rawItems is! List) {
            return const FailureResult<AnimePage>(
              MalformedDataError('Jikan returned an invalid anime page.'),
            );
          }
          final items = mapJikanAnimeList(rawItems);
          if (rawItems.isNotEmpty && items.isEmpty) {
            return const FailureResult<AnimePage>(
              MalformedDataError('Jikan returned no valid anime records.'),
            );
          }
          final pagination = mapJikanPagination(body['pagination']);
          final pageResult = AnimePage(
            items: items,
            page: pagination.page == 0 ? page : pagination.page,
            hasNextPage: pagination.hasNextPage,
          );
          return Success(
            filter == null ? pageResult : filter.constrain(pageResult),
          );
        } on Object catch (error) {
          return animeHttpFailure<AnimePage>(error);
        }
      },
      onFailure: FailureResult<AnimePage>.new,
    );
  }

  Future<Result<T>> _object<T>(
    Uri uri,
    T? Function(Object? raw) map,
    Failure missing, {
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    final payload = await _get(uri, priority: priority);
    return payload.fold(
      onSuccess: (body) {
        try {
          final value = map(body['data']);
          if (value == null) return FailureResult<T>(missing);
          return Success<T>(value);
        } on Object catch (error) {
          return animeHttpFailure<T>(error);
        }
      },
      onFailure: FailureResult<T>.new,
    );
  }

  Future<Result<List<T>>> _list<T>(
    Uri uri,
    List<T> Function(Object? raw) map, {
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    final payload = await _get(uri, priority: priority);
    return payload.fold(
      onSuccess: (body) {
        try {
          final rawItems = body['data'];
          if (rawItems is! List) {
            return const FailureResult<List<T>>(
              MalformedDataError('Jikan returned an invalid list payload.'),
            );
          }
          final items = map(rawItems);
          if (rawItems.isNotEmpty && items.isEmpty) {
            return const FailureResult<List<T>>(
              MalformedDataError('Jikan returned no valid records.'),
            );
          }
          return Success<List<T>>(items);
        } on Object catch (error) {
          return animeHttpFailure<List<T>>(error);
        }
      },
      onFailure: FailureResult<List<T>>.new,
    );
  }

  Future<Result<Map<String, dynamic>>> _get(
    Uri uri, {
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    try {
      final response = await _http.get(uri, priority: priority);
      if (response.statusCode < 200 || response.statusCode >= 300) {
        return animeHttpFailure<Map<String, dynamic>>(
          'http ${response.statusCode}',
          statusCode: response.statusCode,
          retryAfter: response.retryAfter,
        );
      }
      try {
        return Success(decodeAnimeJsonObject(response.body));
      } on Object catch (error) {
        return animeHttpFailure<Map<String, dynamic>>(error);
      }
    } on Object catch (error) {
      return animeHttpFailure<Map<String, dynamic>>(error);
    }
  }
}
