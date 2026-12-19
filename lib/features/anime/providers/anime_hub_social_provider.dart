import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/anime_list_models.dart';
import '../models/anime_rating_models.dart';
import '../repositories/anime_hub_social_repository.dart';

final class AnimeHubSocialProvider extends ChangeNotifier {
  AnimeHubSocialProvider({required AnimeHubSocialRepository repository})
    : _repository = repository;

  final AnimeHubSocialRepository _repository;
  bool _disposed = false;

  AnimeCommunityStats? _stats;
  final Map<String, AnimeCommunityStats> _statsById =
      <String, AnimeCommunityStats>{};
  AnimeReview? _myRating;
  List<AnimeReview> _reviews = const <AnimeReview>[];
  LoadingState _animeState = LoadingState.initial;
  Failure? _animeFailure;
  bool _saving = false;
  String? _animeId;

  List<AnimeCommunityStats> _topRated = const <AnimeCommunityStats>[];
  LoadingState _topState = LoadingState.initial;
  Failure? _topFailure;

  List<AnimeCommunityStats> _mostListed = const <AnimeCommunityStats>[];
  LoadingState _mostListedState = LoadingState.initial;
  Failure? _mostListedFailure;

  final Set<String> _statsFetching = <String>{};

  List<CharacterCommunityStats> _popularCharacters =
      const <CharacterCommunityStats>[];
  LoadingState _charactersState = LoadingState.initial;
  Failure? _charactersFailure;

  List<AnimeReview> _userRatings = const <AnimeReview>[];
  List<AnimeListEntry> _userList = const <AnimeListEntry>[];
  List<AnimeCustomList> _userCustomLists = const <AnimeCustomList>[];
  List<CharacterFavorite> _userCharacters = const <CharacterFavorite>[];
  LoadingState _userState = LoadingState.initial;
  Failure? _userFailure;
  String? _userId;

  final Map<String, List<CharacterDiscussion>> _discussions =
      <String, List<CharacterDiscussion>>{};
  LoadingState _discussionState = LoadingState.initial;
  Failure? _discussionFailure;
  String? _discussionCharacterId;

  AnimeCommunityStats? get stats => _stats;

  AnimeCommunityStats? statsFor(String animeId) {
    final id = animeId.trim();
    if (id.isEmpty) return null;
    if (_stats?.animeId == id) return _stats;
    return _statsById[id];
  }

  AnimeReview? get myRating => _myRating;
  List<AnimeReview> get reviews => _reviews;
  LoadingState get animeState => _animeState;
  Failure? get animeFailure => _animeFailure;
  bool get saving => _saving;

  List<AnimeCommunityStats> get topRated => _topRated;
  LoadingState get topState => _topState;
  Failure? get topFailure => _topFailure;

  List<AnimeCommunityStats> get mostListed => _mostListed;
  LoadingState get mostListedState => _mostListedState;
  Failure? get mostListedFailure => _mostListedFailure;

  List<CharacterCommunityStats> get popularCharacters => _popularCharacters;
  LoadingState get popularCharactersState => _charactersState;
  Failure? get popularCharactersFailure => _charactersFailure;

  List<AnimeReview> get userRatings => _userRatings;
  List<AnimeListEntry> get userList => _userList;
  List<AnimeCustomList> get userCustomLists => _userCustomLists;
  List<CharacterFavorite> get userCharacters => _userCharacters;
  LoadingState get userState => _userState;
  Failure? get userFailure => _userFailure;

  List<CharacterDiscussion> get discussions =>
      _discussions[_discussionCharacterId] ?? const <CharacterDiscussion>[];
  LoadingState get discussionState => _discussionState;
  Failure? get discussionFailure => _discussionFailure;

  Future<void> loadAnime(String animeId) async {
    _animeId = animeId;
    _animeState = LoadingState.loading;
    _animeFailure = null;
    _safeNotify();
    final statsFuture = _safe(() => _repository.getAnimeStats(animeId));
    final mineFuture = _safe(() => _repository.getMyRating(animeId));
    final reviewsFuture = _safe(() => _repository.listReviews(animeId));
    final stats = await statsFuture;
    final mine = await mineFuture;
    final reviews = await reviewsFuture;
    if (_disposed || _animeId != animeId) return;
    _stats = stats.valueOrNull;
    final loaded = _stats;
    if (loaded != null) _statsById[loaded.animeId] = loaded;
    _myRating = mine.valueOrNull;
    _reviews = reviews.valueOrNull ?? const <AnimeReview>[];
    _animeFailure =
        stats.failureOrNull ?? mine.failureOrNull ?? reviews.failureOrNull;
    _animeState = stats.failureOrNull != null &&
            mine.failureOrNull != null &&
            reviews.failureOrNull != null
        ? _stateFor(_animeFailure!)
        : LoadingState.loaded;
    _safeNotify();
  }

