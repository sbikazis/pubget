import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/loading/loading_state.dart';
import '../models/anime_list_models.dart';
import '../models/anime_models.dart';
import '../models/anime_rating_models.dart';
import 'anime_hub_social_provider.dart';
import '../repositories/anime_repository.dart';

final class AnimeRecommendationProvider extends ChangeNotifier {
  AnimeRecommendationProvider({
    required AnimeHubSocialProvider social,
    required AnimeRepository repository,
    required String userId,
    Future<AnimeRecommendationSignals> Function(String userId)? loadSignals,
  }) : _social = social,
       _repository = repository,
       _loadSignals = loadSignals,
       _userId = userId;

  final AnimeHubSocialProvider _social;
  final AnimeRepository _repository;
  final Future<AnimeRecommendationSignals> Function(String userId)? _loadSignals;
  String _userId;
  int _generation = 0;
  bool _disposed = false;
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  List<AnimeRecommendation> _recommendations = const <AnimeRecommendation>[];

  LoadingState get state => _state;
  Failure? get failure => _failure;
  List<AnimeRecommendation> get recommendations =>
      List<AnimeRecommendation>.unmodifiable(_recommendations);

  void bindUser(String userId) {
    if (_userId == userId) return;
    _userId = userId;
    _generation++;
    _recommendations = const <AnimeRecommendation>[];
    _failure = null;
    final boundUserId = _userId;
    final generation = _generation;
    _state = boundUserId.isEmpty ? LoadingState.empty : LoadingState.initial;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_isCurrent(generation, boundUserId)) return;
      _safeNotify();
      if (boundUserId.isNotEmpty) unawaited(load());
    });
  }

  Future<void> load() async {
    final generation = ++_generation;
    final userId = _userId;
    if (userId.isEmpty) {
      _recommendations = const <AnimeRecommendation>[];
      _failure = null;
      _state = LoadingState.empty;
      _safeNotify();
      return;
    }
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();

    try {
      await _social.loadUser(userId);
      if (!_isCurrent(generation, userId)) return;

      final userLists = _social.userList;
      final userRatings = _social.userRatings;
      final signals = await _readSignals(userId);
      if (!_isCurrent(generation, userId)) return;

      // Bound every source independently so a large social graph cannot turn
      // the Community tab into an unbounded series of catalog requests.
      final listAnimeIds = userLists.take(8).map((e) => e.animeId).toSet();
      final ratingAnimeIds = userRatings.take(8).map((e) => e.animeId).toSet();
      final profileFavoriteIds = signals.profileFavoriteAnimeIds.take(8).toSet();
      final kirariAnimeIds = signals.kirariAnimeIds.take(8).toSet();
      final groupAnimeIds = signals.groupAnimeIds.take(8).toSet();
      final eventAnimeIds = signals.eventAnimeIds.take(8).toSet();
      final allUserAnimeIds = <String>{
        ...listAnimeIds,
        ...ratingAnimeIds,
        ...profileFavoriteIds,
        ...kirariAnimeIds,
        ...groupAnimeIds,
        ...eventAnimeIds,
      };

      final animeDetails = await _fetchAnimeDetails(
        allUserAnimeIds,
        isCurrent: () => _isCurrent(generation, userId),
      );
      if (!_isCurrent(generation, userId)) return;

      final favoriteGenres = <String>{
        ..._extractFavoriteGenres(userLists, animeDetails),
        ..._extractGenres(profileFavoriteIds, animeDetails),
      };
      final ratedGenres = _extractRatedGenres(userRatings, animeDetails);
      final socialGenres = _extractGenres(
        <String>{...kirariAnimeIds, ...groupAnimeIds, ...eventAnimeIds},
        animeDetails,
      );

      final candidateResult = await _repository.getPopular(limit: 50);
      if (!_isCurrent(generation, userId)) return;
      final candidates = candidateResult.fold(
        onSuccess: (page) => page.items,
        onFailure: (failure) {
          _failure = failure;
          _state = failure is NetworkError
              ? LoadingState.offline
              : LoadingState.error;
          return <Anime>[];
        },
      );
      if (_failure != null) {
        _recommendations = const <AnimeRecommendation>[];
        _safeNotify();
        return;
      }

      final ratedAnimeIds = userRatings.map((rating) => rating.animeId).toSet();
      final scored = <AnimeRecommendation>[];
      for (final anime in candidates) {
        if (userLists.any((e) => e.animeId == anime.id) ||
            ratedAnimeIds.contains(anime.id) ||
            profileFavoriteIds.contains(anime.id)) {
          continue;
        }

        final score = _scoreAnime(
          anime,
          favoriteGenres,
          ratedGenres,
          socialGenres,
        );
        if (score > 0) {
          scored.add(AnimeRecommendation(anime: anime, score: score));
        }
      }

      scored.sort((a, b) => b.score.compareTo(a.score));
      _recommendations = scored.take(20).toList(growable: false);
      _state = LoadingState.loaded;
    } on Object catch (error) {
      if (!_isCurrent(generation, userId)) return;
      _failure = mapFirebaseFailure(error);
      _state = LoadingState.error;
    }
    if (_isCurrent(generation, userId)) _safeNotify();
  }

  Future<Map<String, Anime>> _fetchAnimeDetails(
    Set<String> animeIds, {
    required bool Function() isCurrent,
  }) async {
    if (animeIds.isEmpty) return <String, Anime>{};
    final details = <String, Anime>{};
    // Fetch in batches of 10 to avoid rate limits
    final batches = <List<String>>[];
    final buffer = <String>[];
    for (final id in animeIds) {
      buffer.add(id);
      if (buffer.length >= 10) {
        batches.add(List.from(buffer));
        buffer.clear();
      }
    }
    if (buffer.isNotEmpty) batches.add(buffer);

    for (final batch in batches) {
      if (!isCurrent()) return details;
      final results = await Future.wait([
        for (final id in batch) _repository.getAnimeDetails(id),
      ]);
      if (!isCurrent()) return details;
      for (final (index, result) in results.indexed) {
        final id = batch[index];
        result.fold(
          onSuccess: (anime) => details[id] = anime,
          onFailure: (_) {},
        );
      }
      // Small delay between batches to be respectful to the API
      if (batches.length > 1) await Future.delayed(const Duration(milliseconds: 200));
      if (!isCurrent()) return details;
    }
    return details;
  }

  bool _isCurrent(int generation, String userId) =>
      !_disposed && generation == _generation && userId == _userId;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _generation++;
    super.dispose();
  }

  Set<String> _extractFavoriteGenres(
    List<AnimeListEntry> lists,
    Map<String, Anime> animeDetails,
  ) {
    final genres = <String>{};
    for (final entry in lists) {
      if (entry.rating != null && entry.rating! >= 8) {
        // Consider high-rated entries as "favorites"
        final anime = animeDetails[entry.animeId];
        if (anime != null) {
          for (final genre in anime.genres) {
            genres.add(genre.name);
          }
        }
      }
    }
    return genres;
  }

  Set<String> _extractGenres(
    Set<String> animeIds,
    Map<String, Anime> animeDetails,
  ) {
    final genres = <String>{};
    for (final id in animeIds) {
      final anime = animeDetails[id];
      if (anime == null) continue;
      for (final genre in anime.genres) {
        genres.add(genre.name);
      }
    }
    return genres;
  }

  Future<AnimeRecommendationSignals> _readSignals(String userId) async {
    final loader = _loadSignals;
    if (loader == null) return const AnimeRecommendationSignals();
    try {
      return await loader(userId);
    } on Object {
      // Recommendations remain usable from list/rating signals if a connected
      // social domain is temporarily unavailable.
      return const AnimeRecommendationSignals();
    }
  }

  Set<String> _extractRatedGenres(
    List<AnimeReview> ratings,
    Map<String, Anime> animeDetails,
  ) {
    final genres = <String>{};
    for (final rating in ratings) {
      if (rating.overall >= 7) {
        final anime = animeDetails[rating.animeId];
        if (anime != null) {
          for (final genre in anime.genres) {
            genres.add(genre.name);
          }
        }
      }
    }
    return genres;
  }

  int _scoreAnime(
    Anime anime,
    Set<String> favoriteGenres,
    Set<String> ratedGenres,
    Set<String> socialGenres,
  ) {
    var score = 0;
    final animeGenres = anime.genres.map((g) => g.name).toSet();

    score += animeGenres.intersection(favoriteGenres).length * 16;
    score += animeGenres.intersection(ratedGenres).length * 11;
    score += animeGenres.intersection(socialGenres).length * 8;

    if (anime.score != null && anime.score! > 0) {
      score += (anime.score! * 2).round();
    }

    // Bonus for highly rated by community
    if (anime.popularity != null && anime.popularity! < 1000) {
      score += 5;
    }

    return score;
  }
}

final class AnimeRecommendation {
  const AnimeRecommendation({
    required this.anime,
    required this.score,
  });

  final Anime anime;
  final int score;
}
/// Real, account-scoped recommendation inputs collected from existing domains.
/// IDs remain canonical catalog IDs; no popularity or interaction values are
/// fabricated client-side.
final class AnimeRecommendationSignals {
  const AnimeRecommendationSignals({
    this.profileFavoriteAnimeIds = const <String>[],
    this.kirariAnimeIds = const <String>[],
    this.groupAnimeIds = const <String>[],
    this.eventAnimeIds = const <String>[],
  });

  final List<String> profileFavoriteAnimeIds;
  final List<String> kirariAnimeIds;
  final List<String> groupAnimeIds;
  final List<String> eventAnimeIds;
}
