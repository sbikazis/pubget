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
  int _animeGeneration = 0;
  int _userGeneration = 0;
  int _discussionGeneration = 0;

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
  LoadingState _userRatingsState = LoadingState.initial;
  Failure? _userRatingsFailure;
  LoadingState _userListState = LoadingState.initial;
  Failure? _userListFailure;
  LoadingState _userCustomListsState = LoadingState.initial;
  Failure? _userCustomListsFailure;
  LoadingState _userCharactersState = LoadingState.initial;
  Failure? _userCharactersFailure;
  String? _userId;
  String? _boundUserId;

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

  /// Invalidates user-scoped work when authentication changes. This method
  /// intentionally does not notify during ProxyProvider updates; AuthProvider
  /// already drives the dependent widget rebuild.
  void bindUser(String? userId) {
    if (_boundUserId == userId) return;
    _boundUserId = userId;
    _userId = userId;
    _userGeneration += 1;
    _animeGeneration += 1;
    _saving = false;
    _myRating = null;
    _discussionFailure = null;
    _userRatings = const <AnimeReview>[];
    _userList = const <AnimeListEntry>[];
    _userCustomLists = const <AnimeCustomList>[];
    _userCharacters = const <CharacterFavorite>[];
    _userState = LoadingState.initial;
    _userRatingsState = LoadingState.initial;
    _userListState = LoadingState.initial;
    _userCustomListsState = LoadingState.initial;
    _userCharactersState = LoadingState.initial;
    _userFailure = null;
    _userRatingsFailure = null;
    _userListFailure = null;
    _userCustomListsFailure = null;
    _userCharactersFailure = null;
  }

  List<AnimeReview> get userRatings => _userRatings;
  List<AnimeListEntry> get userList => _userList;
  List<AnimeCustomList> get userCustomLists => _userCustomLists;
  List<CharacterFavorite> get userCharacters => _userCharacters;
  LoadingState get userState => _userState;
  Failure? get userFailure => _userFailure;
  LoadingState get userRatingsState => _userRatingsState;
  Failure? get userRatingsFailure => _userRatingsFailure;
  LoadingState get userListState => _userListState;
  Failure? get userListFailure => _userListFailure;
  LoadingState get userCustomListsState => _userCustomListsState;
  Failure? get userCustomListsFailure => _userCustomListsFailure;
  LoadingState get userCharactersState => _userCharactersState;
  Failure? get userCharactersFailure => _userCharactersFailure;

  List<CharacterDiscussion> get discussions =>
      _discussions[_discussionCharacterId] ?? const <CharacterDiscussion>[];
  LoadingState get discussionState => _discussionState;
  Failure? get discussionFailure => _discussionFailure;

  Future<void> loadAnime(String animeId) async {
    final generation = ++_animeGeneration;
    if (_animeId != animeId) {
      _stats = null;
      _myRating = null;
      _reviews = const <AnimeReview>[];
    }
    _animeId = animeId;
    _saving = false;
    _animeState = LoadingState.loading;
    _animeFailure = null;
    _safeNotify();
    try {
      final values = await Future.wait<Object>([
        _repository.getAnimeStats(animeId),
        _repository.getMyRating(animeId),
        _repository.listReviews(animeId),
      ]);
      if (_disposed || generation != _animeGeneration || _animeId != animeId) {
        return;
      }
      final stats = values[0] as Result<AnimeCommunityStats?>;
      final mine = values[1] as Result<AnimeReview?>;
      final reviews = values[2] as Result<List<AnimeReview>>;
      _stats = stats.valueOrNull;
      final loaded = _stats;
      if (loaded != null) _statsById[loaded.animeId] = loaded;
      _myRating = mine.valueOrNull;
      _reviews = reviews.valueOrNull ?? const <AnimeReview>[];
      _animeFailure =
          stats.failureOrNull ?? mine.failureOrNull ?? reviews.failureOrNull;
      _animeState = _animeFailure != null && _stats == null && _reviews.isEmpty
          ? (_animeFailure is NetworkError
                ? LoadingState.offline
                : LoadingState.error)
          : LoadingState.loaded;
    } on Object catch (error) {
      if (_disposed || generation != _animeGeneration || _animeId != animeId) {
        return;
      }
      _animeFailure = mapFirebaseFailure(error);
      _animeState = _animeFailure is NetworkError
          ? LoadingState.offline
          : LoadingState.error;
    }
    if (!_disposed && generation == _animeGeneration) _safeNotify();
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
    final animeGeneration = _animeGeneration;
    final userGeneration = _userGeneration;
    final boundUserId = _boundUserId;
    _saving = true;
    _safeNotify();
    late final Result<AnimeReview> result;
    try {
      result = await _repository.upsertRating(
        animeId: animeId,
        criteria: criteria,
        title: title,
        imageUrl: imageUrl,
        comment: comment,
      );
    } on Object catch (error) {
      final failure = mapFirebaseFailure(error);
      if (!_disposed &&
          animeGeneration == _animeGeneration &&
          userGeneration == _userGeneration &&
          boundUserId == _boundUserId &&
          _animeId == animeId) {
        _animeFailure = failure;
        _saving = false;
        _safeNotify();
      }
      return FailureResult<void>(failure);
    }
    if (_disposed ||
        animeGeneration != _animeGeneration ||
        userGeneration != _userGeneration ||
        boundUserId != _boundUserId ||
        _animeId != animeId) {
      return _asVoid(result);
    }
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
    return _repository.reportReview(
      animeId: animeId,
      targetUserId: targetUserId,
      reason: reason,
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
    return _repository.reportAnime(
      animeId: animeId,
      reason: reason,
      details: details,
    );
  }

  Future<void> loadTopRated() async {
    _topState = LoadingState.loading;
    _safeNotify();
    try {
      final result = await _repository.listTopRated();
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
    } on Object catch (error) {
      if (_disposed) return;
      _topFailure = mapFirebaseFailure(error);
      _topState = _topRated.isEmpty ? LoadingState.error : LoadingState.loaded;
    }
    _safeNotify();
  }

  Future<void> loadMostListed() async {
    _mostListedState = LoadingState.loading;
    _safeNotify();
    try {
      final result = await _repository.listMostListed();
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
    } on Object catch (error) {
      if (_disposed) return;
      _mostListedFailure = mapFirebaseFailure(error);
      _mostListedState = _mostListed.isEmpty
          ? LoadingState.error
          : LoadingState.loaded;
    }
    _safeNotify();
  }

  Future<void> loadPopularCharacters() async {
    _charactersState = LoadingState.loading;
    _safeNotify();
    try {
      final result = await _repository.listPopularCharacters();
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
    } on Object catch (error) {
      if (_disposed) return;
      _charactersFailure = mapFirebaseFailure(error);
      _charactersState = _popularCharacters.isEmpty
          ? LoadingState.error
          : LoadingState.loaded;
    }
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
    var changed = false;
    try {
      final result = await _repository.getAnimeCommunityStats(missing);
      if (_disposed) return;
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
    } on Object {
      // Discovery cards remain usable with their catalog scores if enrichment
      // fails. Clearing the in-flight keys makes a later scroll/retry possible.
    } finally {
      for (final id in missing) {
        _statsFetching.remove(id);
      }
    }
    if (changed) _safeNotify();
  }

  Future<CharacterCommunityStats?> characterStats(String characterId) async {
    try {
      final result = await _repository.getCharacterStats(characterId);
      return result.valueOrNull;
    } on Object {
      return null;
    }
  }

  Future<void> loadUser(String userId) async {
    final generation = ++_userGeneration;
    if (_userId != userId) {
      _userRatings = const <AnimeReview>[];
      _userList = const <AnimeListEntry>[];
      _userCustomLists = const <AnimeCustomList>[];
      _userCharacters = const <CharacterFavorite>[];
    }
    _userId = userId;
    _userState = LoadingState.loading;
    _userRatingsState = LoadingState.loading;
    _userListState = LoadingState.loading;
    _userCustomListsState = LoadingState.loading;
    _userCharactersState = LoadingState.loading;
    _userFailure = null;
    _userRatingsFailure = null;
    _userListFailure = null;
    _userCustomListsFailure = null;
    _userCharactersFailure = null;
    _safeNotify();
    try {
      final values = await Future.wait<Object>([
        _repository.listUserRatings(userId),
        _repository.listUserAnimeList(userId),
        _repository.listUserCustomAnimeLists(userId),
        _repository.listUserCharacterFavorites(userId),
      ]);
      if (_disposed || generation != _userGeneration || _userId != userId) {
        return;
      }
      final ratings = values[0] as Result<List<AnimeReview>>;
      final list = values[1] as Result<List<AnimeListEntry>>;
      final customs = values[2] as Result<List<AnimeCustomList>>;
      final characters = values[3] as Result<List<CharacterFavorite>>;
      _userRatings = ratings.valueOrNull ?? const <AnimeReview>[];
      _userList = list.valueOrNull ?? const <AnimeListEntry>[];
      _userCustomLists = customs.valueOrNull ?? const <AnimeCustomList>[];
      _userCharacters = characters.valueOrNull ?? const <CharacterFavorite>[];
      _userRatingsFailure = ratings.failureOrNull;
      _userListFailure = list.failureOrNull;
      _userCustomListsFailure = customs.failureOrNull;
      _userCharactersFailure = characters.failureOrNull;
      _userRatingsState = _userResourceState(
        _userRatingsFailure,
        _userRatings.isNotEmpty,
      );
      _userListState = _userResourceState(
        _userListFailure,
        _userList.isNotEmpty,
      );
      _userCustomListsState = _userResourceState(
        _userCustomListsFailure,
        _userCustomLists.isNotEmpty,
      );
      _userCharactersState = _userResourceState(
        _userCharactersFailure,
        _userCharacters.isNotEmpty,
      );
      _userFailure = _userRatingsFailure ??
          _userListFailure ??
          _userCustomListsFailure ??
          _userCharactersFailure;
      final failures = <Failure?>[
        _userRatingsFailure,
        _userListFailure,
        _userCustomListsFailure,
        _userCharactersFailure,
      ];
      _userState = failures.every((failure) => failure != null)
          ? (_userFailure is NetworkError
                ? LoadingState.offline
                : LoadingState.error)
          : LoadingState.loaded;
    } on Object catch (error) {
      if (_disposed || generation != _userGeneration || _userId != userId) {
        return;
      }
      final failure = mapFirebaseFailure(error);
      _userFailure = failure;
      _userRatingsFailure = failure;
      _userListFailure = failure;
      _userCustomListsFailure = failure;
      _userCharactersFailure = failure;
      _userState = failure is NetworkError
          ? LoadingState.offline
          : LoadingState.error;
      _userRatingsState = _userState;
      _userListState = _userState;
      _userCustomListsState = _userState;
      _userCharactersState = _userState;
    }
    if (!_disposed && generation == _userGeneration) _safeNotify();
  }

  LoadingState _userResourceState(Failure? failure, bool hasContent) {
    if (failure == null) {
      return hasContent ? LoadingState.loaded : LoadingState.empty;
    }
    return failure is NetworkError
        ? LoadingState.offline
        : LoadingState.error;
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
    final generation = ++_discussionGeneration;
    _discussionState = LoadingState.loading;
    _discussionFailure = null;
    _safeNotify();
    try {
      final result = await _repository.listCharacterDiscussions(id);
      if (_disposed || generation != _discussionGeneration ||
          _discussionCharacterId != id) return;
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
    } on Object catch (error) {
      if (_disposed || generation != _discussionGeneration ||
          _discussionCharacterId != id) return;
      _discussionFailure = mapFirebaseFailure(error);
      _discussionState = cached == null
          ? LoadingState.error
          : LoadingState.offline;
    }
    if (!_disposed && generation == _discussionGeneration) _safeNotify();
  }

  Future<Result<void>> postCharacterDiscussion({
    required String characterId,
    required String text,
  }) async {
    final userGeneration = _userGeneration;
    final boundUserId = _boundUserId;
    _saving = true;
    _safeNotify();
    late final Result<CharacterDiscussion> result;
    try {
      result = await _repository.postCharacterDiscussion(
        characterId: characterId,
        text: text,
      );
    } on Object catch (error) {
      final failure = mapFirebaseFailure(error);
      if (!_disposed &&
          userGeneration == _userGeneration &&
          boundUserId == _boundUserId) {
        _discussionFailure = failure;
        _saving = false;
        _safeNotify();
      }
      return FailureResult<void>(failure);
    }
    if (_disposed ||
        userGeneration != _userGeneration ||
        boundUserId != _boundUserId) {
      return _asVoid(result);
    }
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
    final userGeneration = _userGeneration;
    final boundUserId = _boundUserId;
    late final Result<void> result;
    try {
      result = await _repository.deleteCharacterDiscussion(
        characterId: characterId,
        postId: postId,
      );
    } on Object catch (error) {
      final failure = mapFirebaseFailure(error);
      if (!_disposed &&
          userGeneration == _userGeneration &&
          boundUserId == _boundUserId) {
        _discussionFailure = failure;
        _safeNotify();
      }
      return FailureResult<void>(failure);
    }
    if (_disposed ||
        userGeneration != _userGeneration ||
        boundUserId != _boundUserId) {
      return _asVoid(result);
    }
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
