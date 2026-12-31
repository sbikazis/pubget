import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../data/anilist_mapper.dart';
import '../data/anime_http_client.dart';
import '../models/anime_models.dart';
import 'anime_repository.dart';

/// Fetches the anime catalog from AniList's public GraphQL endpoint. It is the
/// alternative provider: the hub keeps working when the primary provider
/// (Jikan/MyAnimeList) is unreachable.
///
/// Canonical ids match the primary provider: every mapped [Anime.id] is the
/// MyAnimeList id (AniList's `idMal`) when AniList exposes one, falling back to
/// the native AniList id only for entries with no MyAnimeList equivalent.
/// Requests resolve either kind back through the `id`/`idMal` arguments, so
/// the durable cache, community ratings and favorites stay keyed on one stable
/// id regardless of which provider answered.
final class AniListAnimeRepository implements AnimeRepository {
  AniListAnimeRepository({required AnimeHttpClient http, Uri? baseUri})
    : _http = http,
      _baseUri = baseUri ?? Uri.parse('https://graphql.anilist.co');

  static const String mediaFields = '''
id
idMal
title { romaji english native userPreferred }
description
format
status
episodes
duration
startDate { year month day }
endDate { year month day }
season
averageScore
popularity
favourites
coverImage { extraLarge large medium }
bannerImage
genres
studios { nodes { id name isAnimationStudio } }
productionCompanies { nodes { id name } }
relations { edges { relationType node { id idMal type format title { romaji english } coverImage { large medium } } } }
source
nextAiringEpisode { episode timeUntilAiring }
trailer { id site }
externalLinks { site url }
isAdult''';

  final AnimeHttpClient _http;
  final Uri _baseUri;

  @override
  Future<Result<AnimePage>> searchAnime(
    String query, {
    int page = 1,
    int limit = 20,
    AnimeSearchFilter? filter,
  }) async {
    final resolved = (filter ?? const AnimeSearchFilter()).copyWith(
      text: query,
    );
    if (!resolved.hasConstraints) {
      return const Success(AnimePage.empty);
    }
    final text = resolved.text.trim();
    if (text.isEmpty && resolved.year != null && resolved.season != null) {
      return _page(
        extra: <String, Object?>{
          'season': resolved.season!.name.toUpperCase(),
          'seasonYear': resolved.year,
        },
        page: page,
        limit: limit,
        sort: _sort(resolved.sort),
      );
    }
    return _page(
      extra: _searchFilters(resolved),
      template: <String, Object?>{if (text.isNotEmpty) 'search': text},
      page: page,
      limit: limit,
      sort: text.isNotEmpty ? 'SEARCH_MATCH' : _sort(resolved.sort),
    );
  }

