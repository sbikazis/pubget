import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../../authentication/models/pubget_user.dart';
import '../../authentication/providers/onboarding_provider.dart';
import '../../social/repositories/profile_repository.dart';
import '../data/anime_http_client.dart';
import '../data/anime_search_ranker.dart';
import '../models/anime_models.dart';
import '../repositories/anime_repository.dart';

export 'anime_recommendation_provider.dart';

LoadingState animeFailureState(Failure failure, {required bool hasContent}) {
  if (hasContent) {
    return failure is NetworkError || failure is TimeoutError
        ? LoadingState.offline
        : LoadingState.loaded;
  }
  if (failure is NetworkError || failure is TimeoutError) {
    return LoadingState.offline;
  }
  return LoadingState.error;
}

final class AnimeSectionSnapshot {
  const AnimeSectionSnapshot({
    this.page = AnimePage.empty,
    this.state = LoadingState.initial,
    this.failure,
  });

  final AnimePage page;
  final LoadingState state;
  final Failure? failure;

  bool get fromCache => page.fromCache;
  List<Anime> get items => page.items;
}

final class AnimeHubProvider extends ChangeNotifier {
  AnimeHubProvider({required AnimeRepository repository, Analytics? analytics})
    : _repository = repository,
      _analytics = analytics;

  final AnimeRepository _repository;
  final Analytics? _analytics;
  final Map<AnimeCatalogKind, AnimeSectionSnapshot> _sections = {
    for (final kind in AnimeCatalogKind.hubHome)
      kind: const AnimeSectionSnapshot(),
  };
  final Map<AnimeCatalogKind, int> _sectionEpochs = {
    for (final kind in AnimeCatalogKind.hubHome) kind: 0,
  };
  List<AnimeGenre> _genres = const <AnimeGenre>[];
  List<AnimeStudio> _studios = const <AnimeStudio>[];
  List<AnimeSeasonYear> _seasons = const <AnimeSeasonYear>[];
  LoadingState _genresState = LoadingState.initial;
  LoadingState _studiosState = LoadingState.initial;
  LoadingState _seasonsState = LoadingState.initial;
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  bool _fromCache = false;
  bool _disposed = false;
  bool _loading = false;

  Map<AnimeCatalogKind, AnimeSectionSnapshot> get sections =>
      Map<AnimeCatalogKind, AnimeSectionSnapshot>.unmodifiable(_sections);
  AnimeSectionSnapshot section(AnimeCatalogKind kind) =>
      _sections[kind] ?? const AnimeSectionSnapshot();
  List<AnimeGenre> get genres => _genres;
  List<AnimeStudio> get studios => _studios;
  List<AnimeSeasonYear> get seasons => _seasons;
  LoadingState get genresState => _genresState;
  LoadingState get studiosState => _studiosState;
  LoadingState get seasonsState => _seasonsState;
  LoadingState get state => _state;
  Failure? get failure => _failure;
  bool get fromCache => _fromCache;

  Future<void> load({bool refresh = false}) async {
    if (_loading && !refresh) return;
    if (!refresh && _state == LoadingState.loaded) return;
    _loading = true;
    _state = refresh && _hasAnyContent
        ? LoadingState.refreshing
        : LoadingState.loading;
    _failure = null;
    _safeNotify();
    _analytics?.logEvent('anime_hub_open');

    var anyCache = false;
    Failure? firstFailure;
    await Future.wait(<Future<void>>[
      for (final kind in AnimeCatalogKind.hubHome) _loadSection(kind),
    ]);
    for (final kind in AnimeCatalogKind.hubHome) {
      if (_disposed) return;
      final snapshot = section(kind);
      anyCache = anyCache || snapshot.fromCache;
      firstFailure ??= snapshot.failure;
    }
    await Future.wait(<Future<void>>[
      _loadGenres(),
      _loadStudios(),
      _loadSeasons(),
    ]);
    if (_disposed) return;
    _fromCache = anyCache;
    _failure = firstFailure;
    _state = _hasAnyContent
        ? LoadingState.loaded
        : (firstFailure == null
              ? LoadingState.empty
              : animeFailureState(firstFailure, hasContent: false));
    _loading = false;
    _safeNotify();
  }

