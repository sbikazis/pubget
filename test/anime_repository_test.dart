import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/features/anime/data/anime_http_client.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/repositories/jikan_anime_repository.dart';

import 'anime_test_support.dart';

void main() {
  late FakeAnimeHttpClient http;
  late JikanAnimeRepository repository;

  setUp(() {
    http = FakeAnimeHttpClient(
      responses: <String, AnimeHttpResponse>{
        '/anime': AnimeHttpResponse(statusCode: 200, body: samplePageJson),
        '/full': AnimeHttpResponse(
          statusCode: 200,
          body: '{"data":$sampleAnimeJson}',
        ),
        '/characters': AnimeHttpResponse(
          statusCode: 200,
          body: sampleCharactersJson,
        ),
        '/top/anime': AnimeHttpResponse(statusCode: 200, body: samplePageJson),
        '/seasons/now': AnimeHttpResponse(statusCode: 200, body: samplePageJson),
        '/seasons/upcoming': AnimeHttpResponse(
          statusCode: 200,
          body: samplePageJson,
        ),
        '/genres/anime': const AnimeHttpResponse(
          statusCode: 200,
          body: '{"data":[{"mal_id":1,"name":"Action","count":10}]}',
        ),
        '/seasons': const AnimeHttpResponse(
          statusCode: 200,
          body:
              '{"data":[{"year":2026,"seasons":["winter","spring","summer","fall"]}]}',
        ),
        '/2026/winter': AnimeHttpResponse(statusCode: 200, body: samplePageJson),
      },
    );
    repository = JikanAnimeRepository(
      http: http,
      baseUri: Uri.parse('https://example.test/v4'),
    );
  });

  test('search maps a successful page', () async {
    final result = await repository.searchAnime('frieren');
    expect(result.isSuccess, isTrue);
    expect(result.valueOrNull!.items.single.title, 'Frieren');
    expect(result.valueOrNull!.hasNextPage, isTrue);
    expect(http.calls.single.queryParameters['q'], 'frieren');
  });

  test('details success', () async {
    final result = await repository.getAnimeDetails('52991');
    expect(result.valueOrNull!.id, '52991');
    expect(result.valueOrNull!.studios, <String>['Madhouse']);
  });

  test('legacy jikan-scoped IDs resolve through MAL detail routes', () async {
    final result = await repository.getAnimeDetails('jikan:52991');
    expect(result.valueOrNull?.id, '52991');
    expect(http.calls.single.pathSegments, contains('52991'));
    expect(http.calls.single.path, isNot(contains('jikan%3A52991')));
  });

  test('characters success', () async {
    final result = await repository.getCharacters('52991');
    expect(result.valueOrNull!.single.name, 'Frieren');
  });

  test('latest updates are limited to currently airing titles', () async {
    final result = await repository.getLatest();
    expect(result.isSuccess, isTrue);
    expect(http.calls.single.queryParameters['status'], 'airing');
    expect(http.calls.single.queryParameters['order_by'], 'start_date');
    expect(http.calls.single.queryParameters['sort'], 'desc');
  });

  test('latest updates are ordered newest-first and exclude completed titles', () async {
    final result = await repository.getLatest(page: 2, limit: 12);
    expect(result.isSuccess, isTrue);
    final query = http.calls.single.queryParameters;
    expect(query['status'], 'airing');
    expect(query['order_by'], 'start_date');
    expect(query['sort'], 'desc');
    expect(query['page'], '2');
    expect(query['limit'], '12');
  });

  test('current and upcoming catalogs use distinct live endpoints', () async {
    await repository.getThisSeason();
    expect(http.calls.last.path, contains('/seasons/now'));
    await repository.getUpcoming();
    expect(http.calls.last.path, contains('/seasons/upcoming'));
  });

  test('trending and popular use distinct provider rankings', () async {
    await repository.getTrending();
    expect(http.calls.last.queryParameters['filter'], 'favorite');
    await repository.getPopular();
    expect(http.calls.last.queryParameters['filter'], 'bypopularity');
  });

  test('trending popular top and airing all succeed', () async {
    expect((await repository.getTrending()).isSuccess, isTrue);
    expect((await repository.getPopular()).isSuccess, isTrue);
    expect((await repository.getTop()).isSuccess, isTrue);
    expect((await repository.getAiring()).isSuccess, isTrue);
    expect((await repository.getThisSeason()).isSuccess, isTrue);
    expect((await repository.getUpcoming()).isSuccess, isTrue);
  });

  test('genre and season lists succeed', () async {
    expect((await repository.getGenres()).valueOrNull!.single.name, 'Action');
    expect((await repository.getByGenre('1')).isSuccess, isTrue);
    expect((await repository.getAvailableSeasons()).valueOrNull!.first.year, 2026);
    expect(
      (await repository.getBySeason(year: 2026, season: (await repository.getAvailableSeasons()).valueOrNull!.first.seasons.first)).isSuccess,
      isTrue,
    );
  });

  test('404 becomes NotFoundError', () async {
    http.responses.clear();
    final result = await repository.getAnimeDetails('missing');
    expect(result.failureOrNull, isA<NotFoundError>());
  });

  test('429 becomes RateLimitedError', () async {
    http.responses['/anime'] = const AnimeHttpResponse(
      statusCode: 429,
      body: '{}',
      headers: <String, String>{'retry-after': '2'},
    );
    final result = await repository.searchAnime('naruto');
    expect(result.failureOrNull, isA<RateLimitedError>());
  });

  test('server error becomes UnavailableError', () async {
    http.responses['/anime'] = const AnimeHttpResponse(
      statusCode: 503,
      body: '{}',
    );
    final result = await repository.searchAnime('naruto');
    expect(result.failureOrNull, isA<UnavailableError>());
  });

  test('malformed JSON becomes MalformedDataError', () async {
    http.responses['/full'] = const AnimeHttpResponse(
      statusCode: 200,
      body: 'not-json',
    );
    final result = await repository.getAnimeDetails('1');
    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('timeout becomes TimeoutError', () async {
    http.throwError = TimeoutException('timeout');
    http.alwaysThrow = true;
    final result = await repository.getTop();
    expect(result.failureOrNull, isA<TimeoutError>());
  });

  test('empty search query does not hit the network', () async {
    final result = await repository.searchAnime('  ');
    expect(result.valueOrNull!.items, isEmpty);
    expect(http.calls, isEmpty);
  });

  test('search applies genre, type, season, and sort filters', () async {
    final result = await repository.searchAnime(
      'frieren',
      filter: const AnimeSearchFilter(
        genreId: '1',
        type: AnimeTypeFilter.tv,
        season: AnimeSeason.fall,
        year: 2023,
        sort: AnimeSearchSort.title,
      ),
    );
    expect(result.isSuccess, isTrue);
    final query = http.calls.single.queryParameters;
    expect(query['q'], 'frieren');
    expect(query['genres'], '1');
    expect(query['type'], 'TV');
    expect(query['start_date'], '2023-10-01');
    expect(query['end_date'], '2023-12-31');
    expect(query['order_by'], 'title');
    expect(query['sort'], 'asc');
  });

  test('text search forwards season and year as date bounds', () async {
    await repository.searchAnime(
      'frieren',
      filter: const AnimeSearchFilter(
        season: AnimeSeason.fall,
        year: 2023,
      ),
    );
    final query = http.calls.single.queryParameters;
    expect(query['q'], 'frieren');
    expect(query['start_date'], '2023-10-01');
    expect(query['end_date'], '2023-12-31');
  });

  test('season-only search uses the seasons endpoint', () async {
    final result = await repository.searchAnime(
      '',
      filter: const AnimeSearchFilter(
        season: AnimeSeason.winter,
        year: 2026,
      ),
    );
    expect(result.isSuccess, isTrue);
    expect(http.calls.single.path, contains('/seasons/2026/winter'));
    expect(http.calls.single.queryParameters.containsKey('q'), isFalse);
  });

  test('genre-only search uses the genre catalog endpoint', () async {
    final result = await repository.searchAnime(
      '',
      filter: const AnimeSearchFilter(genreId: '1'),
    );
    expect(result.isSuccess, isTrue);
    expect(http.calls.single.queryParameters['genres'], '1');
    expect(http.calls.single.queryParameters.containsKey('q'), isFalse);
  });

  test('type-only search hits the anime index', () async {
    final result = await repository.searchAnime(
      '',
      filter: const AnimeSearchFilter(type: AnimeTypeFilter.movie),
    );
    expect(result.isSuccess, isTrue);
    expect(http.calls.single.queryParameters['type'], 'Movie');
    expect(http.calls.single.queryParameters.containsKey('q'), isFalse);
  });

  test('Jikan declines AniList-native summary IDs for provider failover', () async {
    final result = await repository.getAnimeSummaries(<String>['anilist:987']);

    expect(result.failureOrNull, isA<UnavailableError>());
    expect(http.calls, isEmpty);
  });

  test('malformed Jikan page data is returned as a failure', () async {
    http.responses['/top/anime'] = const AnimeHttpResponse(
      statusCode: 200,
      body: '{"pagination":{},"data":"not-a-list"}',
    );

    final result = await repository.getPopular();

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('missing Jikan pagination metadata is a malformed page', () async {
    http.responses['/top/anime'] = const AnimeHttpResponse(
      statusCode: 200,
      body: '{"data":[]}',
    );

    final result = await repository.getPopular();

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('malformed Jikan detail record is not reported as not found', () async {
    http.responses['anime/52991/full'] = const AnimeHttpResponse(
      statusCode: 200,
      body: '{"data":{"mal_id":0,"title":"Missing canonical ID"}}',
    );

    final result = await repository.getAnimeDetails('52991');

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('Jikan page with no valid records is not an empty success', () async {
    http.responses['/top/anime'] = const AnimeHttpResponse(
      statusCode: 200,
      body: '{"pagination":{},"data":[{"mal_id":0},{"title":"missing id"}]}',
    );

    final result = await repository.getPopular();

    expect(result.failureOrNull, isA<MalformedDataError>());
  });

  test('character full profile maps about and kanji', () async {
    http.responses['characters/10/full'] = const AnimeHttpResponse(
      statusCode: 200,
      body:
          '{"data":{"mal_id":10,"name":"Frieren","name_kanji":"フリーレン","about":"An elf mage.","nicknames":["Frieren"],"favorites":9,"images":{"jpg":{"image_url":"https://example.test/char.jpg"}}}}',
    );
    final result = await repository.getCharacterDetails('10');
    expect(result.valueOrNull!.about, 'An elf mage.');
    expect(result.valueOrNull!.nameKanji, 'フリーレン');
  });
}
