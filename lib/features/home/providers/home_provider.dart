import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../../groups/models/group_models.dart';
import '../../social/models/public_profile.dart';
import '../models/home_models.dart';
import '../repositories/home_repository.dart';

final class HomeSectionState {
  const HomeSectionState({
    required this.kind,
    required this.state,
    this.groups = const <Group>[],
    this.people = const <PublicProfile>[],
    this.items = const <DiscoveryItem>[],
    this.failure,
    this.hasMore = true,
  });

  final HomeSectionKind kind;
  final LoadingState state;
  final List<Group> groups;
  final List<PublicProfile> people;
  final List<DiscoveryItem> items;
  final Failure? failure;
  final bool hasMore;

  bool get hasContent =>
      groups.isNotEmpty || people.isNotEmpty || items.isNotEmpty;

  HomeSectionState copyWith({
    LoadingState? state,
    List<Group>? groups,
    List<PublicProfile>? people,
    List<DiscoveryItem>? items,
    Failure? failure,
    bool clearFailure = false,
    bool? hasMore,
  }) => HomeSectionState(
    kind: kind,
    state: state ?? this.state,
    groups: groups ?? this.groups,
    people: people ?? this.people,
    items: items ?? this.items,
    failure: clearFailure ? null : failure ?? this.failure,
    hasMore: hasMore ?? this.hasMore,
  );
}

final class HomeProvider extends ChangeNotifier {
  HomeProvider({
    required HomeRepository repository,
    Analytics? analytics,
    SharedPreferences? preferences,
    int? rotationSeed,
  }) : _repository = repository,
       _analytics = analytics,
       _preferences = preferences,
       _rotationSeed = rotationSeed {
    _sections = {
      for (final kind in _sectionOrder)
        kind: HomeSectionState(kind: kind, state: LoadingState.initial),
    };
  }

  static const _sectionOrder = <HomeSectionKind>[
    HomeSectionKind.promotedGroups,
    HomeSectionKind.risingGroups,
    HomeSectionKind.recommendedGroups,
    HomeSectionKind.communityActivity,
    HomeSectionKind.recommendedPeople,
    HomeSectionKind.editsPlaceholder,
    HomeSectionKind.eventsPlaceholder,
    HomeSectionKind.gamesPlaceholder,
    HomeSectionKind.fanWorksPlaceholder,
    HomeSectionKind.animePlaceholder,
    HomeSectionKind.animeOfWeek,
    HomeSectionKind.popularCharacters,
    HomeSectionKind.risingCreators,
    HomeSectionKind.friendsActivity,
    HomeSectionKind.freshestContent,
    HomeSectionKind.achievementsProgress,
  ];

  /// §5.3 sections served by the Worker `getHomeSections` callable. An empty
  /// list from the backend is the honest answer when a signal does not exist.
  static const rankedSectionKeys = <HomeSectionKind, String>{
    HomeSectionKind.animeOfWeek: 'animeOfTheWeek',
    HomeSectionKind.popularCharacters: 'popularCharacters',
    HomeSectionKind.risingCreators: 'risingCreators',
    HomeSectionKind.friendsActivity: 'friendsActivity',
    HomeSectionKind.freshestContent: 'freshestContent',
  };

  /// Master Spec §5.2.3: promoted groups stay pinned at the top, the rest of
  /// the sections rotate between visits. The visit seed is persisted so a
  /// cold start does not reset the rotation to the same order every time.
  static const _rotationKey = 'home.section_rotation_visit';

  final HomeRepository _repository;
  final Analytics? _analytics;
  final SharedPreferences? _preferences;
  int? _rotationSeed;
  late Map<HomeSectionKind, HomeSectionState> _sections;
  DiscoveryFeed _feed = const DiscoveryFeed();
  DiscoveryFeed _rankedSections = const DiscoveryFeed();
  LoadingState _rankedState = LoadingState.initial;
  Failure? _rankedFailure;
  bool _rankedLoading = false;
  String? _userId;
  bool _disposed = false;
  int _sessionEpoch = 0;
  bool _feedPrefetched = false;
  Future<void>? _refreshFuture;
  static const _pageSize = 8;