  Future<void> retry() => load(refresh: true);

  bool get _hasAnyContent =>
      AnimeCatalogKind.hubHome.any((kind) => section(kind).items.isNotEmpty);

  /// Load one catalog rail without forcing the Anime Hub's other catalogs,
  /// genres, studios, or season index to load as a side effect.
  Future<void> ensureSectionLoaded(
    AnimeCatalogKind kind, {
    bool refresh = false,
  }) async {
    final current = section(kind);
    if (!refresh && current.state != LoadingState.initial) return;
    await _loadSection(kind);
  }

  Future<void> _loadSection(AnimeCatalogKind kind) async {
    final epoch = (_sectionEpochs[kind] ?? 0) + 1;
    _sectionEpochs[kind] = epoch;
    _sections[kind] = AnimeSectionSnapshot(
      page: section(kind).page,
      state: LoadingState.loading,
    );
    _safeNotify();
    Result<AnimePage> result;
    try {
      result = await _fetchCatalog(kind, page: 1);
    } on Object catch (error) {
      result = FailureResult<AnimePage>(animeFailureFromError(error));
    }
    if (_disposed || _sectionEpochs[kind] != epoch) return;
    result.fold(
      onSuccess: (page) {
        _sections[kind] = AnimeSectionSnapshot(
          page: page,
          state: page.items.isEmpty ? LoadingState.empty : LoadingState.loaded,
        );
      },
      onFailure: (failure) {
        _sections[kind] = AnimeSectionSnapshot(
          page: section(kind).page,
          state: animeFailureState(
            failure,
            hasContent: section(kind).items.isNotEmpty,
          ),
          failure: failure,
        );
      },
    );
    _safeNotify();
  }

  Future<void> _loadGenres() async {
    _genresState = LoadingState.loading;
    Result<List<AnimeGenre>> result;
    try {
      result = await _repository.getGenres();
    } on Object catch (error) {
      result = FailureResult<List<AnimeGenre>>(animeFailureFromError(error));
    }
    if (_disposed) return;
    result.fold(
      onSuccess: (genres) {
        _genres = genres
            .where((genre) => genre.isBrowsable)
            .toList(growable: false);
        _genresState = _genres.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
      },
      onFailure: (failure) {
        _genresState = animeFailureState(
          failure,
          hasContent: _genres.isNotEmpty,
        );
      },
    );
  }

  Future<void> _loadStudios() async {
    _studiosState = LoadingState.loading;
    Result<List<AnimeStudio>> result;
    try {
      result = await _repository.getStudios();
    } on Object catch (error) {
      result = FailureResult<List<AnimeStudio>>(animeFailureFromError(error));
    }
    if (_disposed) return;
    result.fold(
      onSuccess: (studios) {
        _studios = studios;
        _studiosState = studios.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
      },
      onFailure: (failure) {
        _studiosState = animeFailureState(
          failure,
          hasContent: _studios.isNotEmpty,
        );
      },
    );
  }

  Future<void> _loadSeasons() async {
    _seasonsState = LoadingState.loading;
    Result<List<AnimeSeasonYear>> result;
    try {
      result = await _repository.getAvailableSeasons();
    } on Object catch (error) {
      result = FailureResult<List<AnimeSeasonYear>>(
        animeFailureFromError(error),
      );
    }
    if (_disposed) return;
    result.fold(
      onSuccess: (seasons) {
        _seasons = seasons.toList()..sort(AnimeSeasonYear.compareNewestFirst);
        _seasonsState = seasons.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
      },
      onFailure: (failure) {
        _seasonsState = animeFailureState(
          failure,
          hasContent: _seasons.isNotEmpty,
        );
      },
    );
  }

