import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/features/anime/data/anime_http_client.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/repositories/anilist_anime_repository.dart';

final class _QueueHttpClient implements AnimeHttpClient {
  _QueueHttpClient(this.bodies);

  final List<String> bodies;
  final List<Map<String, Object?>> payloads = <Map<String, Object?>>[];

  @override
  Future<AnimeHttpResponse> post(
    Uri uri, {
    Object? body,
    Duration? timeout,
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async {
    payloads.add(Map<String, Object?>.from(body as Map<String, Object?>));
    final index = payloads.length - 1;
    return AnimeHttpResponse(
      statusCode: 200,
      body: bodies[index < bodies.length ? index : bodies.length - 1],
    );
  }

  @override
  Future<AnimeHttpResponse> get(
    Uri uri, {
    Duration? timeout,
    AnimeRequestPriority priority = AnimeRequestPriority.catalog,
  }) async => throw UnimplementedError();

  String get query => payloads.first['query'] as String;
}

void main() {
  test('latest updates request currently releasing titles', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Page":{"pageInfo":{"currentPage":1,"hasNextPage":false},"media":[]}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getLatest();

    expect(result.isSuccess, isTrue);
    expect(
      http.payloads.single['variables'],
      containsPair('status', 'RELEASING'),
    );
    expect(
      http.payloads.single['variables'],
      containsPair('sort', 'START_DATE_DESC'),
    );
  });

  test('search forwards season, year, genre, studio and type together', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Page":{"pageInfo":{"currentPage":1,"hasNextPage":false},"media":[]}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    await repository.searchAnime(
      'frieren',
      filter: const AnimeSearchFilter(
        season: AnimeSeason.fall,
        year: 2023,
        genreId: 'Action',
        studioId: '11',
        type: AnimeTypeFilter.tv,
        sort: AnimeSearchSort.title,
      ),
    );

    final variables = http.payloads.single['variables'] as Map<String, Object?>;
    expect(variables['search'], 'frieren');
    expect(variables['season'], 'FALL');
    expect(variables['seasonYear'], 2023);
    expect(variables['genre_in'], <String>['Action']);
    expect(variables['studioId'], 11);
    expect(variables['format_in'], <String>['TV']);
    expect(variables['sort'], 'TITLE_ROMAJI');
  });

  test(
    'summaries resolve both canonical id spaces with the full manifest',
    () async {
      final http = _QueueHttpClient(<String>[
        '{"data":{"Page":{"media":[]}}}',
        '{"data":{"Page":{"media":[{"id":987,"title":{"romaji":"Native only"}}]}}}',
      ]);
      final repository = AniListAnimeRepository(http: http);

      final result = await repository.getAnimeSummaries(<String>['987']);

      expect(result.valueOrNull?.single.id, 'anilist:987');
      expect(http.payloads, hasLength(2));
      expect(http.payloads.first['query'], contains('idMal_in'));
      expect(http.payloads.last['query'], contains('id_in'));
      for (final payload in http.payloads) {
        final query = payload['query'] as String;
        expect(query, contains('productionCompanies'));
        expect(query, contains('relations'));
        expect(query, contains('isAdult'));
      }
    },
  );

  test('a malformed summary payload becomes MalformedDataError', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Page":{"media":"not-a-list"}}}',
      '{"data":{"Page":{"media":[]}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getAnimeSummaries(<String>['987']);

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('missing AniList pagination fields are a malformed page', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Page":{"pageInfo":{"currentPage":1},"media":[]}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getPopular();

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('partial AniList summary batches fail instead of returning incomplete data', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Page":{"media":[{"id":987,"title":{"romaji":"First"}}]}}}',
      '{"data":{"Page":{"media":"malformed"}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getAnimeSummaries(
      <String>['anilist:987', 'anilist:988'],
      chunkSize: 1,
    );

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('malformed AniList media page is not treated as empty success', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Page":{"pageInfo":{"currentPage":1,"hasNextPage":false},"media":"not-a-list"}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getPopular();

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('characters query requests animeography and maps it', () async {
    final http = _QueueHttpClient(<String>[
      '''
{"data":{"Media":{"characters":{"nodes":[{"id":42,"name":{"full":"Luffy"},"media":{"nodes":[{"id":30013,"idMal":30013,"type":"ANIME","title":{"romaji":"One Piece"},"coverImage":{"large":"https://example.test/cover.jpg"}}]}}]}}}}''',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getCharacters('30013');

    expect(result.valueOrNull?.single.animeography.single.id, '30013');
    expect(http.query, contains('media(page: 1, perPage: 20'));
  });

  test('malformed AniList detail record is not reported as not found', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Media":{"id":987}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getAnimeDetails('anilist:987');

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('namespaced AniList-only IDs query the native ID space directly', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Media":{"id":987,"title":{"romaji":"Native only"}}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getAnimeDetails('anilist:987');

    expect(result.valueOrNull?.id, 'anilist:987');
    expect(http.payloads, hasLength(1));
    expect(http.payloads.single['variables'], <String, Object?>{'_id': 987});
  });

  test('character details fall through to native id and include voice actors', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Character":null}}',
      '{"data":{"Character":{"id":42,"name":{"full":"Monkey D. Luffy"},"description":"Captain","voiceActors":{"nodes":[{"id":44,"name":{"full":"Mayumi Tanaka"},"language":"Japanese","image":{"large":"https://example.test/voice.jpg"}}]}}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getCharacterDetails('42');

    expect(result.valueOrNull?.id, 'anilist:42');
    expect(result.valueOrNull?.name, 'Monkey D. Luffy');
    expect(result.valueOrNull?.voiceActors.single.name, 'Mayumi Tanaka');
    expect(http.payloads.first['variables'], <String, Object?>{'_idMal': 42});
    expect(http.payloads.last['variables'], <String, Object?>{'_id': 42});
    expect(http.payloads.last['query'], contains('voiceActors'));
  });

  test('namespaced AniList character IDs resolve only in the native ID space', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Character":{"id":42,"name":{"full":"Monkey D. Luffy"},"description":"Captain"}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getCharacterDetails('anilist:42');

    expect(result.valueOrNull?.id, 'anilist:42');
    expect(result.valueOrNull?.name, 'Monkey D. Luffy');
    expect(http.payloads, hasLength(1));
    expect(http.payloads.single['variables'], <String, Object?>{'_id': 42});
  });

  test('details falls through to the native id after a MAL miss', () async {
    final http = _QueueHttpClient(<String>[
      '{"data":{"Media":null}}',
      '{"data":{"Media":{"id":987,"title":{"romaji":"Native only"}}}}',
    ]);
    final repository = AniListAnimeRepository(http: http);

    final result = await repository.getAnimeDetails('987');

    expect(result.valueOrNull?.id, 'anilist:987');
    expect(http.payloads.first['variables'], <String, Object?>{'_idMal': 987});
    expect(http.payloads.last['variables'], <String, Object?>{'_id': 987});
  });
}