  List<HomeSectionKind> get sectionOrder => _sectionOrder;
  List<HomeSectionKind> get displayOrder {
    // §5.2.1 fixes promoted groups at the very top. The remaining sections
    // rotate as a block (§5.2.3); empty sections still sink below sections
    // that have something to show.
    final pinned = _sectionOrder.take(1).toList();
    final rotating = _sectionOrder.skip(1).toList();
    final seed = _rotationSeed;
    if (seed != null && rotating.isNotEmpty) {
      final offset = seed % rotating.length;
      final shifted = <HomeSectionKind>[
        ...rotating.skip(offset),
        ...rotating.take(offset),
      ];
      rotating
        ..clear()
        ..addAll(shifted);
    }
    final active = <HomeSectionKind>[];
    final empty = <HomeSectionKind>[];
    for (final kind in rotating) {
      if (_isPlaceholder(kind) ||
          section(kind).hasContent ||
          section(kind).state == LoadingState.initial ||
          section(kind).state == LoadingState.loading ||
          section(kind).state == LoadingState.refreshing ||
          section(kind).state == LoadingState.loadingMore) {
        active.add(kind);
      } else {
        empty.add(kind);
      }
    }
    return <HomeSectionKind>[...pinned, ...active, ...empty];
  }

  HomeSectionState section(HomeSectionKind kind) => _sections[kind]!;
  String? get userId => _userId;
  DiscoveryFeed get feed => _feed;
  DiscoveryFeed get rankedSections => _rankedSections;
  LoadingState get rankedState => _rankedState;
  Failure? get rankedFailure => _rankedFailure;
  bool get coldStart => _feed.coldStart;

  void bindUser(String? userId) {
    if (userId == _userId) return;
    resetSession();
    if (userId != null) load(userId);
  }

  void resetSession() {
    _sessionEpoch += 1;
    _userId = null;
    _feed = const DiscoveryFeed();
    _rankedSections = const DiscoveryFeed();
    _rankedState = LoadingState.initial;
    _rankedFailure = null;
    _rankedLoading = false;
    _feedPrefetched = false;
    _refreshFuture = null;
    _sections = {
      for (final kind in _sectionOrder)
        kind: HomeSectionState(kind: kind, state: LoadingState.initial),
    };
    _safeNotify();
  }

  void load(String userId) {
    if (_userId != userId) {
      _sessionEpoch += 1;
      _sections = {
        for (final kind in _sectionOrder)
          kind: HomeSectionState(kind: kind, state: LoadingState.initial),
      };
      _feed = const DiscoveryFeed();
      _rankedSections = const DiscoveryFeed();
      _rankedState = LoadingState.initial;
      _rankedFailure = null;
      _rankedLoading = false;
      _feedPrefetched = false;
      _refreshFuture = null;
    }
    _userId = userId;
    _analytics?.logEvent('home_impression');
    if (_rotationSeed == null) unawaited(_advanceRotation());
    // §5.5: the ranked feed is a cold-start enrichment, not something to
    // re-download on every visit or refresh.
    if (!_feedPrefetched) {
      _feedPrefetched = true;
      unawaited(_prefetchFeed());
    }
    ensureLoaded(HomeSectionKind.promotedGroups);
  }

  /// Advances the persisted visit seed. Rotation is cosmetic: if preferences
  /// are unavailable (unit tests, restricted platform) the order simply stays
  /// stable rather than failing the whole Home load.
  Future<void> _advanceRotation() async {
    try {
      final prefs = _preferences ?? await SharedPreferences.getInstance();
      final next = (prefs.getInt(_rotationKey) ?? 0) + 1;
      await prefs.setInt(_rotationKey, next);
      if (_disposed) return;
      _rotationSeed = next;
      _safeNotify();
    } catch (_) {
      // Keep the last known order.
    }
  }

  /// §5.5: a pull-to-refresh is partial and single-flight. A second gesture
  /// while one is running returns the same future instead of firing duplicate
  /// queries; sections with nothing to show are left for on-demand loading.
  Future<void> refresh() {
    final inFlight = _refreshFuture;
    if (inFlight != null) return inFlight;
    final future = _refresh();
    _refreshFuture = future;
    future.whenComplete(() {
      if (identical(_refreshFuture, future)) _refreshFuture = null;
    });
    return future;
  }