  Future<Result<AnimePage>> _fetchCatalog(
    AnimeCatalogKind kind, {
    required int page,
  }) {
    return switch (kind) {
      AnimeCatalogKind.trending => _repository.getTrending(page: page),
      AnimeCatalogKind.popular => _repository.getPopular(page: page),
      AnimeCatalogKind.top => _repository.getTop(page: page),
      AnimeCatalogKind.airing => _repository.getAiring(page: page),
      AnimeCatalogKind.thisSeason => _repository.getThisSeason(page: page),
      AnimeCatalogKind.upcoming => _repository.getUpcoming(page: page),
    };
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

final class AnimeListProvider extends ChangeNotifier {
  AnimeListProvider({
    required AnimeRepository repository,
    Analytics? analytics,
    this.debounce = Duration.zero,
    this.minQueryLength = 1,
  }) : _repository = repository,
       _analytics = analytics;

  final AnimeRepository _repository;
  final Analytics? _analytics;
  final Duration debounce;
  final int minQueryLength;

  List<Anime> _items = const <Anime>[];
  List<Anime> _catalogSnapshot = const <Anime>[];
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  Failure? _pageFailure;
  bool _hasNextPage = false;
  int _page = 0;
  bool _fromCache = false;
  bool _loadingMore = false;
  bool _disposed = false;
  String? _inflightKey;
  String _title = AnimeStrings.hubTitle;
  AnimeCatalogKind? _catalog;
  bool _latest = false;
  String? _genreId;
  String? _studioId;
  String? _studioName;
  int? _year;
  AnimeSeason? _season;
  String _query = '';
  AnimeSearchFilter _filter = const AnimeSearchFilter();
  Timer? _searchDebounce;
  int _searchGeneration = 0;

  List<Anime> get items => _items;
  LoadingState get state => _state;
  Failure? get failure => _failure;
  Failure? get pageFailure => _pageFailure;
  bool get hasNextPage => _hasNextPage;
  bool get fromCache => _fromCache;
  String get title => _title;
  String get query => _query;
  AnimeCatalogKind? get catalogKind => _catalog;
  String? get genreId => _genreId;
  String? get studioId => _studioId;
  String? get studioName => _studioName;
  int? get year => _year;
  AnimeSeason? get season => _season;
  AnimeSearchFilter get filter => _filter;
  bool get isSearching => _filter.hasConstraints;

  Future<void> openCatalog(AnimeCatalogKind kind) {
    _reset();
    _catalog = kind;
    _title = kind.label;
    _analytics?.logEvent(
      'anime_category_open',
      parameters: {'kind': kind.name},
    );
    return _load(page: 1);
  }

  Future<void> openGenre(AnimeGenre genre) {
    _reset();
    _genreId = genre.id;
    _title = genre.name;
    _analytics?.logEvent(
      'anime_genre_open',
      parameters: {'genreId': genre.id, 'name': genre.name},
    );
    return _load(page: 1);
  }

  Future<void> openStudio(AnimeStudio studio) {
    _reset();
    _studioId = studio.id;
    _studioName = studio.name;
    _title = studio.name;
    _analytics?.logEvent(
      'anime_studio_open',
      parameters: {'studioId': studio.id, 'name': studio.name},
    );
    return _load(page: 1);
  }

  Future<void> openSeason({required int year, required AnimeSeason season}) {
    _reset();
    _year = year;
    _season = season;
    _title = '${season.label} $year';
    _analytics?.logEvent(
      'anime_season_open',
      parameters: {'year': year, 'season': season.name},
    );
    return _load(page: 1);
  }

  /// Drawer "Latest Updates": the whole catalog newest first, not a text search.
  Future<void> openLatest() {
    _reset();
    _latest = true;
    _title = AnimeStrings.latestUpdates;
    _analytics?.logEvent('anime_latest_open');
    return _load(page: 1);
  }

  void searchChanged(String query) {
    _searchDebounce?.cancel();
    _query = query;
    _filter = _filter.copyWith(text: query);
    _failure = null;
    _previewFromSnapshot();
    _scheduleSearch();
  }

  void searchSubmitted(String query) {
    _searchDebounce?.cancel();
    _query = query;
    _filter = _filter.copyWith(text: query, sort: AnimeSearchSort.members);
    _previewFromSnapshot();
    _scheduleSearch(immediate: true);
  }

  void applyFilter(AnimeSearchFilter filter) {
    _searchDebounce?.cancel();
    _filter = filter.copyWith(text: _query);
    _failure = null;
    _previewFromSnapshot();
    _scheduleSearch(immediate: true);
  }

  List<Anime> _locallyFiltered(List<Anime> source) {
    final needle = _query.trim();
    if (needle.isEmpty) {
      return source.where(_filter.matchesCatalog).toList(growable: false);
    }
    final catalog = source
        .where(_filter.matchesCatalog)
        .toList(growable: false);
    return AnimeSearchRanker.rank(catalog, needle);
  }

  void _previewFromSnapshot() {
    if (_catalogSnapshot.isEmpty) return;
    _items = _locallyFiltered(_catalogSnapshot);
    if (_items.isEmpty && _filter.hasConstraints) {
      _state = LoadingState.empty;
    } else if (_items.isNotEmpty) {
      _state = LoadingState.loaded;
    }
    _safeNotify();
  }

  void _scheduleSearch({bool immediate = false}) {
    final trimmed = _query.trim();
    if (!_filter.hasConstraints) {
      _restoreCatalogSnapshot();
      _safeNotify();
      return;
    }
    if (!immediate &&
        trimmed.length < minQueryLength &&
        !_filter.hasNonTextConstraints) {
      _previewFromSnapshot();
      if (_catalogSnapshot.isEmpty) {
        _items = const <Anime>[];
        _state = LoadingState.initial;
        _failure = null;
        _safeNotify();
      }
      return;
    }
    void run() {
      _analytics?.logEvent(
        'anime_search',
        parameters: {'length': trimmed.length},
      );
      unawaited(_runSearch(generation: ++_searchGeneration));
    }

    if (immediate || debounce == Duration.zero) {
      run();
    } else {
      _searchDebounce = Timer(debounce, run);
    }
  }

  Future<void> retrySearch() {
    if (!_filter.hasConstraints) return Future<void>.value();
    return _runSearch(generation: ++_searchGeneration);
  }

  void clearSearch() {
    _searchDebounce?.cancel();
    _query = '';
    _filter = _filter.copyWith(text: '');
    if (_filter.hasNonTextConstraints) {
      _scheduleSearch(immediate: true);
      return;
    }
    _reset();
    _safeNotify();
  }

  Future<void> retry() => _load(page: 1, refresh: true);

  Future<void> loadMore() async {
    if (!_hasNextPage ||
        _loadingMore ||
        _state == LoadingState.loading ||
        _state == LoadingState.loadingMore ||
        _items.isEmpty) {
      return;
    }
    await _load(page: _page + 1, loadMore: true);
  }

  Future<void> retryLoadMore() async {
    if (_items.isEmpty) return retry();
    await _load(page: _page + 1, loadMore: true);
  }

  Future<void> _runSearch({required int generation}) async {
    _catalog = null;
    _latest = false;
    _genreId = null;
    _studioId = null;
    _studioName = null;
    _year = null;
    _season = null;
    _title = 'Search';
    _page = 0;
    _hasNextPage = false;
    await _load(page: 1, searchQuery: _query.trim(), generation: generation);
  }

  Future<void> _load({
    required int page,
    bool refresh = false,
    bool loadMore = false,
    String? searchQuery,
    int? generation,
  }) async {
    final key = _requestKey(
      page: page,
      searchQuery: searchQuery ?? _query.trim(),
    );
    if (_inflightKey == key) return;
    _inflightKey = key;
    _pageFailure = null;
    if (loadMore) {
      _loadingMore = true;
      _state = LoadingState.loadingMore;
    } else {
      final keepContent =
          refresh || _items.isNotEmpty || _catalogSnapshot.isNotEmpty;
      if (keepContent) {
        _state = LoadingState.refreshing;
      } else {
        _state = LoadingState.loading;
        _items = const <Anime>[];
      }
    }
    _safeNotify();

    // A repository, mapper or cache-tier exception must surface as a terminal
    // failure state. Without this guard an unexpected throw leaves `_state` on
    // `loading` and keeps `_inflightKey` set, so the skeleton never clears and
    // every later retry (same key) short-circuits as a no-op.
    Result<AnimePage> result;
    try {
      result = await _fetch(page: page, searchQuery: searchQuery);
    } on Object catch (error) {
      result = FailureResult<AnimePage>(animeFailureFromError(error));
    } finally {
      _loadingMore = false;
    }
    if (_disposed) return;
    if (generation != null && generation != _searchGeneration) {
      final currentKey = _requestKey(page: 1, searchQuery: _query.trim());
      if (currentKey != key) {
        _inflightKey = null;
        return;
      }
    }
    _inflightKey = null;

    result.fold(
      onSuccess: (pageResult) {
        var merged = loadMore
            ? _merge(_items, pageResult.items)
            : pageResult.items;
        final searching = searchQuery != null && searchQuery.trim().isNotEmpty;
        if (searching && page == 1) {
          merged = AnimeSearchRanker.rank(merged, query, keepUnmatched: true);
        }
        _items = merged;
        if (!searching && page == 1) {
          _catalogSnapshot = merged;
        }
        _page = pageResult.page;
        _hasNextPage = pageResult.hasNextPage;
        _fromCache = pageResult.fromCache;
        _failure = null;
        _state = merged.isEmpty ? LoadingState.empty : LoadingState.loaded;
      },
      onFailure: (failure) {
        if (!loadMore && _items.isEmpty && _catalogSnapshot.isNotEmpty) {
          _items = _locallyFiltered(_catalogSnapshot);
        }
        _failure = loadMore ? _failure : failure;
        _pageFailure = loadMore ? failure : null;
        if (loadMore) {
          _state = _items.isEmpty
              ? animeFailureState(failure, hasContent: false)
              : LoadingState.loaded;
        } else {
          _state = animeFailureState(failure, hasContent: _items.isNotEmpty);
        }
      },
    );
    _safeNotify();
  }

  Future<Result<AnimePage>> _fetch({required int page, String? searchQuery}) {
    final query = (searchQuery ?? _query).trim();
    if (_latest) {
      return _repository.getLatest(page: page);
    }
    final searching =
        _catalog == null &&
        _genreId == null &&
        _studioId == null &&
        _year == null &&
        (_filter.hasNonTextConstraints || query.length >= minQueryLength);
    if (searching) {
      return _repository.searchAnime(
        query,
        page: page,
        filter: _filter.copyWith(text: query),
      );
    }
    if (_genreId != null) {
      return _repository.getByGenre(_genreId!, page: page);
    }
    if (_studioId != null) {
      return _repository.getByStudio(_studioId!, page: page);
    }
    if (_year != null && _season != null) {
      return _repository.getBySeason(
        year: _year!,
        season: _season!,
        page: page,
      );
    }
    return switch (_catalog) {
      AnimeCatalogKind.trending => _repository.getTrending(page: page),
      AnimeCatalogKind.popular => _repository.getPopular(page: page),
      AnimeCatalogKind.top => _repository.getTop(page: page),
      AnimeCatalogKind.airing => _repository.getAiring(page: page),
      AnimeCatalogKind.thisSeason => _repository.getThisSeason(page: page),
      AnimeCatalogKind.upcoming => _repository.getUpcoming(page: page),
      null => Future<Result<AnimePage>>.value(const Success(AnimePage.empty)),
    };
  }

  String _requestKey({required int page, required String searchQuery}) =>
      '${_catalog?.name}|$_latest|$_genreId|$_studioId|$_year|${_season?.name}|${_filter.genreId}|${_filter.studioId}|${_filter.type?.name}|${_filter.season?.name}|${_filter.year}|${_filter.airing?.name}|${_filter.ageRating?.name}|${_filter.sort.name}|${_filter.minScore}|${_filter.maxScore}|$searchQuery|$page';

  List<Anime> _merge(List<Anime> current, List<Anime> incoming) {
    final seen = current.map((item) => item.id).toSet();
    return <Anime>[...current, ...incoming.where((item) => seen.add(item.id))];
  }

  void _reset() {
    _searchDebounce?.cancel();
    _items = const <Anime>[];
    _catalogSnapshot = const <Anime>[];
    _state = LoadingState.initial;
    _failure = null;
    _pageFailure = null;
    _hasNextPage = false;
    _page = 0;
    _fromCache = false;
    _inflightKey = null;
    _catalog = null;
    _latest = false;
    _genreId = null;
    _studioId = null;
    _studioName = null;
    _year = null;
    _season = null;
    _query = '';
    _filter = const AnimeSearchFilter();
  }

  void _restoreCatalogSnapshot() {
    _searchDebounce?.cancel();
    _items = _catalogSnapshot;
    _state = _items.isEmpty ? LoadingState.initial : LoadingState.loaded;
    _failure = null;
    _pageFailure = null;
    _hasNextPage = false;
    _page = 0;
    _fromCache = false;
    _inflightKey = null;
    _catalog = _items.isEmpty ? null : AnimeCatalogKind.popular;
    _genreId = null;
    _studioId = null;
    _studioName = null;
    _year = null;
    _season = null;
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

final class AnimeDetailsProvider extends ChangeNotifier {
  AnimeDetailsProvider({
    required AnimeRepository repository,
    ProfileRepository? profiles,
    Analytics? analytics,
  }) : _repository = repository,
       _profiles = profiles,
       _analytics = analytics;

  final AnimeRepository _repository;
  final ProfileRepository? _profiles;
  final Analytics? _analytics;

  Anime? _anime;
  List<AnimeCharacter> _characters = const <AnimeCharacter>[];
  List<AnimeStaff> _staff = const <AnimeStaff>[];
  LoadingState _state = LoadingState.initial;
  LoadingState _charactersState = LoadingState.initial;
  LoadingState _staffState = LoadingState.initial;
  Failure? _failure;
  Failure? _charactersFailure;
  Failure? _staffFailure;
  bool _fromCache = false;
  bool _disposed = false;
  String? _loadedId;
  String? _userId;
  String? _favoriteProfileId;
  int _favoriteBindingGeneration = 0;
  List<String> _favoriteIds = const <String>[];
  bool _savingFavorite = false;
  OnboardingProvider? _onboarding;
  final Map<String, AnimeCharacter> _characterProfiles =
      <String, AnimeCharacter>{};
  final Map<String, Future<AnimeCharacter>> _characterInflight =
      <String, Future<AnimeCharacter>>{};

  Anime? get anime => _anime;
  List<AnimeCharacter> get characters => _characters;
  List<AnimeStaff> get staff => _staff;
  LoadingState get state => _state;
  LoadingState get charactersState => _charactersState;
  LoadingState get staffState => _staffState;
  Failure? get failure => _failure;
  Failure? get charactersFailure => _charactersFailure;
  Failure? get staffFailure => _staffFailure;
  bool get fromCache => _fromCache;
  bool get savingFavorite => _savingFavorite;
  bool get isFavorite {
    final id = _anime?.id;
    if (id == null) return false;
    return _favoriteIds.contains(id);
  }

  void bindFavorites({
    required String? userId,
    required List<String> favoriteIds,
    OnboardingProvider? onboarding,
  }) {
    final profileId = onboarding?.profile?.id;
    if (_userId != userId || _favoriteProfileId != profileId) {
      _favoriteBindingGeneration += 1;
      _favoriteIds = const <String>[];
    }
    _userId = userId;
    _favoriteProfileId = profileId;
    _onboarding = onboarding;
    if (_savingFavorite) return;
    if (userId == null || profileId != userId) {
      _favoriteIds = const <String>[];
      return;
    }
    _favoriteIds = List<String>.unmodifiable(favoriteIds);
  }

  Future<void> load(String animeId, {bool refresh = false}) async {
    final id = animeId.trim();
    if (id.isEmpty) {
      _state = LoadingState.empty;
      _failure = const NotFoundError(AnimeStrings.detailsMissing);
      _safeNotify();
      return;
    }
    if (!refresh && _loadedId == id && _anime != null) return;
    _loadedId = id;
    _state = LoadingState.loading;
    _charactersState = LoadingState.loading;
    _staffState = LoadingState.loading;
    _failure = null;
    _charactersFailure = null;
    _staffFailure = null;
    if (!refresh) {
      _anime = null;
      _characters = const <AnimeCharacter>[];
      _staff = const <AnimeStaff>[];
      _characterProfiles.clear();
    }
    _safeNotify();
    _analytics?.logEvent('anime_open', parameters: {'animeId': id});
    unawaited(_loadCharacters(id));
    unawaited(_loadStaff(id));
    Result<Anime> result;
    try {
      result = await _repository.getAnimeDetails(id);
    } on Object catch (error) {
      result = FailureResult<Anime>(animeFailureFromError(error));
    }
    if (_disposed || _loadedId != id) return;
    result.fold(
      onSuccess: (anime) {
        _anime = anime;
        _fromCache = anime.fromCache;
        _state = LoadingState.loaded;
        _failure = null;
      },
      onFailure: (failure) {
        _failure = failure;
        _state = failure is NotFoundError
            ? LoadingState.empty
            : animeFailureState(failure, hasContent: _anime != null);
      },
    );
    _safeNotify();
  }

  Future<void> retry() {
    final id = _loadedId;
    if (id == null) return Future<void>.value();
    return load(id, refresh: true);
  }

  Future<void> retryCharacters() {
    final id = _loadedId;
    if (id == null) return Future<void>.value();
    return _loadCharacters(id);
  }

  Future<void> retryStaff() {
    final id = _loadedId;
    if (id == null) return Future<void>.value();
    return _loadStaff(id);
  }

  Future<AnimeCharacter> characterProfile(AnimeCharacter preview) {
    final cached = _characterProfiles[preview.id];
    if (cached != null && cached.hasFullProfile) {
      return Future<AnimeCharacter>.value(preview.mergeDetails(cached));
    }
    final pending = _characterInflight[preview.id];
    if (pending != null) {
      return pending.then(preview.mergeDetails);
    }
    final future = _loadCharacterProfile(preview);
    _characterInflight[preview.id] = future;
    return future.whenComplete(() => _characterInflight.remove(preview.id));
  }

  Future<AnimeCharacter> _loadCharacterProfile(AnimeCharacter preview) async {
    Result<AnimeCharacter> result;
    try {
      result = await _repository.getCharacterDetails(preview.id);
    } on Object catch (error) {
      result = FailureResult<AnimeCharacter>(animeFailureFromError(error));
    }
    final merged = result.fold(
      onSuccess: (details) =>
          details.id == preview.id ? preview.mergeDetails(details) : preview,
      onFailure: (_) => preview,
    );
    if (merged.hasFullProfile) {
      _characterProfiles[preview.id] = merged;
    }
    return merged;
  }

  void _prefetchCharacterProfiles(List<AnimeCharacter> characters) {
    for (final character in characters.take(8)) {
      unawaited(characterProfile(character));
    }
  }

  Future<void> toggleFavorite() async {
    final anime = _anime;
    final userId = _userId;
    final profiles = _profiles;
    if (anime == null ||
        userId == null ||
        profiles == null ||
        _favoriteProfileId != userId ||
        _savingFavorite) {
      return;
    }
    final bindingGeneration = _favoriteBindingGeneration;
    final onboarding = _onboarding;
    final current = [..._favoriteIds];
    final exists = current.contains(anime.id);
    if (!exists && current.length >= 50) {
      _failure = const ValidationError(AnimeStrings.favoriteLimit);
      _safeNotify();
      return;
    }
    final next = exists
        ? current.where((id) => id != anime.id).toList(growable: false)
        : <String>[...current, anime.id];
    _savingFavorite = true;
    _favoriteIds = next;
    _safeNotify();
    Result<PubgetUser> result;
    try {
      result = await profiles.updateProfile(
        userId,
        ProfileUpdate(favoriteAnimeIds: next),
      );
    } on Object catch (error) {
      result = FailureResult<PubgetUser>(animeFailureFromError(error));
    }
    if (_disposed) return;
    if (_userId != userId ||
        _favoriteProfileId != userId ||
        _favoriteBindingGeneration != bindingGeneration) {
      _savingFavorite = false;
      _favoriteIds = const <String>[];
      _safeNotify();
      return;
    }
    result.fold(
      onSuccess: (profile) {
        _favoriteIds = profile.favoriteAnimeIds;
        onboarding?.applyFavoriteAnimeIds(profile.favoriteAnimeIds);
        _analytics?.logEvent(
          exists ? 'anime_unfavorite' : 'anime_favorite',
          parameters: {'animeId': anime.id},
        );
      },
      onFailure: (failure) {
        _favoriteIds = current;
        _failure = failure;
      },
    );
    _savingFavorite = false;
    _safeNotify();
  }

  Future<void> _loadCharacters(String id) async {
    _charactersState = LoadingState.loading;
    Result<List<AnimeCharacter>> result;
    try {
      result = await _repository.getCharacters(id);
    } on Object catch (error) {
      result = FailureResult<List<AnimeCharacter>>(
        animeFailureFromError(error),
      );
    }
    if (_disposed || _loadedId != id) return;
    result.fold(
      onSuccess: (characters) {
        _characters = characters;
        _charactersState = characters.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
        _charactersFailure = null;
        if (characters.isNotEmpty) {
          _prefetchCharacterProfiles(characters);
        }
      },
      onFailure: (failure) {
        _charactersFailure = failure;
        _charactersState = animeFailureState(
          failure,
          hasContent: _characters.isNotEmpty,
        );
      },
    );
    _safeNotify();
  }

  Future<void> _loadStaff(String id) async {
    _staffState = LoadingState.loading;
    Result<List<AnimeStaff>> result;
    try {
      result = await _repository.getStaff(id);
    } on Object catch (error) {
      result = FailureResult<List<AnimeStaff>>(animeFailureFromError(error));
    }
    if (_disposed || _loadedId != id) return;
    result.fold(
      onSuccess: (staff) {
        _staff = staff;
        _staffState = staff.isEmpty ? LoadingState.empty : LoadingState.loaded;
        _staffFailure = null;
      },
      onFailure: (failure) {
        _staffFailure = failure;
        _staffState = animeFailureState(failure, hasContent: _staff.isNotEmpty);
      },
    );
    _safeNotify();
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

AnimeHubProvider? maybeAnimeHub(BuildContext context, {bool listen = true}) {
  try {
    return Provider.of<AnimeHubProvider>(context, listen: listen);
  } on ProviderNotFoundException {
    return null;
  }
}

/// Owns one [AnimeListProvider] per hub destination.
///
/// The hub is a tabbed surface, so each destination needs its own pages: paging
/// the newest-first catalog must never reset the seasonal tab, and returning to a
/// tab must not re-fetch what it already has. Destinations load lazily on first
/// visit, so opening the hub costs one request rather than four.
final class AnimeHubCatalogProvider extends ChangeNotifier {
  AnimeHubCatalogProvider({
    required AnimeRepository repository,
    Analytics? analytics,
  }) : _repository = repository,
       _analytics = analytics {
    for (final destination in AnimeHubDestination.values) {
      final catalog = AnimeListProvider(
        repository: _repository,
        analytics: _analytics,
      );
      _catalogs[destination] = catalog;
      _listeners.add(catalog);
      catalog.addListener(_onCatalogChanged);
    }
  }

  final AnimeRepository _repository;
  final Analytics? _analytics;
  final Map<AnimeHubDestination, AnimeListProvider> _catalogs =
      <AnimeHubDestination, AnimeListProvider>{};
  final List<AnimeListProvider> _listeners = <AnimeListProvider>[];
  bool _disposed = false;

  /// The catalog backing a destination. Community rails are not a catalog, so
  /// callers must check [AnimeHubDestination.isCatalog] before paging this.
  AnimeListProvider catalog(AnimeHubDestination destination) =>
      _catalogs[destination]!;

  /// Opens a destination once. Repeat calls while it is loaded are no-ops, which
  /// is what keeps a tab switch from discarding pages already on screen.
  Future<void> open(AnimeHubDestination destination) async {
    if (!destination.isCatalog) return;
    final catalog = _catalogs[destination];
    if (catalog == null || catalog.state != LoadingState.initial) return;
    if (destination == AnimeHubDestination.latest) {
      await catalog.openLatest();
    } else {
      await catalog.openCatalog(destination.catalogKind!);
    }
  }

  /// The landing destination: the newest-first catalog, loaded eagerly.
  Future<void> openLanding() => open(AnimeHubDestination.values.first);

  void _onCatalogChanged() {
    if (_disposed) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    for (final catalog in _listeners) {
      catalog.removeListener(_onCatalogChanged);
      catalog.dispose();
    }
    _listeners.clear();
    _catalogs.clear();
    super.dispose();
  }
}

AnimeHubCatalogProvider? maybeAnimeHubCatalog(
  BuildContext context, {
  bool listen = true,
}) {
  try {
    return Provider.of<AnimeHubCatalogProvider>(context, listen: listen);
  } on ProviderNotFoundException {
    return null;
  }
}