  @override
  Future<Result<Anime>> getAnimeDetails(String id) async {
    final normalized = id.trim();
    if (normalized.isEmpty) {
      return const FailureResult(ValidationError('Anime id is required.'));
    }
    return _object(normalized);
  }

  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) =>
      _page(
        extra: const <String, Object?>{},
        page: page,
        limit: limit,
        sort: 'TRENDING_DESC',
      );

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) => _page(
    extra: const <String, Object?>{},
    page: page,
    limit: limit,
    sort: 'POPULARITY_DESC',
  );

  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) => _page(
    extra: const <String, Object?>{},
    page: page,
    limit: limit,
    sort: 'SCORE_DESC',
  );

  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) => _page(
    extra: const <String, Object?>{'status': 'RELEASING'},
    page: page,
    limit: limit,
    sort: 'POPULARITY_DESC',
  );

  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) =>
      _page(
        extra: const <String, Object?>{'status': 'NOT_YET_RELEASED'},
        page: page,
        limit: limit,
        sort: 'POPULARITY_DESC',
      );

  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) {
    final now = DateTime.now();
    return _page(
      extra: <String, Object?>{
        'status': 'RELEASING',
        'season': AnimeSeason.fromDate(now).name.toUpperCase(),
        'seasonYear': now.year,
      },
      page: page,
      limit: limit,
      sort: 'POPULARITY_DESC',
    );
  }

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) => _page(
    extra: const <String, Object?>{'status': 'RELEASING'},
    page: page,
    limit: limit,
    // Newest currently releasing entries first, matching Jikan's airing filter.
    sort: 'START_DATE_DESC',
  );

  @override
  Future<Result<List<Anime>>> getAnimeSummaries(
    List<String> ids, {
    int chunkSize = 100,
  }) async {
    final malIds = <int>{};
    final nativeIds = <int>{};
    for (final raw in ids) {
      final id = raw.trim();
      if (id.startsWith('anilist:')) {
        final nativeId = int.tryParse(id.substring('anilist:'.length));
        if (nativeId == null || nativeId <= 0) {
          return const FailureResult(
            ValidationError('AniList summary IDs must contain a positive native ID.'),
          );
        }
        nativeIds.add(nativeId);
      } else {
        final malId = int.tryParse(id);
        if (malId == null || malId <= 0) {
          return const FailureResult(
            ValidationError('Anime summary IDs must be positive numeric IDs.'),
          );
        }
        malIds.add(malId);
      }
    }
    if (malIds.isEmpty && nativeIds.isEmpty) {
      return const Success(<Anime>[]);
    }

    final collected = <Anime>[];
    final failures = <Failure>[];
    final size = chunkSize.clamp(1, 50);

    Future<void> collectChunks(
      Set<int> values, {
      required String argument,
      bool resolveLegacyNativeFallback = false,
    }) async {
      final list = values.toList()..sort();
      for (var index = 0; index < list.length; index += size) {
        final chunk = list.sublist(index, (index + size).clamp(0, list.length));
        await _collectSummaries(
          chunk,
          argument: argument,
          collected: collected,
          firstFailure: failures,
        );
        if (resolveLegacyNativeFallback) {
          final unresolved = <int>[
            for (final id in chunk)
              if (!collected.any((anime) => anime.id == '$id')) id,
          ];
          if (unresolved.isNotEmpty) {
            await _collectSummaries(
              unresolved,
              argument: 'id_in',
              collected: collected,
              firstFailure: failures,
            );
          }
        }
      }
    }

    await collectChunks(
      malIds,
      argument: 'idMal_in',
      resolveLegacyNativeFallback: true,
    );
    await collectChunks(nativeIds, argument: 'id_in');

    if (failures.isNotEmpty) {
      return FailureResult<List<Anime>>(failures.first);
    }
    return Success<List<Anime>>(List<Anime>.unmodifiable(collected));
  }

  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) async {
    final normalized = animeId.trim();
    if (normalized.isEmpty) {
      return const FailureResult(ValidationError('Anime id is required.'));
    }
    final query = '''
query Characters(\$_id: Int, \$_idMal: Int) {
  Media(id: \$_id, idMal: \$_idMal) {
    characters(page: 1, perPage: 40, sort: [FAVOURITES_DESC]) {
      nodes {
        id
        name { full native }
        image { large medium }
        role
        description
        favourites
        voiceActors(sort: [RELEVANCE]) {
          nodes { id name { full } language image { medium } }
        }
        media(page: 1, perPage: 20, sort: [FAVOURITES_DESC]) {
          nodes {
            id
            idMal
            type
            title { romaji english native }
            coverImage { large medium }
          }
        }
      }
    }
  }
}''';
    final payload = await _mediaPayload(query, normalized);
    return payload.fold(
      onSuccess: (media) {
        try {
          final characters = mapAniListCharacters(
            _nodesOf(_map(media)?['characters']),
          );
          return Success<List<AnimeCharacter>>(
            List<AnimeCharacter>.unmodifiable(characters),
          );
        } on Object catch (error) {
          return animeHttpFailure<List<AnimeCharacter>>(error);
        }
      },
      onFailure: FailureResult<List<AnimeCharacter>>.new,
    );
  }

  @override
  Future<Result<List<AnimeStaff>>> getStaff(String animeId) async {
    final normalized = animeId.trim();
    if (normalized.isEmpty) {
      return const FailureResult(ValidationError('Anime id is required.'));
    }
    final query = '''
query Staff(\$_id: Int, \$_idMal: Int) {
  Media(id: \$_id, idMal: \$_idMal) {
    staff {
      edges {
        role
        node {
          id
          name { full native }
          image { large medium }
        }
      }
    }
  }
}''';
    final payload = await _mediaPayload(query, normalized);
    return payload.fold(
      onSuccess: (media) {
        try {
          final connection = _map(media)?['staff'];
          final edges = connection?['edges'] as List? ?? const <Object?>[];
          return Success<List<AnimeStaff>>(
            List<AnimeStaff>.unmodifiable(mapAniListStaff(edges)),
          );
        } on Object catch (error) {
          return animeHttpFailure<List<AnimeStaff>>(error);
        }
      },
      onFailure: FailureResult<List<AnimeStaff>>.new,
    );
  }

  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) async {
    final normalized = characterId.trim();
    if (normalized.isEmpty) {
      return const FailureResult(ValidationError('Character id is required.'));
    }
    final query = '''
query Character(\$_id: Int, \$_idMal: Int) {
  Character(id: \$_id, idMal: \$_idMal) {
    id
    name { full native }
    image { large medium }
    description
    favourites
    voiceActors(sort: [RELEVANCE]) {
      nodes { id name { full native } language image { large medium } }
    }
    media(page: 1, perPage: 25, sort: [POPULARITY_DESC]) {
      nodes {
        id
        idMal
        type
        title { romaji english userPreferred }
        coverImage { large medium }
      }
    }
  }
}''';
    // Character IDs have the same provider-specific split as anime IDs:
    // prefer MAL, then try AniList's native ID when the first lookup misses.
    for (final variables in _idVariableOptions(normalized)) {
      final payload = await _graphQl(query, variables);
      final decoded = payload.fold<Result<AnimeCharacter?>>(
        onSuccess: (json) {
          try {
            final map = _map(_map(json['data'])?['Character']);
            return Success<AnimeCharacter?>(
              map == null ? null : mapAniListCharacter(map),
            );
          } on Object catch (error) {
            return FailureResult<AnimeCharacter?>(
              animeFailureFromError(error),
            );
          }
        },
        onFailure: FailureResult<AnimeCharacter?>.new,
      );
      final failure = decoded.failureOrNull;
      if (failure != null) {
        if (failure is NotFoundError) continue;
        return FailureResult<AnimeCharacter>(failure);
      }
      final character = decoded.valueOrNull;
      if (character != null) return Success<AnimeCharacter>(character);
    }
    return const FailureResult(
      NotFoundError('This character could not be found.'),
    );
  }

  @override
  Future<Result<List<AnimeGenre>>> getGenres() async {
    final payload = await _graphQl('query { GenreCollection }', null);
    return payload.fold(
      onSuccess: (json) {
        try {
          final genres = _map(json['data'])?['GenreCollection'];
          if (genres is! List) return const Success(<AnimeGenre>[]);
          final items = mapAniListGenres(
            genres,
          ).where((genre) => genre.kind == AnimeTagKind.genre).toList();
          return Success<List<AnimeGenre>>(
            List<AnimeGenre>.unmodifiable(items),
          );
        } on Object catch (error) {
          return animeHttpFailure<List<AnimeGenre>>(error);
        }
      },
      onFailure: FailureResult<List<AnimeGenre>>.new,
    );
  }

  @override
  Future<Result<AnimePage>> getByGenre(
    String genreId, {
    int page = 1,
    int limit = 20,
  }) async {
    final genre = genreId.trim();
    if (genre.isEmpty) {
      return const Success(AnimePage.empty);
    }
    return _page(
      extra: <String, Object?>{
        'genre_in': <String>[genre],
      },
      page: page,
      limit: limit,
      sort: 'POPULARITY_DESC',
    );
  }

  @override
  Future<Result<List<AnimeStudio>>> getStudios({int limit = 25}) async {
    final payload = await _graphQl(
      '''
query Studios(\$page: Int, \$perPage: Int) {
  Page(page: \$page, perPage: \$perPage) {
    media(type: ANIME, isAdult: false, sort: [POPULARITY_DESC]) {
      studios { nodes { id name isAnimationStudio } }
    }
  }
}''',
      const <String, Object?>{'page': 1, 'perPage': 60},
    );
    return payload.fold(
      onSuccess: (json) {
        try {
          final media = _map(_map(json['data'])?['Page'])?['media'];
          final studios = <AnimeStudio>[];
          final seen = <String>{};
          if (media is List) {
            for (final entry in media) {
              for (final node in _nodesOf(_map(entry)?['studios'])) {
                final id = anilistIdOf(node['id']);
                final name = _string(node['name']);
                if (id == null || name == null || name.isEmpty) continue;
                if (!seen.add(id)) continue;
                studios.add(AnimeStudio(id: id, name: name));
                if (studios.length >= limit) break;
              }
              if (studios.length >= limit) break;
            }
          }
          return Success<List<AnimeStudio>>(
            List<AnimeStudio>.unmodifiable(studios),
          );
        } on Object catch (error) {
          return animeHttpFailure<List<AnimeStudio>>(error);
        }
      },
      onFailure: FailureResult<List<AnimeStudio>>.new,
    );
  }

  @override
  Future<Result<AnimePage>> getByStudio(
    String studioId, {
    int page = 1,
    int limit = 20,
  }) async {
    final id = int.tryParse(studioId.trim());
    if (id == null) return const Success(AnimePage.empty);
    return _page(
      extra: <String, Object?>{'studioId': id},
      page: page,
      limit: limit,
      sort: 'POPULARITY_DESC',
    );
  }

  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() async {
    final now = DateTime.now();
    final years = <AnimeSeasonYear>[];
    final allSeasons = const <AnimeSeason>[
      AnimeSeason.winter,
      AnimeSeason.spring,
      AnimeSeason.summer,
      AnimeSeason.fall,
    ];
    for (var year = now.year - 2; year <= now.year + 1; year++) {
      if (year == now.year + 1) {
        final upcoming = <AnimeSeason>[];
        final start = AnimeSeason.fromDate(now).index;
        for (var i = 0; i < allSeasons.length; i++) {
          if (i >= start) upcoming.add(allSeasons[i]);
        }
        years.add(
          AnimeSeasonYear(
            year: year,
            seasons: List<AnimeSeason>.unmodifiable(upcoming),
          ),
        );
      } else {
        years.add(AnimeSeasonYear(year: year, seasons: allSeasons));
      }
    }
    years.sort((a, b) => b.year.compareTo(a.year));
    return Success(List<AnimeSeasonYear>.unmodifiable(years));
  }

  @override
  Future<Result<AnimePage>> getBySeason({
    required int year,
    required AnimeSeason season,
    int page = 1,
    int limit = 20,
  }) => _page(
    extra: <String, Object?>{
      'season': season.name.toUpperCase(),
      'seasonYear': year,
    },
    page: page,
    limit: limit,
    sort: 'POPULARITY_DESC',
  );

  Future<Result<AnimePage>> _page({
    required Map<String, Object?> extra,
    Map<String, Object?>? template,
    required int page,
    required int limit,
    required String sort,
  }) async {
    final variables = <String, Object?>{
      'page': page,
      'perPage': limit.clamp(1, 50),
      'isAdult': false,
      'sort': sort,
      ...?template,
      ...extra,
    };
    final query =
        '''
query MediaPage(\$search: String, \$page: Int, \$perPage: Int, \$season: MediaSeason, \$seasonYear: Int, \$format_in: [MediaFormat], \$genre_in: [String], \$studioId: Int, \$status: MediaStatus, \$sort: [MediaSort], \$isAdult: Boolean, \$averageScore_greater: Int, \$averageScore_lesser: Int) {
  Page(page: \$page, perPage: \$perPage) {
    pageInfo { currentPage hasNextPage }
    media(search: \$search, season: \$season, seasonYear: \$seasonYear, format_in: \$format_in, genre_in: \$genre_in, studioId: \$studioId, status: \$status, sort: \$sort, isAdult: \$isAdult, averageScore_greater: \$averageScore_greater, averageScore_lesser: \$averageScore_lesser, type: ANIME) {
      $mediaFields
    }
  }
}''';
    return (await _graphQl(query, variables)).fold(
      onSuccess: (json) {
        try {
          final data = _map(json['data']);
          final pageNode = _map(data?['Page']);
          final pageInfo = _map(pageNode?['pageInfo']);
          final media = pageNode?['media'];
          if (pageNode == null ||
              pageInfo == null ||
              pageInfo['currentPage'] is! num ||
              pageInfo['hasNextPage'] is! bool ||
              media is! List) {
            return const FailureResult<AnimePage>(
              MalformedDataError('AniList returned an invalid media page.'),
            );
          }
          final items = mapAniListAnimeList(media);
          if (media.isNotEmpty && items.isEmpty) {
            return const FailureResult<AnimePage>(
              MalformedDataError('AniList returned no valid anime records.'),
            );
          }
          return Success(
            AnimePage(
              items: items,
              page: _int(pageInfo['currentPage']) ?? page,
              hasNextPage: pageInfo['hasNextPage'] == true,
            ),
          );
        } on Object catch (error) {
          return animeHttpFailure<AnimePage>(error);
        }
      },
      onFailure: FailureResult<AnimePage>.new,
    );
  }

  /// Requests one batch of summaries in the selected id space. The mapper
  /// consumes the full media manifest (§12); a narrower projection silently
  /// drops synopsis, studios, dates, relations and age rating.
  Future<void> _collectSummaries(
    List<int> ids, {
    required String argument,
    required List<Anime> collected,
    required List<Failure> firstFailure,
  }) async {
    final query =
        '''
query Summaries(\$_ids: [Int]) {
  Page(perPage: ${ids.length}) {
    media($argument: \$_ids, type: ANIME) {
$mediaFields
    }
  }
}''';
    final result = await _graphQl(query, <String, dynamic>{'ids': ids});
    result.fold(
      onSuccess: (json) {
        try {
          final media = _map(_map(json['data'])?['Page'])?['media'];
          if (media is! List) {
            firstFailure.add(
              const MalformedDataError('AniList returned an invalid summary list.'),
            );
            return;
          }
          final mapped = mapAniListAnimeList(media);
          if (media.isNotEmpty && mapped.isEmpty) {
            firstFailure.add(
              const MalformedDataError('AniList returned no valid anime summaries.'),
            );
            return;
          }
          collected.addAll(mapped);
        } on Object catch (error) {
          // A decode/mapper defect is malformed data, not a lost connection.
          firstFailure.add(animeFailureFromError(error));
        }
      },
      onFailure: (failure) => firstFailure.add(failure),
    );
  }

  Future<Result<Anime>> _object(String id) async {
    final query =
        '''
query Media(\$_id: Int, \$_idMal: Int) {
  Media(id: \$_id, idMal: \$_idMal, type: ANIME) {
    $mediaFields
  }
}''';
    for (final variables in _idVariableOptions(id)) {
      final result = await _graphQl(query, variables);
      final decoded = result.fold<Result<Anime?>>(
        onSuccess: (json) {
          try {
            final raw = _map(json['data'])?['Media'];
            final map = _map(raw);
            if (map == null) {
              if (raw == null) return const Success<Anime?>(null);
              return const FailureResult<Anime?>(
                MalformedDataError('AniList returned an invalid detail record.'),
              );
            }
            final anime = mapAniListAnime(map);
            if (anime == null) {
              return const FailureResult<Anime?>(
                MalformedDataError('AniList detail is missing a valid identity or title.'),
              );
            }
            return Success<Anime?>(anime);
          } on Object catch (error) {
            return FailureResult<Anime?>(animeFailureFromError(error));
          }
        },
        onFailure: FailureResult<Anime?>.new,
      );
      final failure = decoded.failureOrNull;
      if (failure != null) {
        // Only a genuine miss may fall through to the other id space.
        if (failure is NotFoundError) continue;
        return FailureResult<Anime>(failure);
      }
      final anime = decoded.valueOrNull;
      if (anime != null) return Success<Anime>(anime);
    }
    return const FailureResult(NotFoundError('This anime could not be found.'));
  }

  /// Canonical ids are usually MAL ids, but an AniList-native id is legal when
  /// the answering provider had no `idMal` (§4.3). Try the MAL space first,
  /// then the native space, without ever sending both at once: AniList's
  /// `Media(id:, idMal:)` arguments are conjunctive, so supplying both would
  /// exclude every title whose two ids differ.
  List<Map<String, Object?>> _idVariableOptions(String id) {
    final normalized = id.trim();
    if (normalized.startsWith('anilist:')) {
      final nativeId = int.tryParse(
        normalized.substring('anilist:'.length),
      );
      if (nativeId == null || nativeId <= 0) {
        return const <Map<String, Object?>>[];
      }
      return <Map<String, Object?>>[
        <String, Object?>{'_id': nativeId},
      ];
    }
    final numeric = int.tryParse(normalized);
    if (numeric == null || numeric <= 0) {
      return const <Map<String, Object?>>[];
    }
    // Legacy unprefixed numeric ids are resolved MAL-first for compatibility.
    return <Map<String, Object?>>[
      <String, Object?>{'_idMal': numeric},
      <String, Object?>{'_id': numeric},
    ];
  }

  Future<Result<Map<String, dynamic>?>> _mediaPayload(
    String query,
    String id,
  ) async {
    for (final variables in _idVariableOptions(id)) {
      final result = await _graphQl(query, variables);
      final decoded = result.fold<Result<Map<String, dynamic>?>>(
        onSuccess: (json) => Success(_map(_map(json['data'])?['Media'])),
        onFailure: FailureResult<Map<String, dynamic>?>.new,
      );
      final media = decoded.valueOrNull;
      if (media != null) return Success<Map<String, dynamic>?>(media);
      final failure = decoded.failureOrNull;
      if (failure != null && failure is! NotFoundError) {
        return FailureResult<Map<String, dynamic>?>(failure);
      }
    }
    return const Success<Map<String, dynamic>?>(null);
  }

  Map<String, Object?> _searchFilters(AnimeSearchFilter filter) {
    final studioId = int.tryParse(filter.studioId?.trim() ?? '');
    // AniList scores are 0..100 while the filter (and Jikan) use 0..10, so the
    // bounds are scaled up. `_anilistScore` divides by 10 on the way back.
    final minScore = filter.minScore;
    final maxScore = filter.maxScore;
    return <String, Object?>{
      if (filter.type != null)
        'format_in': <String>[_anilistFormat(filter.type!)],
      if (filter.season != null) 'season': filter.season!.name.toUpperCase(),
      if (filter.year != null) 'seasonYear': filter.year,
      if (filter.airing != null) 'status': _anilistStatus(filter.airing!),
      if (filter.ageRating != null)
        'isAdult': filter.ageRating == AnimeAgeFilter.adult,
      if (filter.genreId != null && filter.genreId!.isNotEmpty)
        'genre_in': <String>[filter.genreId!],
      'studioId': ?studioId,
      'averageScore_greater': ?(minScore == null
          ? null
          : (minScore * 10).round()),
      'averageScore_lesser': ?(maxScore == null
          ? null
          : (maxScore * 10).round()),
    };
  }

  String _anilistFormat(AnimeTypeFilter type) => switch (type) {
    AnimeTypeFilter.tv => 'TV',
    AnimeTypeFilter.movie => 'MOVIE',
    AnimeTypeFilter.ova => 'OVA',
    AnimeTypeFilter.special => 'SPECIAL',
    AnimeTypeFilter.ona => 'ONA',
  };

  String _anilistStatus(AnimeAiringFilter airing) => switch (airing) {
    AnimeAiringFilter.airing => 'RELEASING',
    AnimeAiringFilter.finished => 'FINISHED',
    AnimeAiringFilter.upcoming => 'NOT_YET_RELEASED',
  };

  String _sort(AnimeSearchSort sort) => switch (sort) {
    AnimeSearchSort.members => 'POPULARITY_DESC',
    AnimeSearchSort.title => 'TITLE_ROMAJI',
    AnimeSearchSort.newest => 'UPDATED_AT_DESC',
    AnimeSearchSort.favorites => 'FAVOURITES_DESC',
  };

  Future<Result<Map<String, dynamic>>> _graphQl(
    String query,
    Map<String, Object?>? variables,
  ) async {
    try {
      final response = await _http.post(
        _baseUri,
        body: <String, Object?>{'query': query, 'variables': ?variables},
        priority: AnimeRequestPriority.interactive,
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        final errorStatus = _graphQlErrorStatus(_tryDecode(response.body));
        if (errorStatus == 404) {
          return const FailureResult(
            NotFoundError('This anime could not be found.'),
          );
        }
        return animeHttpFailure<Map<String, dynamic>>(
          'http ${response.statusCode}',
          statusCode: response.statusCode,
          retryAfter: response.retryAfter,
        );
      }
      try {
        final json = decodeAnimeJsonObject(response.body);
        final errorStatus = _graphQlErrorStatus(json);
        if (errorStatus != null) {
          if (errorStatus == 404) {
            return const FailureResult(
              NotFoundError('This anime could not be found.'),
            );
          }
          return animeHttpFailure<Map<String, dynamic>>(
            'graphql $errorStatus',
            statusCode: errorStatus,
          );
        }
        return Success(json);
      } on Object catch (error) {
        return animeHttpFailure<Map<String, dynamic>>(error);
      }
    } on Object catch (error) {
      return animeHttpFailure<Map<String, dynamic>>(error);
    }
  }

  Map<String, dynamic>? _tryDecode(String body) {
    try {
      return decodeAnimeJsonObject(body);
    } catch (_) {
      return null;
    }
  }

  int? _graphQlErrorStatus(Map<String, dynamic>? json) {
    final errors = json?['errors'];
    if (errors is! List || errors.isEmpty) return null;
    final first = errors.first;
    if (first is Map) return _int(first['status']);
    return null;
  }
}

Map<String, dynamic>? _map(Object? raw) {
  if (raw is Map<String, dynamic>) return raw;
  if (raw is Map) return Map<String, dynamic>.from(raw);
  return null;
}

List<Map<String, dynamic>> _nodesOf(Object? raw) {
  if (raw is! Map) return const <Map<String, dynamic>>[];
  final list = raw['nodes'];
  if (list is! List) return const <Map<String, dynamic>>[];
  final nodes = <Map<String, dynamic>>[];
  for (final entry in list) {
    if (entry is Map) nodes.add(Map<String, dynamic>.from(entry));
  }
  return nodes;
}

int? _int(Object? raw) {
  if (raw is int) return raw;
  if (raw is num) return raw.toInt();
  return int.tryParse(raw?.toString() ?? '');
}

String? _string(Object? raw) {
  if (raw == null) return null;
  final text = raw.toString().trim();
  return text.isEmpty ? null : text;
}