  Future<Result<void>> saveRating({
    required AnimeCriteriaScores criteria,
    required String title,
    String? imageUrl,
    String comment = '',
  }) async {
    final animeId = _animeId;
    if (animeId == null) {
      return const FailureResult(ValidationError('Anime is required.'));
    }
    _saving = true;
    _safeNotify();
    final result = await _safe(
      () => _repository.upsertRating(
        animeId: animeId,
        criteria: criteria,
        title: title,
        imageUrl: imageUrl,
        comment: comment,
      ),
    );
    if (_disposed) return _asVoid(result);
    result.fold(
      onSuccess: (review) {
        _myRating = review;
        _reviews = <AnimeReview>[
          review,
          ..._reviews.where((item) => item.userId != review.userId),
        ];
      },
      onFailure: (failure) => _animeFailure = failure,
    );
    _saving = false;
    await loadAnime(animeId);
    return _asVoid(result);
  }

  Future<Result<void>> reportReview({
    required String targetUserId,
    required String reason,
  }) async {
    final animeId = _animeId;
    if (animeId == null) {
      return const FailureResult(ValidationError('Anime is required.'));
    }
    return _safe(
      () => _repository.reportReview(
        animeId: animeId,
        targetUserId: targetUserId,
        reason: reason,
      ),
    );
  }

  /// Reports the currently open anime from the More menu.
  Future<Result<void>> reportAnime({
    required String reason,
    String details = '',
  }) async {
    final animeId = _animeId;
    if (animeId == null) {
      return const FailureResult(ValidationError('Anime is required.'));
    }
    return _safe(
      () => _repository.reportAnime(
        animeId: animeId,
        reason: reason,
        details: details,
      ),
    );
  }

  Future<void> loadTopRated() async {
    _topState = LoadingState.loading;
    _safeNotify();
    final result = await _safe(() => _repository.listTopRated());
    if (_disposed) return;
    result.fold(
      onSuccess: (items) {
        _topRated = items;
        for (final item in items) {
          _statsById[item.animeId] = item;
        }
        _topState = items.isEmpty ? LoadingState.empty : LoadingState.loaded;
        _topFailure = null;
      },
      onFailure: (failure) {
        _topFailure = failure;
        _topState = _topRated.isEmpty
            ? LoadingState.error
            : LoadingState.loaded;
      },
    );
    _safeNotify();
  }

  Future<void> loadMostListed() async {
    _mostListedState = LoadingState.loading;
    _safeNotify();
    final result = await _safe(() => _repository.listMostListed());
    if (_disposed) return;
    result.fold(
      onSuccess: (items) {
        _mostListed = items;
        for (final item in items) {
          _statsById[item.animeId] = item;
        }
        _mostListedState = items.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
        _mostListedFailure = null;
      },
      onFailure: (failure) {
        _mostListedFailure = failure;
        _mostListedState = _mostListed.isEmpty
            ? LoadingState.error
            : LoadingState.loaded;
      },
    );
    _safeNotify();
  }

  Future<void> loadPopularCharacters() async {
    _charactersState = LoadingState.loading;
    _safeNotify();
    final result = await _safe(() => _repository.listPopularCharacters());
    if (_disposed) return;
    result.fold(
      onSuccess: (items) {
        _popularCharacters = items;
        _charactersState = items.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
        _charactersFailure = null;
      },
      onFailure: (failure) {
        _charactersFailure = failure;
        _charactersState = _popularCharacters.isEmpty
            ? LoadingState.error
            : LoadingState.loaded;
      },
    );
    _safeNotify();
  }

  /// Backs discovery grids with real community aggregates: one batched read for
  /// the titles currently on screen, cached in the same map `statsFor` consults.
  /// Ids that already have stats, or that a fetch is already in flight for, are
  /// skipped so scrolling pages stay one request per unseen title.
  Future<void> loadStatsFor(List<String> animeIds) async {
    final missing = <String>[
      for (final raw in animeIds)
        if (raw.trim().isNotEmpty &&
            !_statsById.containsKey(raw.trim()) &&
            _statsFetching.add(raw.trim()))
          raw.trim(),
    ];
    if (missing.isEmpty) return;
    final result = await _safe(() => _repository.getAnimeCommunityStats(missing));
    for (final id in missing) {
      _statsFetching.remove(id);
    }
    if (_disposed) return;
    var changed = false;
    result.fold(
      onSuccess: (items) {
        for (final item in items) {
          if (item.animeId.isEmpty) continue;
          _statsById[item.animeId] = item;
          if (_stats?.animeId == item.animeId) _stats = item;
          changed = true;
        }
      },
      onFailure: (_) {},
    );
    if (changed) _safeNotify();
  }

  Future<CharacterCommunityStats?> characterStats(String characterId) async {
    final result = await _safe(() => _repository.getCharacterStats(characterId));
    return result.valueOrNull;
  }