  Future<void> _refresh() async {
    final loaded = _sectionOrder.where((kind) {
      if (_isPlaceholder(kind)) return false;
      final state = section(kind).state;
      return state != LoadingState.initial && state != LoadingState.empty;
    });
    final futures = <Future<void>>[
      ...loaded.map((kind) => _loadSection(kind, refresh: true)),
    ];
    if (rankedSectionKeys.keys.any(
      (kind) => section(kind).state != LoadingState.initial,
    )) {
      futures.add(_loadRankedSections(refresh: true));
    }
    await Future.wait(futures);
  }

  void ensureLoaded(HomeSectionKind kind) {
    if (_userId == null) return;
    if (rankedSectionKeys.containsKey(kind)) {
      if (section(kind).state == LoadingState.initial) {
        unawaited(_loadRankedSections());
      }
      return;
    }
    if (_isPlaceholder(kind) || section(kind).state != LoadingState.initial) {
      return;
    }
    unawaited(_loadSection(kind, refresh: false));
  }

  Future<void> retrySection(HomeSectionKind kind) async {
    if (_userId == null || _isPlaceholder(kind)) return;
    if (rankedSectionKeys.containsKey(kind)) {
      await _loadRankedSections(refresh: true);
      return;
    }
    await _loadSection(kind, refresh: true);
  }

  /// One Worker call fills all five §5.3 sections. It is only fired when a
  /// section is actually built (or refreshed), never as part of a cold-start
  /// full feed load.
  Future<void> _loadRankedSections({bool refresh = false}) async {
    if (_userId == null || _rankedLoading) return;
    final epoch = _sessionEpoch;
    _rankedLoading = true;
    final targets = rankedSectionKeys.entries;
    for (final entry in targets) {
      _sections[entry.key] = section(entry.key).copyWith(
        state: refresh ? LoadingState.refreshing : LoadingState.loading,
        clearFailure: true,
      );
    }
    _rankedState = refresh ? LoadingState.refreshing : LoadingState.loading;
    _safeNotify();

    late final Result<DiscoveryFeed> result;
    try {
      result = await _repository.getHomeSections(limit: _pageSize);
    } on Object {
      if (_disposed || epoch != _sessionEpoch) return;
      _rankedLoading = false;
      final failure = const UnknownError(
        'Home discovery could not be loaded. Please try again.',
      );
      _rankedFailure = failure;
      _rankedState = LoadingState.error;
      for (final entry in targets) {
        final current = section(entry.key);
        _sections[entry.key] = current.copyWith(
          state: current.hasContent ? LoadingState.offline : LoadingState.error,
          failure: failure,
        );
      }
      _safeNotify();
      return;
    }

    if (_disposed || epoch != _sessionEpoch) return;
    _rankedLoading = false;
    result.fold(
      onSuccess: (feed) {
        _rankedSections = feed;
        _rankedState = LoadingState.loaded;
        _rankedFailure = null;
        for (final entry in targets) {
          final page = feed.section(entry.value);
          _sections[entry.key] = section(entry.key).copyWith(
            state: page.items.isEmpty
                ? LoadingState.empty
                : LoadingState.loaded,
            items: page.items,
            clearFailure: true,
            hasMore: page.hasMore,
          );
        }
      },
      onFailure: (failure) {
        _rankedFailure = failure;
        _rankedState = LoadingState.error;
        for (final entry in targets) {
          final current = section(entry.key);
          _sections[entry.key] = current.copyWith(
            state: current.hasContent
                ? LoadingState.offline
                : LoadingState.error,
            failure: failure,
          );
        }
      },
    );
    _safeNotify();
  }

  Future<void> loadMore(HomeSectionKind kind) async {
    final current = section(kind);
    if (!current.hasMore ||
        current.state == LoadingState.loadingMore ||
        !current.hasContent) {
      return;
    }
    await _loadSection(kind, refresh: false, loadMore: true);
  }

