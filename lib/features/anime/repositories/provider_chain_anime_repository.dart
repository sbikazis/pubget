import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../models/anime_models.dart';
import 'anime_repository.dart';

/// The provider that actually answered the most recent catalog request.
enum AnimeProviderStatus { primary, secondary, unavailable }

/// Tries a list of [AnimeRepository] providers in order. A permanent failure
/// (not found, invalid request, permission) is returned immediately; a
/// transient provider failure (timeout, network, rate limit, outage, malformed
/// payload) falls through to the next provider so the hub keeps working when
/// the primary catalog source is down. The active status is exposed through
/// [status] so the UI can hint that the backup provider is serving data.
final class ProviderChainAnimeRepository implements AnimeRepository {
  ProviderChainAnimeRepository({
    required List<AnimeRepository> providers,
    ValueNotifier<AnimeProviderStatus>? status,
  }) : assert(providers.isNotEmpty),
       _providers = List<AnimeRepository>.unmodifiable(providers),
       status = status ?? ValueNotifier(AnimeProviderStatus.unavailable);

  final List<AnimeRepository> _providers;

  /// Shared with the DI layer when the UI needs to observe fallback state.
  final ValueNotifier<AnimeProviderStatus> status;

  Failure? get lastFailure => _lastFailure;
  Failure? _lastFailure;

  void dispose() => status.dispose();

  @override
  Future<Result<AnimePage>> searchAnime(
    String query, {
    int page = 1,
    int limit = 20,
    AnimeSearchFilter? filter,
  }) => _run(
    (provider) =>
        provider.searchAnime(query, page: page, limit: limit, filter: filter),
  );

  @override
  Future<Result<Anime>> getAnimeDetails(String id) =>
      _run(
        (provider) => provider.getAnimeDetails(id),
        fallbackOnNotFound: id.trim().startsWith('anilist:'),
      );

  @override
  Future<Result<AnimePage>> getTrending({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getTrending(page: page, limit: limit));

  @override
  Future<Result<AnimePage>> getPopular({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getPopular(page: page, limit: limit));

  @override
  Future<Result<AnimePage>> getTop({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getTop(page: page, limit: limit));

  @override
  Future<Result<AnimePage>> getAiring({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getAiring(page: page, limit: limit));

  @override
  Future<Result<AnimePage>> getUpcoming({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getUpcoming(page: page, limit: limit));

  @override
  Future<Result<AnimePage>> getThisSeason({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getThisSeason(page: page, limit: limit));

  @override
  Future<Result<AnimePage>> getLatest({int page = 1, int limit = 20}) =>
      _run((provider) => provider.getLatest(page: page, limit: limit));

  @override
  Future<Result<List<AnimeCharacter>>> getCharacters(String animeId) =>
      _run(
        (provider) => provider.getCharacters(animeId),
        fallbackOnNotFound: animeId.trim().startsWith('anilist:'),
      );

  @override
  Future<Result<List<AnimeStaff>>> getStaff(String animeId) =>
      _run(
        (provider) => provider.getStaff(animeId),
        fallbackOnNotFound: animeId.trim().startsWith('anilist:'),
      );

  @override
  Future<Result<List<Anime>>> getAnimeSummaries(
    List<String> ids, {
    int chunkSize = 100,
  }) =>
      _run((provider) => provider.getAnimeSummaries(ids, chunkSize: chunkSize));

  @override
  Future<Result<AnimeCharacter>> getCharacterDetails(String characterId) =>
      _run(
        (provider) => provider.getCharacterDetails(characterId),
        fallbackOnNotFound: true,
      );

  @override
  Future<Result<List<AnimeGenre>>> getGenres() =>
      _run((provider) => provider.getGenres());

  @override
  Future<Result<AnimePage>> getByGenre(
    String genreId, {
    int page = 1,
    int limit = 20,
  }) => _run(
    (provider) => provider.getByGenre(genreId, page: page, limit: limit),
  );

  @override
  Future<Result<List<AnimeStudio>>> getStudios({int limit = 25}) =>
      _run((provider) => provider.getStudios(limit: limit));

  @override
  Future<Result<AnimePage>> getByStudio(
    String studioId, {
    int page = 1,
    int limit = 20,
  }) => _run(
    (provider) => provider.getByStudio(studioId, page: page, limit: limit),
  );

  @override
  Future<Result<List<AnimeSeasonYear>>> getAvailableSeasons() =>
      _run((provider) => provider.getAvailableSeasons());

  @override
  Future<Result<AnimePage>> getBySeason({
    required int year,
    required AnimeSeason season,
    int page = 1,
    int limit = 20,
  }) => _run(
    (provider) => provider.getBySeason(
      year: year,
      season: season,
      page: page,
      limit: limit,
    ),
  );

  Future<Result<T>> _run<T>(
    Future<Result<T>> Function(AnimeRepository provider) call, {
    bool fallbackOnNotFound = false,
  }) async {
    Failure? lastFailure;
    Result<T>? lastResult;

    for (var index = 0; index < _providers.length; index++) {
      try {
        final result = await call(_providers[index]);
        if (result is Success<T>) {
          _recordSuccess(index, lastFailure);
          return result;
        }
        if (result is FailureResult<T>) {
          lastResult = result;
          if (shouldFallbackToBackupProvider(result.failure) ||
              (fallbackOnNotFound && result.failure is NotFoundError)) {
            lastFailure = result.failure;
            _lastFailure = lastFailure;
            continue;
          }
          _recordFailure(result.failure);
          return result;
        }
        _recordFailure(const UnavailableError());
        return result;
      } on Object catch (error) {
        final mapped = error is Failure
            ? error
            : const UnknownError('Unable to load anime right now.');
        lastFailure = mapped;
        // Keep the most recent provider's failure. A later provider may throw
        // after an earlier provider returned a transient FailureResult.
        lastResult = FailureResult<T>(mapped);
        _lastFailure = mapped;
      }
    }

    final failure = lastFailure ?? const UnavailableError();
    _recordFailure(failure);
    return lastResult ?? FailureResult<T>(failure);
  }

  void _recordSuccess(int providerIndex, Failure? previousFailure) {
    _lastFailure = providerIndex == 0 ? null : previousFailure;
    final next = providerIndex == 0
        ? AnimeProviderStatus.primary
        : AnimeProviderStatus.secondary;
    if (status.value != next) status.value = next;
  }

  void _recordFailure(Failure failure) {
    _lastFailure = failure;
    if (status.value != AnimeProviderStatus.unavailable) {
      status.value = AnimeProviderStatus.unavailable;
    }
  }
}

/// A transient provider failure (outage, network, rate limit, malformed
/// data) is worth retrying against the backup provider. Permanent client-side
/// failures (not found, invalid request, permission) are returned as-is.
bool shouldFallbackToBackupProvider(Failure failure) {
  return failure is TimeoutError ||
      failure is NetworkError ||
      failure is UnavailableError ||
      failure is RateLimitedError ||
      failure is UnknownError ||
      failure is MalformedDataError;
}