  Future<void> loadUser(String userId) async {
    _userId = userId;
    _userState = LoadingState.loading;
    _safeNotify();
    final ratingsFuture = _safe(() => _repository.listUserRatings(userId));
    final listFuture = _safe(() => _repository.listUserAnimeList(userId));
    final customsFuture = _safe(
      () => _repository.listUserCustomAnimeLists(userId),
    );
    final charactersFuture = _safe(
      () => _repository.listUserCharacterFavorites(userId),
    );
    final ratings = await ratingsFuture;
    final list = await listFuture;
    final customs = await customsFuture;
    final characters = await charactersFuture;
    if (_disposed || _userId != userId) return;
    _userRatings = ratings.valueOrNull ?? const <AnimeReview>[];
    _userList = list.valueOrNull ?? const <AnimeListEntry>[];
    _userCustomLists = customs.valueOrNull ?? const <AnimeCustomList>[];
    _userCharacters = characters.valueOrNull ?? const <CharacterFavorite>[];
    _userFailure =
        ratings.failureOrNull ??
        list.failureOrNull ??
        customs.failureOrNull ??
        characters.failureOrNull;
    _userState = ratings.failureOrNull != null &&
            list.failureOrNull != null &&
            customs.failureOrNull != null &&
            characters.failureOrNull != null
        ? _stateFor(_userFailure!)
        : LoadingState.loaded;
    _safeNotify();
  }

  Future<void> loadCharacterDiscussion(
    String characterId, {
    bool refresh = false,
  }) async {
    final id = characterId.trim();
    if (id.isEmpty) {
      _discussionState = LoadingState.empty;
      _safeNotify();
      return;
    }
    _discussionCharacterId = id;
    final cached = _discussions[id];
    if (!refresh && cached != null) {
      _discussionState = cached.isEmpty
          ? LoadingState.empty
          : LoadingState.loaded;
      _safeNotify();
      return;
    }
    _discussionState = LoadingState.loading;
    _discussionFailure = null;
    _safeNotify();
    final result = await _safe(() => _repository.listCharacterDiscussions(id));
    if (_disposed || _discussionCharacterId != id) return;
    result.fold(
      onSuccess: (items) {
        _discussions[id] = items;
        _discussionState = items.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
        _discussionFailure = null;
      },
      onFailure: (failure) {
        _discussionFailure = failure;
        _discussionState = cached == null
            ? LoadingState.error
            : LoadingState.offline;
      },
    );
    _safeNotify();
  }

  Future<Result<void>> postCharacterDiscussion({
    required String characterId,
    required String text,
  }) async {
    _saving = true;
    _safeNotify();
    final result = await _safe(
      () => _repository.postCharacterDiscussion(
        characterId: characterId,
        text: text,
      ),
    );
    if (_disposed) return _asVoid(result);
    result.fold(
      onSuccess: (post) {
        final current =
            _discussions[characterId] ?? const <CharacterDiscussion>[];
        _discussions[characterId] = <CharacterDiscussion>[post, ...current];
        _discussionState = LoadingState.loaded;
        _discussionFailure = null;
      },
      onFailure: (failure) => _discussionFailure = failure,
    );
    _saving = false;
    _safeNotify();
    return _asVoid(result);
  }

  Future<Result<void>> deleteCharacterDiscussion({
    required String characterId,
    required String postId,
  }) async {
    final result = await _safe(
      () => _repository.deleteCharacterDiscussion(
        characterId: characterId,
        postId: postId,
      ),
    );
    if (_disposed) return _asVoid(result);
    if (result.isSuccess) {
      final current =
          _discussions[characterId] ?? const <CharacterDiscussion>[];
      _discussions[characterId] = current
          .where((post) => post.id != postId)
          .toList(growable: false);
      if (_discussions[characterId]!.isEmpty) {
        _discussionState = LoadingState.empty;
      }
    }
    _safeNotify();
    return _asVoid(result);
  }

  Result<void> _asVoid<T>(Result<T> result) {
    return result.fold(
      onSuccess: (_) => const Success<void>(null),
      onFailure: FailureResult<void>.new,
    );
  }

  Future<Result<T>> _safe<T>(
    Future<Result<T>> Function() action,
  ) async {
    try {
      return await action();
    } on Object catch (error) {
      return FailureResult<T>(
        mapFirebaseFailure(error, message: 'Anime Hub data could not be loaded.'),
      );
    }
  }

  LoadingState _stateFor(Failure failure) => switch (failure) {
    NetworkError() || TimeoutError() => LoadingState.offline,
    _ => LoadingState.error,
  };

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

AnimeHubSocialProvider? maybeAnimeHubSocial(
  BuildContext context, {
  bool listen = true,
}) {
  try {
    return Provider.of<AnimeHubSocialProvider>(context, listen: listen);
  } on ProviderNotFoundException {
    return null;
  }
}