  Future<void> _prefetchFeed({bool refresh = false}) async {
    final epoch = _sessionEpoch;
    final userId = _userId;
    if (userId == null) return;
    try {
      final result = await _repository.getDiscoveryFeed(limit: _pageSize);
      if (_disposed || epoch != _sessionEpoch || userId != _userId) return;
      result.fold(
        onSuccess: (feed) {
          _feed = feed;
          _analytics?.logEvent(
            'home_feed_loaded',
            parameters: {
              'coldStart': feed.coldStart ? 1 : 0,
              'sections': feed.sections.length,
              if (refresh) 'refresh': 1,
            },
          );
        },
        onFailure: (_) {},
      );
      _safeNotify();
    } on Object {
      // This prefetch is enrichment only. Its failure must not block the
      // primary Home sections or leave the page in a loading state.
      if (!_disposed && epoch == _sessionEpoch && userId == _userId) {
        _safeNotify();
      }
    }
  }

  Future<void> _loadSection(
    HomeSectionKind kind, {
    required bool refresh,
    bool loadMore = false,
  }) async {
    final userId = _userId;
    if (userId == null) return;
    final epoch = _sessionEpoch;
    final current = section(kind);
    _sections[kind] = current.copyWith(
      state: loadMore
          ? LoadingState.loadingMore
          : refresh
          ? LoadingState.refreshing
          : LoadingState.loading,
      clearFailure: true,
    );
    _safeNotify();
    _analytics?.logEvent(
      'section_impression',
      parameters: {'section': kind.name},
    );

    try {
      if (kind == HomeSectionKind.recommendedPeople) {
        final result = await _repository.getRecommendedPeople(
          userId: userId,
          limit: _pageSize,
          after: loadMore ? current.people.last : null,
        );
        if (_disposed || epoch != _sessionEpoch || userId != _userId) return;
        result.fold(
          onSuccess: (people) {
            final combined = loadMore
                ? <PublicProfile>[...current.people, ...people]
                : people;
            _sections[kind] = current.copyWith(
              state: combined.isEmpty
                  ? LoadingState.empty
                  : LoadingState.loaded,
              people: combined,
              hasMore: people.length == _pageSize,
            );
          },
          onFailure: (failure) => _setSectionFailure(kind, current, failure),
        );
      } else {
        final result = switch (kind) {
          HomeSectionKind.promotedGroups => _repository.getPromotedGroups(
            limit: _pageSize,
            after: loadMore ? current.groups.last : null,
          ),
          HomeSectionKind.risingGroups => _repository.getRisingGroups(
            limit: _pageSize,
            after: loadMore ? current.groups.last : null,
          ),
          HomeSectionKind.recommendedGroups => _repository.getRecommendedGroups(
            limit: _pageSize,
            after: loadMore ? current.groups.last : null,
          ),
          HomeSectionKind.communityActivity => _repository.getCommunityActivity(
            limit: _pageSize,
            after: loadMore ? current.groups.last : null,
          ),
          _ => Future.value(const Success(<Group>[])),
        };
        final groupResult = await result;
        if (_disposed || epoch != _sessionEpoch || userId != _userId) return;
        groupResult.fold(
          onSuccess: (groups) {
            final combined = loadMore
                ? <Group>[...current.groups, ...groups]
                : groups;
            _sections[kind] = current.copyWith(
              state: combined.isEmpty
                  ? LoadingState.empty
                  : LoadingState.loaded,
              groups: combined,
              hasMore: groups.length == _pageSize,
            );
          },
          onFailure: (failure) => _setSectionFailure(kind, current, failure),
        );
      }
    } on Object {
      if (_disposed || epoch != _sessionEpoch || userId != _userId) return;
      _setSectionFailure(
        kind,
        current,
        const UnknownError('This Home section could not be loaded. Please retry.'),
      );
    }
    _safeNotify();
  }

  void _setSectionFailure(
    HomeSectionKind kind,
    HomeSectionState current,
    Failure failure,
  ) {
    _sections[kind] = current.copyWith(
      state: current.hasContent ? LoadingState.offline : LoadingState.error,
      failure: failure,
    );
  }

  bool _isPlaceholder(HomeSectionKind kind) => switch (kind) {
    HomeSectionKind.editsPlaceholder ||
    HomeSectionKind.eventsPlaceholder ||
    HomeSectionKind.gamesPlaceholder ||
    HomeSectionKind.fanWorksPlaceholder ||
    HomeSectionKind.animePlaceholder ||
    HomeSectionKind.achievementsProgress => true,
    _ => false,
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
