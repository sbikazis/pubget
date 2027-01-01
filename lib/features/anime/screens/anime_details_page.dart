import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/network/network_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../authentication/providers/onboarding_provider.dart';
import '../../kirari/data/kirari_repository.dart';
import '../../events/models/event_models.dart';
import '../../events/repositories/event_repository.dart';
import '../../events/widgets/home_event_card.dart';
import '../../fan_works/providers/fan_work_providers.dart';
import '../../fan_works/repositories/fan_work_repository.dart';
import '../../fan_works/widgets/fan_work_widgets.dart';
import '../../groups/models/group_models.dart';
import '../../groups/repositories/group_repository.dart';
import '../../groups/widgets/group_list_card.dart';
import '../l10n/anime_copy.dart';
import '../l10n/anime_failure_copy.dart';
import '../models/anime_list_models.dart';
import '../models/anime_models.dart';
import '../theme/anime_hub_colors.dart';
import '../models/anime_rating_models.dart';
import '../providers/anime_hub_social_provider.dart';
import '../providers/anime_library_provider.dart';
import '../providers/anime_providers.dart';
import '../widgets/anime_hub_widgets.dart';
import '../widgets/anime_details_hero.dart';
import '../widgets/anime_list_status_sheet.dart';
import '../widgets/anime_trailer.dart';
import '../widgets/anime_widgets.dart';

class AnimeDetailsPage extends StatefulWidget {
  const AnimeDetailsPage({required this.animeId, super.key});

  final String animeId;

  @override
  State<AnimeDetailsPage> createState() => _AnimeDetailsPageState();
}

class _AnimeDetailsPageState extends State<AnimeDetailsPage>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  String? _authUserId;
  FanWorkFeedProvider? _relatedFanWorks;
  List<Group> _relatedGroups = const <Group>[];
  List<KirariReel> _relatedReels = const <KirariReel>[];
  List<PubgetEvent> _relatedEvents = const <PubgetEvent>[];
  bool _loadingReels = false;
  bool _relatedReelsFailed = false;
  bool _relatedGroupsFailed = false;
  bool _loadingEvents = false;
  bool _relatedEventsFailed = false;

  @override
  void initState() {
    super.initState();
    _authUserId = context.read<AuthProvider>().currentUser?.id;
    _tabController = TabController(length: 3, vsync: this);
    final details = context.read<AnimeDetailsProvider>();
    final auth = context.read<AuthProvider>();
    final onboarding = context.read<OnboardingProvider>();
    details.bindFavorites(
      userId: auth.currentUser?.id,
      profileId: onboarding.profile?.id,
      favoriteIds: onboarding.profile?.favoriteAnimeIds ?? const <String>[],
    );
    final library = maybeAnimeLibrary(context, listen: false);
    final social = maybeAnimeHubSocial(context, listen: false);
    final fanWorks = _fanWorkRepository(context);
    if (fanWorks != null) {
      final feed = FanWorkFeedProvider(repository: fanWorks);
      _relatedFanWorks = feed;
      Future<void>.microtask(() => feed.load(animeId: widget.animeId));
    }
    final groups = _animeLinkedGroups(context);
    final eventRepo = _eventRepository(context);
    if (eventRepo != null) {
      Future<void>.microtask(() => _loadRelatedEvents(eventRepo));
    }
    final kirari = maybeKirariRepository(context, listen: false);
    Future<void>.microtask(() async {
      await details.load(widget.animeId);
      final anime = details.anime;
      final ids = <String>{
        widget.animeId,
        if (anime != null) anime.id,
        ...?anime?.providerIds,
      }.where((id) => id.trim().isNotEmpty).toList(growable: false);
      if (groups != null) unawaited(_loadRelatedGroups(groups, ids));
      if (kirari != null) unawaited(_loadRelatedReels(kirari, ids));
      await library?.load();
      await social?.loadAnime(widget.animeId);
      await library?.loadCustomListMembership(widget.animeId);
    });
  }

  Future<void> _loadRelatedGroups(
    AnimeLinkedGroupRepository repository,
    List<String> animeIds,
  ) async {
    final requestedAnimeId = widget.animeId;
    try {
      final results = await Future.wait(
        animeIds.map((id) => repository.listGroupsByAnime(id)),
      );
      if (!mounted || requestedAnimeId != widget.animeId) return;
      final groups = <String, Group>{};
      var failed = false;
      for (final result in results) {
        failed = failed || result.failureOrNull != null;
        for (final group in result.valueOrNull ?? const <Group>[]) {
          groups[group.id] = group;
        }
      }
      setState(() {
        _relatedGroups = List<Group>.unmodifiable(groups.values);
        _relatedGroupsFailed = failed;
      });
    } catch (_) {
      if (!mounted || requestedAnimeId != widget.animeId) return;
      setState(() {
        _relatedGroups = const <Group>[];
        _relatedGroupsFailed = true;
      });
    }
  }

  Future<void> _loadRelatedEvents(EventRepository repository) async {
    if (!mounted) return;
    setState(() {
      _loadingEvents = true;
      _relatedEventsFailed = false;
    });
    try {
      final result = await repository.getEventsByAnime(animeId: widget.animeId);
      if (!mounted) return;
      setState(() {
        _relatedEvents = result.valueOrNull ?? const <PubgetEvent>[];
        _relatedEventsFailed = result.failureOrNull != null;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _relatedEvents = const <PubgetEvent>[];
        _relatedEventsFailed = true;
      });
    } finally {
      if (mounted) setState(() => _loadingEvents = false);
    }
  }

  Future<void> _loadRelatedReels(
    KirariRepository repository,
    List<String> animeIds,
  ) async {
    final requestedAnimeId = widget.animeId;
    if (!mounted) return;
    setState(() {
      _loadingReels = true;
      _relatedReelsFailed = false;
    });
    try {
      final results = await Future.wait(
        animeIds.map((id) async {
          try {
            return await repository.getReelsByEntity(
              entityType: 'anime',
              entityId: id,
              limit: 12,
            );
          } on Object {
            return null;
          }
        }),
      );
      if (!mounted || requestedAnimeId != widget.animeId) return;
      final reels = <String, KirariReel>{};
      var failed = false;
      for (final result in results) {
        if (result == null) {
          failed = true;
          continue;
        }
        for (final reel in result) {
          reels[reel.id] = reel;
        }
      }
      setState(() {
        _relatedReels = List<KirariReel>.unmodifiable(reels.values.take(12));
        _relatedReelsFailed = failed && reels.isEmpty;
      });
    } catch (_) {
      if (!mounted || requestedAnimeId != widget.animeId) return;
      setState(() {
        _relatedReels = const <KirariReel>[];
        _relatedReelsFailed = true;
      });
    } finally {
      if (mounted && requestedAnimeId == widget.animeId) {
        setState(() => _loadingReels = false);
      }
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final userId = context.watch<AuthProvider>().currentUser?.id;
    if (_authUserId == userId) return;
    _authUserId = userId;
    final social = maybeAnimeHubSocial(context);
    if (social != null) {
      unawaited(social.loadAnime(widget.animeId));
    }
  }

  @override
  void dispose() {
    _tabController.dispose();
    _relatedFanWorks?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final details = context.watch<AnimeDetailsProvider>();
    final network = context.watch<NetworkService>();
    final social = maybeAnimeHubSocial(context);
    final auth = context.watch<AuthProvider>();
    final onboarding = context.watch<OnboardingProvider>();
    details.bindFavorites(
      userId: auth.currentUser?.id,
      profileId: onboarding.profile?.id,
      favoriteIds: onboarding.profile?.favoriteAnimeIds ?? const <String>[],
    );
    final anime = details.anime;
    final copy = AnimeCopy.of(context);
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        centerTitle: true,
        title: _MarqueeTitle(text: anime?.title ?? copy.hubTitle),
        actions: <Widget>[
          if (anime != null) ...<Widget>[
            _FavoriteHeart(anime: anime),
            _MoreMenu(anime: anime),
          ],
        ],
        bottom: anime != null
            ? TabBar(
                controller: _tabController,
                isScrollable: false,
                // Spec: exactly three tabs (details, characters & cast, statistics).
                tabs: <Widget>[
                  Tab(text: copy.tabDetails),
                  Tab(text: copy.tabCharactersCast),
                  Tab(text: copy.tabStatistics),
                ],
              )
            : null,
      ),
      body: PubgetLoadingStateView(
        state: details.state,
        onRetry: details.retry,
        empty: PubgetEmptyState(
          title: copy.detailsMissing,
          icon: Icons.movie_filter_outlined,
        ),
        error: PubgetErrorState(
          title: copy.unableToLoad,
          message: copy.checkConnection,
          failure: details.failure,
          onRetry: details.retry,
          retryLabel: copy.retry,
        ),
        offline: PubgetOfflineState(
          message: copy.checkConnection,
          onRetry: details.retry,
        ),
        child: anime == null
            ? const SizedBox.shrink()
            : RefreshIndicator(
                onRefresh: details.retry,
                notificationPredicate: (notification) => notification.depth > 0,
                child: TabBarView(
                controller: _tabController,
                children: <Widget>[
                  _InfoTab(
                    anime: anime,
                    details: details,
                    social: social,
                    network: network,
                    relatedFanWorks: _relatedFanWorks,
                    relatedGroups: _relatedGroups,
                    relatedGroupsFailed: _relatedGroupsFailed,
                    onRetryGroups: () {
                      final repository = _animeLinkedGroups(context);
                      final currentAnime = context.read<AnimeDetailsProvider>().anime;
                      final ids = <String>{
                        widget.animeId,
                        if (currentAnime != null) currentAnime.id,
                        ...?currentAnime?.providerIds,
                      }.where((id) => id.trim().isNotEmpty).toList(growable: false);
                      if (repository != null) _loadRelatedGroups(repository, ids);
                    },
                    relatedReels: _relatedReels,
                    relatedEvents: _relatedEvents,
                    loadingReels: _loadingReels,
                    relatedReelsFailed: _relatedReelsFailed,
                    onRetryReels: () {
                      final repository = maybeKirariRepository(context, listen: false);
                      final currentAnime = context.read<AnimeDetailsProvider>().anime;
                      final ids = <String>{
                        widget.animeId,
                        if (currentAnime != null) currentAnime.id,
                        ...?currentAnime?.providerIds,
                      }.where((id) => id.trim().isNotEmpty).toList(growable: false);
                      if (repository != null) _loadRelatedReels(repository, ids);
                    },
                    loadingEvents: _loadingEvents,
                    relatedEventsFailed: _relatedEventsFailed,
                    onRetryEvents: () {
                      final repository = _eventRepository(context);
                      if (repository != null) _loadRelatedEvents(repository);
                    },
                  ),
                  _CharactersTab(details: details),
                  _StatsTab(anime: anime, details: details, social: social),
                ],
                ),
              ),
      ),
    );
  }
}

/// Anime titles run long, so the app bar keeps the text in one line and lets
/// it be dragged sideways instead of cutting the name short.
class _MarqueeTitle extends StatefulWidget {
  const _MarqueeTitle({required this.text});

  final String text;

  @override
  State<_MarqueeTitle> createState() => _MarqueeTitleState();
}

class _MarqueeTitleState extends State<_MarqueeTitle> {
  final _controller = ScrollController();
  var _overflows = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
  }

  @override
  void didUpdateWidget(_MarqueeTitle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) _measure();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _measure() {
    if (!mounted) return;
    final overflows =
        MediaQuery.sizeOf(context).width * 0.55 < widget.text.length * 7.5;
    if (overflows == _overflows) return;
    setState(() {
      _overflows = overflows;
      if (overflows) _controller.jumpTo(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final title = Text(
      widget.text,
      maxLines: 1,
      overflow: _overflows ? TextOverflow.visible : TextOverflow.ellipsis,
    );
    if (!_overflows) return title;
    return ClipRect(
      child: SingleChildScrollView(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        physics: const ClampingScrollPhysics(),
        child: title,
      ),
    );
  }
}

class _InfoTab extends StatelessWidget {
  const _InfoTab({
    required this.anime,
    required this.details,
    required this.social,
    required this.network,
    required this.relatedFanWorks,
    required this.relatedGroups,
    required this.relatedGroupsFailed,
    required this.onRetryGroups,
    required this.relatedReels,
    required this.relatedEvents,
    required this.loadingReels,
    required this.relatedReelsFailed,
    required this.onRetryReels,
    required this.loadingEvents,
    required this.relatedEventsFailed,
    required this.onRetryEvents,
  });

  final Anime anime;
  final AnimeDetailsProvider details;
  final AnimeHubSocialProvider? social;
  final NetworkService network;
  final FanWorkFeedProvider? relatedFanWorks;
  final List<Group> relatedGroups;
  final bool relatedGroupsFailed;
  final VoidCallback onRetryGroups;
  final List<KirariReel> relatedReels;
  final List<PubgetEvent> relatedEvents;
  final bool loadingReels;
  final bool relatedReelsFailed;
  final VoidCallback onRetryReels;
  final bool loadingEvents;
  final bool relatedEventsFailed;
  final VoidCallback onRetryEvents;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final library = maybeAnimeLibrary(context);
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: AppSpacing.huge),
      children: <Widget>[
        if (details.fromCache) AnimeCachedBanner(offline: network.isOffline),
        AnimeDetailsHero(
          anime: anime,
          stats: social?.stats,
          isFavorite: library?.entryFor(anime.id)?.favorite ?? details.isFavorite,
          busy: library?.saving ?? false,
          onToggleFavorite: () async {
            if (library == null || library.saving) return;
            final favorite = library.entryFor(anime.id)?.favorite ?? details.isFavorite;
            final result = await library.setFavorite(
              animeId: anime.id,
              favorite: !favorite,
              title: anime.title,
            );
            if (!context.mounted || !result.isSuccess) return;
            final uid = context.read<AuthProvider>().currentUser?.id;
            if (uid != null) {
              await context.read<OnboardingProvider>().loadProfile(uid);
            }
          },
          onAddToList: () => showAnimeListStatusSheet(
            context,
            animeId: anime.id,
            title: anime.title,
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        _ActionRow(anime: anime, details: details, social: social),
        const SizedBox(height: AppSpacing.xl),
        _CustomListControls(anime: anime),
        if (anime.alternativeTitles.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.lg,
              0,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  // Named, so a member can tell a synonym from the Japanese
                  // and Arabic titles the hero already labelled.
                  copy.alsoKnownAs,
                  style: Theme.of(context).textTheme.labelSmall,
                ),
                const SizedBox(height: AppSpacing.xs),
                Text(
                  anime.alternativeTitles.join(' · '),
                  style: Theme.of(context).textTheme.bodyMedium,
                ),
              ],
            ),
          ),
        if (anime.genres.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.lg,
              0,
            ),
            child: Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                for (final genre in anime.genres.where(
                  (item) => item.isBrowsable,
                ))
                  PubgetSelectionChip(
                    label: AnimeCopy.of(context).genre(genre.name),
                    selected: false,
                    onSelected: (_) => AnimeLinks.openGenre(context, genre),
                  ),
              ],
            ),
          ),
        _FactsCard(anime: anime),
        if (anime.ageRating == AnimeAgeFilter.adult)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.lg,
              0,
            ),
            child: const AnimeSensitiveContentNotice(),
          ),
        if (anime.synopsis != null && anime.synopsis!.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.lg,
              0,
            ),
            child: PubgetCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    AnimeCopy.of(context).synopsisTitle,
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  AnimeExpandableText(
                    text: anime.synopsis!,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                ],
              ),
            ),
          ),
        if (anime.trailerUrl != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.lg,
              0,
            ),
            child: AnimeTrailerTile(trailerUrl: anime.trailerUrl!),
          ),
        if (anime.externalLinks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              AppSpacing.lg,
              AppSpacing.xl,
              AppSpacing.lg,
              0,
            ),
            child: PubgetCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    AnimeCopy.of(context).links,
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                  const SizedBox(height: AppSpacing.md),
                  for (final link in anime.externalLinks)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(link.label),
                      subtitle: Text(
                        link.url,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: () => AnimeLinks.copyUrl(context, link.url),
                    ),
                ],
              ),
            ),
          ),
        _ReviewsSection(social: social, anime: anime),
        _RelatedWorksSection(anime: anime),
        _RelatedFanWorksSection(feed: relatedFanWorks),
        _RelatedGroupsSection(
          groups: relatedGroups,
          failed: relatedGroupsFailed,
          onRetry: onRetryGroups,
        ),
        _RelatedReelsSection(
          reels: relatedReels,
          loading: loadingReels,
          failed: relatedReelsFailed,
          onRetry: onRetryReels,
        ),
        _RelatedEventsSection(
          events: relatedEvents,
          loading: loadingEvents,
          failed: relatedEventsFailed,
          onRetry: onRetryEvents,
        ),
      ],
    );
  }
}

class _CharactersTab extends StatelessWidget {
  const _CharactersTab({required this.details});

  final AnimeDetailsProvider details;

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: AppSpacing.xl),
      child: _CharactersSection(details: details),
    );
  }
}

/// Third tab: the numbers behind the title, never invented from the catalog.
/// Every value comes from the MAL payload or from Pubget community data.
class _StatsTab extends StatefulWidget {
  const _StatsTab({
    required this.anime,
    required this.details,
    required this.social,
  });

  final Anime anime;
  final AnimeDetailsProvider details;
  final AnimeHubSocialProvider? social;

  @override
  State<_StatsTab> createState() => _StatsTabState();
}

class _StatsTabState extends State<_StatsTab> {
  /// The score the member last tapped in the distribution, shared by the donut
  /// and the bars so both read as one control.
  int? _selected;

  Anime get anime => widget.anime;
  AnimeDetailsProvider get details => widget.details;
  AnimeHubSocialProvider? get social => widget.social;

  /// Three bands rather than ten slices: a donut with ten segments is noise.
  static const int _lowBand = 4;
  static const int _midBand = 7;

  List<AnimeDonutSlice> _donutSlices(List<int> histogram) {
    final hub = AnimeHubColors.of(context);
    var low = 0;
    var mid = 0;
    var high = 0;
    for (var index = 0; index < histogram.length; index++) {
      final score = index + 1;
      if (score <= _lowBand) {
        low += histogram[index];
      } else if (score <= _midBand) {
        mid += histogram[index];
      } else {
        high += histogram[index];
      }
    }
    return <AnimeDonutSlice>[
      AnimeDonutSlice(
        label: '1-$_lowBand',
        value: low,
        color: hub.royalPurple.withValues(alpha: 0.5),
      ),
      AnimeDonutSlice(
        label: '$_lowBand+1-$_midBand',
        value: mid,
        color: hub.royalPurple,
      ),
      AnimeDonutSlice(label: '$_midBand+1-10', value: high, color: hub.gold),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final theme = Theme.of(context);
    final stats = social?.statsFor(anime.id);
    // The distribution and the five-state breakdown are the server's numbers.
    // Loaded reviews are never used to rebuild them: a client fetches a page
    // of reviews, so a chart drawn from them would quietly under-report every
    // member it did not fetch. When the aggregate is absent the section says
    // so instead of guessing.
    final distribution = stats?.scoreDistribution;
    final statusCounts = stats?.statusCounts;
    final criteria = _averageCriteria(social?.reviews ?? const <AnimeReview>[]);
    return ListView(
      key: const Key('anime-stats-tab'),
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.only(bottom: AppSpacing.huge),
      children: <Widget>[
        Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.lg,
            AppSpacing.lg,
            0,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: AnimeHubScorePair(malScore: anime.score, community: stats),
          ),
        ),
        const SizedBox(height: AppSpacing.lg),
        AnimeHubFactGrid(
          facts: <AnimeHubFactTile>[
            AnimeHubFactTile(
              icon: Icons.star_outline,
              label: copy.malScore,
              value: anime.score?.toStringAsFixed(2) ?? '--',
            ),
            AnimeHubFactTile(
              icon: Icons.groups_outlined,
              label: copy.membersLabel,
              value: _formatCount(anime.popularity),
            ),
            AnimeHubFactTile(
              icon: Icons.bar_chart_outlined,
              label: copy.ratingCountLabel,
              value: '${stats?.ratingCount ?? 0}',
            ),
            AnimeHubFactTile(
              icon: Icons.bookmark_outline,
              label: copy.listedCountLabel,
              value: '${stats?.listedCount ?? 0}',
            ),
          ],
        ),
        if (distribution != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xl),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Text(
              copy.scoreDistribution,
              style: theme.textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Column(
              children: <Widget>[
                AnimeDonutChart(
                  centerLabel: _selected == null
                      ? (stats?.averageScore ?? 0).toStringAsFixed(2)
                      : '$_selected',
                  slices: _donutSlices(distribution.counts),
                ),
                const SizedBox(height: AppSpacing.md),
                AnimeVoteDistribution(
                  counts: distribution.counts,
                  selectedScore: _selected,
                  onScoreTapped: (score) => setState(
                    () => _selected = _selected == score ? null : score,
                  ),
                ),
              ],
            ),
          ),
        ] else
          const _StatisticsUnavailable(key: Key('anime-stats-unavailable')),
        if (criteria != AnimeCriteriaScores.empty) ...<Widget>[
          const SizedBox(height: AppSpacing.xl),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Text(
              copy.criteriaBreakdown,
              style: theme.textTheme.titleLarge,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: _CriteriaBars(criteria: criteria),
          ),
        ],
        if (statusCounts != null) ...<Widget>[
          const SizedBox(height: AppSpacing.xl),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: Text(copy.listBreakdown, style: theme.textTheme.titleLarge),
          ),
          const SizedBox(height: AppSpacing.md),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
            child: _StatusBars(counts: statusCounts),
          ),
        ],
        if (details.fromCache) const AnimeCachedBanner(),
      ],
    );
  }

  static AnimeCriteriaScores _averageCriteria(List<AnimeReview> reviews) {
    var count = 0;
    var story = 0;
    var art = 0;
    var characters = 0;
    var action = 0;
    var sound = 0;
    var enjoyment = 0;
    for (final review in reviews) {
      final criteria = review.criteria;
      if (criteria == AnimeCriteriaScores.empty) continue;
      count += 1;
      story += criteria.story;
      art += criteria.art;
      characters += criteria.characters;
      action += criteria.action;
      sound += criteria.sound;
      enjoyment += criteria.enjoyment;
    }
    if (count == 0) return AnimeCriteriaScores.empty;
    return AnimeCriteriaScores(
      story: story ~/ count,
      art: art ~/ count,
      characters: characters ~/ count,
      action: action ~/ count,
      sound: sound ~/ count,
      enjoyment: enjoyment ~/ count,
    );
  }

  static String _formatCount(int? value) {
    if (value == null) return '--';
    if (value >= 1000000) return '${(value / 1000000).toStringAsFixed(1)}M';
    if (value >= 1000) return '${(value / 1000).toStringAsFixed(1)}K';
    return '$value';
  }
}

/// Shown when the server has not published the aggregates yet.
///
/// This is a distinct, explained state rather than an empty chart: the tab
/// must never render a distribution assembled from the page of reviews this
/// client loaded, because that would report a fraction of the community as if
/// it were all of them.
class _StatisticsUnavailable extends StatelessWidget {
  const _StatisticsUnavailable({super.key});

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        key: const Key('anime-stats-unavailable-body'),
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                Icons.hourglass_empty,
                size: 18,
                color: theme.textTheme.bodySmall?.color,
              ),
              const SizedBox(width: AppSpacing.sm),
              Expanded(
                child: Text(
                  copy.statisticsUnavailable,
                  style: theme.textTheme.titleSmall,
                ),
              ),
            ],
          ),
          const SizedBox(height: AppSpacing.xs),
          Text(
            copy.statisticsUnavailableMessage,
            style: theme.textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}

/// The five personal states, as the server counted them.
class _StatusBars extends StatelessWidget {
  const _StatusBars({required this.counts});

  final AnimeListStatusCounts counts;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final theme = Theme.of(context);
    final hub = AnimeHubColors.of(context);
    final total = counts.total;
    // The tab order is the same order "My list" uses, so a member reads the
    // two screens as one list.
    final rows = <(AnimeListStatus, String, Color)>[
      (
        AnimeListStatus.wantToWatch,
        copy.listStatusLabel(AnimeListStatus.wantToWatch),
        hub.royalPurple,
      ),
      (
        AnimeListStatus.watching,
        copy.listStatusLabel(AnimeListStatus.watching),
        hub.royalPurple.withValues(alpha: 0.8),
      ),
      (
        AnimeListStatus.completed,
        copy.listStatusLabel(AnimeListStatus.completed),
        hub.royalPurple.withValues(alpha: 0.6),
      ),
      (
        AnimeListStatus.watchLater,
        copy.listStatusLabel(AnimeListStatus.watchLater),
        hub.royalPurple.withValues(alpha: 0.4),
      ),
      (
        AnimeListStatus.notInterested,
        copy.listStatusLabel(AnimeListStatus.notInterested),
        hub.royalPurple.withValues(alpha: 0.25),
      ),
    ];
    return Column(
      key: const Key('anime-stats-status-bars'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final (status, label, color) in rows)
          Padding(
            key: Key('anime-status-bar-${status.wireValue}'),
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 110,
                  child: Text(
                    label,
                    style: theme.textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      // Scaled against the listed total rather than a fixed
                      // denominator, so the bar means "share of members who
                      // listed this" and the states always add up.
                      value: total == 0
                          ? 0
                          : (counts.countFor(status) / total).clamp(0, 1),
                      minHeight: 8,
                      backgroundColor: color.withValues(alpha: 0.12),
                      valueColor: AlwaysStoppedAnimation<Color>(color),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                SizedBox(
                  width: 32,
                  child: Text(
                    '${counts.countFor(status)}',
                    textAlign: TextAlign.end,
                    style: theme.textTheme.labelMedium,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

/// Renders the six community criteria as labelled progress bars.
class _CriteriaBars extends StatelessWidget {
  const _CriteriaBars({required this.criteria});

  final AnimeCriteriaScores criteria;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final hub = AnimeHubColors.of(context);
    final rows = <(String, int)>[
      (copy.criteriaStory, criteria.story),
      (copy.criteriaArt, criteria.art),
      (copy.criteriaCharacters, criteria.characters),
      (copy.criteriaAction, criteria.action),
      (copy.criteriaSound, criteria.sound),
      (copy.criteriaEnjoyment, criteria.enjoyment),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final (label, value) in rows)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 3),
            child: Row(
              children: <Widget>[
                SizedBox(
                  width: 92,
                  child: Text(
                    label,
                    style: Theme.of(context).textTheme.bodySmall,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(6),
                    child: LinearProgressIndicator(
                      value: (value / 10).clamp(0, 1),
                      minHeight: 8,
                      backgroundColor: hub.royalPurple.withValues(alpha: 0.12),
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                SizedBox(
                  width: 24,
                  child: Text(
                    '$value',
                    textAlign: TextAlign.end,
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                ),
              ],
            ),
          ),
      ],
    );
  }
}

class _RelatedReelsSection extends StatelessWidget {
  const _RelatedReelsSection({
    required this.reels,
    required this.loading,
    required this.failed,
    required this.onRetry,
  });

  final List<KirariReel> reels;
  final bool loading;
  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    if (!loading && reels.isEmpty && !failed) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                copy.relatedReels,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (loading) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (failed && reels.isEmpty) ...<Widget>[
            Text(copy.checkConnection),
            PubgetTextButton(onPressed: onRetry, semanticLabel: copy.retry, child: Text(copy.retry)),
          ] else if (reels.isEmpty && !loading)
            Text(copy.noReelsFound, style: Theme.of(context).textTheme.bodyMedium)
          else if (reels.isNotEmpty)
            SizedBox(
              height: 220,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                itemCount: reels.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: AppSpacing.sm),
                itemBuilder: (context, index) =>
                    AnimeKirariReelCard(reel: reels[index]),
              ),
            ),
        ],
      ),
    );
  }
}

class _RelatedEventsSection extends StatelessWidget {
  const _RelatedEventsSection({
    required this.events,
    required this.loading,
    required this.failed,
    required this.onRetry,
  });

  final List<PubgetEvent> events;
  final bool loading;
  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    if (!loading && events.isEmpty && !failed) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Text(
                copy.relatedEvents,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              if (loading) ...<Widget>[
                const SizedBox(width: AppSpacing.sm),
                const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ],
            ],
          ),
          const SizedBox(height: AppSpacing.md),
          if (failed && events.isEmpty) ...<Widget>[
            Text(copy.checkConnection),
            PubgetTextButton(onPressed: onRetry, semanticLabel: copy.retry, child: Text(copy.retry)),
          ] else if (events.isEmpty && !loading)
            Text(copy.noEventsFound, style: Theme.of(context).textTheme.bodyMedium)
          else
            Column(
              children: <Widget>[
                for (final event in events) HomeEventCard(event: event),
              ],
            ),
        ],
      ),
    );
  }
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.anime,
    required this.details,
    required this.social,
  });

  final Anime anime;
  final AnimeDetailsProvider details;
  final AnimeHubSocialProvider? social;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PubgetPrimaryButton(
            onPressed: social == null
                ? null
                : () => _openRating(context, anime, social!),
            semanticLabel: social?.myRating == null
                ? AnimeCopy.of(context).rateAnime
                : AnimeCopy.of(context).editRating,
            leadingIcon: Icons.star_outline,
            child: Text(
              social?.myRating == null
                  ? AnimeCopy.of(context).rateAnime
                  : AnimeCopy.of(context).editRating,
            ),
          ),
        ],
      ),
    );
  }
}

class _FactsCard extends StatelessWidget {
  const _FactsCard({required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final rows = <(IconData, String, String)>[
      if (anime.type != null && anime.type!.isNotEmpty)
        (
          Icons.movie_filter_outlined,
          copy.factType,
          copy.typeLabel(anime.type),
        ),
      if (anime.episodes != null)
        (Icons.view_list_outlined, copy.factEpisodes, '${anime.episodes}'),
      if (anime.duration != null)
        (Icons.timer_outlined, copy.factDuration, anime.duration!),
      if (anime.startDate != null || anime.endDate != null)
        (Icons.calendar_month_outlined, copy.factAired, _aired(anime)),
      if (anime.studios.isNotEmpty)
        (Icons.apartment_outlined, copy.factStudios, anime.studios.join(', ')),
      if (anime.source != null)
        (Icons.menu_book_outlined, copy.factSource, copy.source(anime.source)),
      if (anime.nextEpisodeLabel != null)
        (Icons.podcasts_outlined, copy.factBroadcast, anime.nextEpisodeLabel!),
    ];
    if (rows.isEmpty) return const SizedBox.shrink();
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            copy.detailsSection,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontWeight: FontWeight.w800,
              color: AppColors.goldPale,
            ),
          ),
          const SizedBox(height: AppSpacing.md),
          LayoutBuilder(
            builder: (context, constraints) {
              final wide = constraints.maxWidth >= 420;
              return Wrap(
                spacing: AppSpacing.md,
                runSpacing: AppSpacing.md,
                children: <Widget>[
                  for (final row in rows)
                    SizedBox(
                      width: wide
                          ? (constraints.maxWidth - AppSpacing.md) / 2
                          : constraints.maxWidth,
                      child: PubgetCard(
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: <Widget>[
                            Icon(row.$1, color: AppColors.goldSheen, size: 22),
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: <Widget>[
                                  Text(
                                    row.$2,
                                    style: theme.textTheme.labelLarge?.copyWith(
                                      color: AppColors.goldSheen,
                                      fontWeight: FontWeight.w800,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                  const SizedBox(height: AppSpacing.xs),
                                  Text(
                                    row.$3,
                                    style: theme.textTheme.titleMedium
                                        ?.copyWith(
                                          color: AppColors.goldPale,
                                          fontWeight: FontWeight.w800,
                                          height: 1.25,
                                        ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  String _aired(Anime anime) {
    final start = anime.startDate?.toIso8601String().split('T').first;
    final end = anime.endDate?.toIso8601String().split('T').first;
    if (start != null && end != null) return '$start – $end';
    return start ?? end ?? '';
  }
}

class _CharactersSection extends StatelessWidget {
  const _CharactersSection({required this.details});

  final AnimeDetailsProvider details;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final hasCharacters = details.characters.isNotEmpty;
    final hasStaff = details.staff.isNotEmpty;
    final charactersLoading =
        details.charactersState == LoadingState.loading ||
        details.charactersState == LoadingState.refreshing;
    final staffLoading =
        details.staffState == LoadingState.loading ||
        details.staffState == LoadingState.refreshing;
    final charactersFailed =
        details.charactersState == LoadingState.error ||
        details.charactersState == LoadingState.offline;
    final staffFailed =
        details.staffState == LoadingState.error ||
        details.staffState == LoadingState.offline;

    if (!hasCharacters &&
        !hasStaff &&
        !charactersLoading &&
        !staffLoading &&
        !charactersFailed &&
        !staffFailed) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          if (!hasCharacters && charactersLoading)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: PubgetSkeleton.card(height: 140),
            ),
          if (!hasCharacters && charactersFailed)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
              child: PubgetErrorState(
                title: copy.unableToLoad,
                message: animeFailureMessage(copy, details.charactersFailure),
                failure: details.charactersFailure,
                onRetry: details.retryCharacters,
                retryLabel: copy.retry,
              ),
            ),
          if (hasCharacters) ...<Widget>[
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: AppSpacing.lg,
              ),
              child: Row(
                children: <Widget>[
                  Expanded(
                    child: Text(
                      copy.charactersTitle,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                  ),
                  if (details.anime != null)
                    PubgetTextButton(
                      key: const Key('anime-see-all-cast'),
                      onPressed: () =>
                          AnimeLinks.openCast(context, details.anime!.id),
                      semanticLabel: copy.seeAll,
                      child: Text(copy.seeAll),
                    ),
                ],
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              height: 196,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                ),
                scrollDirection: Axis.horizontal,
                itemCount: details.characters.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: AppSpacing.md),
                itemBuilder: (context, index) {
                  final character = details.characters[index];
                  return SizedBox(
                    width: 128,
                    child: PubgetCard(
                      key: Key('character-${character.id}'),
                      padding: EdgeInsets.zero,
                      onTap: () =>
                          _showCharacter(context, details, character),
                      child: Column(
                        children: <Widget>[
                          Expanded(
                            child: AnimePoster(
                              images: AnimeImages(
                                thumbnailUrl: character.imageUrl,
                              ),
                              memCacheWidth: 180,
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(AppSpacing.sm),
                            child: Column(
                              children: <Widget>[
                                Text(
                                  character.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleSmall,
                                ),
                                if (character.role != null)
                                  Text(
                                    copy.role(character.role),
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
          if (!hasStaff && staffLoading)
            const Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xl,
                AppSpacing.lg,
                0,
              ),
              child: PubgetSkeleton.card(height: 140),
            ),
          if (!hasStaff && staffFailed)
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xl,
                AppSpacing.lg,
                0,
              ),
              child: PubgetErrorState(
                title: copy.unableToLoad,
                message: animeFailureMessage(copy, details.staffFailure),
                failure: details.staffFailure,
                onRetry: details.retryStaff,
                retryLabel: copy.retry,
              ),
            ),
          if (hasStaff) ...<Widget>[
            Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg,
                AppSpacing.xl,
                AppSpacing.lg,
                0,
              ),
              child: Text(
                copy.staffTitle,
                style: Theme.of(context).textTheme.titleLarge,
              ),
            ),
            const SizedBox(height: AppSpacing.md),
            SizedBox(
              height: 172,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(
                  horizontal: AppSpacing.lg,
                ),
                scrollDirection: Axis.horizontal,
                itemCount: details.staff.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: AppSpacing.md),
                itemBuilder: (context, index) {
                  final staff = details.staff[index];
                  return SizedBox(
                    width: 128,
                    child: PubgetCard(
                      key: Key('staff-${staff.id}'),
                      padding: EdgeInsets.zero,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: <Widget>[
                          Expanded(
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: AnimePoster(
                                images: AnimeImages(
                                  thumbnailUrl: staff.imageUrl,
                                ),
                                memCacheWidth: 180,
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.all(AppSpacing.sm),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: <Widget>[
                                Text(
                                  staff.name,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: Theme.of(
                                    context,
                                  ).textTheme.titleSmall,
                                ),
                                if (staff.rolesLabel.isNotEmpty)
                                  Text(
                                    staff.rolesLabel,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ],
      ),
    );
  }
}

Future<void> _showCharacter(
  BuildContext context,
  AnimeDetailsProvider details,
  AnimeCharacter preview,
) {
  final social = maybeAnimeHubSocial(context, listen: false);
  return PubgetBottomSheet.show<void>(
    context,
    isScrollControlled: true,
    title: preview.name,
    child: _CharacterProfileSheet(
      preview: preview,
      details: details,
      social: social,
    ),
  );
}

class _CharacterProfileSheet extends StatefulWidget {
  const _CharacterProfileSheet({
    required this.preview,
    required this.details,
    required this.social,
  });

  final AnimeCharacter preview;
  final AnimeDetailsProvider details;
  final AnimeHubSocialProvider? social;

  @override
  State<_CharacterProfileSheet> createState() => _CharacterProfileSheetState();
}

class _CharacterProfileSheetState extends State<_CharacterProfileSheet> {
  late AnimeCharacter _character;
  CharacterCommunityStats? _stats;
  var _loadingProfile = false;

  @override
  void initState() {
    super.initState();
    _character = widget.preview;
    _loadingProfile =
        widget.preview.id.isNotEmpty && !widget.preview.hasFullProfile;
    Future<void>.microtask(_hydrate);
  }

  Future<void> _hydrate() async {
    final preview = widget.preview;
    final profileFuture = widget.details.characterProfile(preview);
    final statsFuture = widget.social?.characterStats(preview.id);
    final profile = await profileFuture;
    if (!mounted) return;
    setState(() {
      _character = profile;
      _loadingProfile = false;
    });
    if (statsFuture == null) return;
    final stats = await statsFuture;
    if (!mounted) return;
    setState(() => _stats = stats);
  }

  @override
  Widget build(BuildContext context) {
    final character = _character;
    final stats = _stats;
    final library = maybeAnimeLibrary(context);
    final favorited = library?.isCharacterFavorite(character.id) == true;
    final theme = Theme.of(context);
    final about = CharacterAboutSections.parse(character.about);
    return ConstrainedBox(
      key: const Key('character-sheet'),
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.82,
      ),
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            if (character.imageUrl != null)
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: ColoredBox(
                  color: AppColors.royalNight,
                  child: AspectRatio(
                    aspectRatio: 3 / 4,
                    child: AnimePoster(
                      images: AnimeImages(
                        thumbnailUrl: character.imageUrl,
                        largeUrl: character.imageUrl,
                      ),
                      fit: BoxFit.contain,
                      memCacheWidth: 960,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: AppSpacing.lg),
            Text(
              _characterDisplayName(character, about),
              key: const Key('character-sheet-name'),
              style: theme.textTheme.headlineSmall?.copyWith(
                fontWeight: FontWeight.w800,
                height: 1.2,
              ),
            ),
            if (about.arabicName != null &&
                about.arabicName!.isNotEmpty &&
                about.arabicName != character.name) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(
                character.name,
                style: theme.textTheme.titleMedium?.copyWith(
                  color: AppColors.goldPale,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            if (character.nameKanji != null &&
                character.nameKanji!.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(character.nameKanji!, style: theme.textTheme.titleMedium),
            ],
            if (character.role != null &&
                character.role!.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(
                '${AnimeCopy.of(context).characterRole}: ${AnimeCopy.of(context).role(character.role)}',
                style: theme.textTheme.labelLarge?.copyWith(
                  color: AppColors.goldSheen,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            if (_loadingProfile) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                AnimeCopy.of(context).loadingProfile,
                style: theme.textTheme.bodySmall,
              ),
            ],
            if (!_loadingProfile && !character.hasFullProfile) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              Text(
                AnimeCopy.of(context).characterInfoUnavailable,
                key: const Key('character-profile-unavailable'),
                style: theme.textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            if (about.age != null || about.birthday != null)
              Text(
                [
                  if (about.age != null)
                    '${AnimeCopy.of(context).age}: ${about.age}',
                  if (about.birthday != null) about.birthday,
                ].join(' | '),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            if (about.height != null || about.weight != null) ...<Widget>[
              const SizedBox(height: AppSpacing.xs),
              Text(
                [
                  if (about.height != null) about.height,
                  if (about.weight != null) about.weight,
                ].join(' | '),
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.md),
            Wrap(
              spacing: AppSpacing.sm,
              runSpacing: AppSpacing.sm,
              children: <Widget>[
                if (character.favorites != null)
                  _favoritesCounter(
                    theme,
                    AnimeCopy.of(context).malFavorites,
                    character.favorites!,
                  ),
                if (stats != null)
                  _favoritesCounter(
                    theme,
                    AnimeCopy.of(context).pubgetFavorites,
                    stats.favoritesCount,
                  ),
                _factChip(
                  theme,
                  AnimeCopy.of(context).characterMalId,
                  character.id,
                ),
                if (character.role != null && character.role!.isNotEmpty)
                  _factChip(
                    theme,
                    AnimeCopy.of(context).characterRole,
                    AnimeCopy.of(context).role(character.role),
                  ),
              ],
            ),
            if (character.nicknames.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              Text(
                AnimeCopy.of(context).characterNicknames,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  for (final name in character.nicknames)
                    Chip(label: Text(name)),
                ],
              ),
            ],
            if (about.facts.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              Text(
                AnimeCopy.of(context).characterFacts,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              for (final fact in about.facts)
                Padding(
                  padding: const EdgeInsets.only(bottom: AppSpacing.xs),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      SizedBox(
                        width: 108,
                        child: Text(
                          AnimeCopy.of(context).factLabel(fact.label),
                          style: theme.textTheme.labelLarge?.copyWith(
                            color: AppColors.goldSheen,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                      Expanded(child: SelectableText(fact.value)),
                    ],
                  ),
                ),
            ],
            if (about.narrative.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              Text(
                AnimeCopy.of(context).characterAbout,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: SelectableText(
                    about.narrative,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ),
            ] else if (character.about != null &&
                character.about!.isNotEmpty &&
                about.facts.isEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              Text(
                AnimeCopy.of(context).characterAbout,
                style: theme.textTheme.titleMedium,
              ),
              const SizedBox(height: AppSpacing.sm),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 220),
                child: SingleChildScrollView(
                  child: SelectableText(
                    character.about!,
                    style: theme.textTheme.bodyLarge,
                  ),
                ),
              ),
            ],
            ..._appearanceBlock(
              theme,
              title: AnimeCopy.of(context).characterAnime,
              items: character.animeography,
            ),
            ..._appearanceBlock(
              theme,
              title: AnimeCopy.of(context).characterManga,
              items: character.mangaography,
            ),
            if (character.voiceActors.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.lg),
              Text(
                AnimeCopy.of(context).characterVoices,
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
              const SizedBox(height: AppSpacing.sm),
              Wrap(
                spacing: AppSpacing.sm,
                runSpacing: AppSpacing.sm,
                children: <Widget>[
                  for (final actor in _sortedVoiceActors(character.voiceActors))
                    SizedBox(
                      width: 164,
                      child: PubgetCard(
                        padding: const EdgeInsets.all(AppSpacing.sm),
                        child: Column(
                          children: <Widget>[
                            ClipOval(
                              child: SizedBox(
                                width: 72,
                                height: 72,
                                child: actor.imageUrl == null
                                    ? const ColoredBox(
                                        color: AppColors.royalDusk,
                                        child: Icon(Icons.person_outline),
                                      )
                                    : AnimePoster(
                                        images: AnimeImages(
                                          thumbnailUrl: actor.imageUrl,
                                          largeUrl: actor.imageUrl,
                                        ),
                                        fit: BoxFit.cover,
                                        memCacheWidth: 160,
                                      ),
                              ),
                            ),
                            const SizedBox(height: AppSpacing.sm),
                            Text(
                              actor.name,
                              textAlign: TextAlign.center,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.titleSmall?.copyWith(
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                            if (actor.language != null) ...<Widget>[
                              const SizedBox(height: AppSpacing.xs),
                              Chip(
                                visualDensity: VisualDensity.compact,
                                label: Text(
                                  AnimeCopy.of(
                                    context,
                                  ).voiceLanguage(actor.language),
                                ),
                              ),
                            ],
                            if (actor.animeTitle != null)
                              Text(
                                actor.animeTitle!,
                                textAlign: TextAlign.center,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall,
                              ),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ],
            if (character.url != null && character.url!.isNotEmpty) ...<Widget>[
              const SizedBox(height: AppSpacing.md),
              PubgetTextButton(
                onPressed: () => AnimeLinks.copyUrl(context, character.url!),
                semanticLabel: AnimeCopy.of(context).copyLink,
                child: Text(
                  character.url!,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
            const SizedBox(height: AppSpacing.lg),
            PubgetPrimaryButton(
              onPressed: library == null
                  ? null
                  : () => library.toggleCharacter(
                      characterId: character.id,
                      name: character.name,
                      imageUrl: character.imageUrl,
                    ),
              semanticLabel: AnimeCopy.of(context).favoriteCharacter,
              leadingIcon: favorited ? Icons.favorite : Icons.favorite_border,
              child: Text(
                favorited
                    ? AnimeCopy.of(context).favorited
                    : AnimeCopy.of(context).favoriteCharacter,
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<VoiceActor> _sortedVoiceActors(List<VoiceActor> actors) {
    int rank(VoiceActor actor) {
      final language = actor.language?.toLowerCase() ?? '';
      if (language.contains('japanese')) return 0;
      if (language.contains('english')) return 1;
      return 2;
    }

    return [...actors]..sort((a, b) => rank(a).compareTo(rank(b)));
  }

  String _characterDisplayName(
    AnimeCharacter character,
    CharacterAboutSections about,
  ) {
    final arabic = about.arabicName?.trim();
    if (arabic != null && arabic.isNotEmpty) {
      return '$arabic / ${character.name}';
    }
    return character.name;
  }

  Widget _favoritesCounter(ThemeData theme, String label, int count) {
    return Chip(
      avatar: const Icon(Icons.favorite, color: AppColors.gold, size: 16),
      label: Text('$label: $count'),
      visualDensity: VisualDensity.compact,
    );
  }

  Widget _factChip(ThemeData theme, String label, String value) {
    return Chip(
      label: Text('$label: $value'),
      visualDensity: VisualDensity.compact,
    );
  }

  List<Widget> _appearanceBlock(
    ThemeData theme, {
    required String title,
    required List<CharacterAppearance> items,
  }) {
    if (items.isEmpty) return const <Widget>[];
    return <Widget>[
      const SizedBox(height: AppSpacing.lg),
      Text(title, style: theme.textTheme.titleMedium),
      const SizedBox(height: AppSpacing.sm),
      for (final item in items)
        InkWell(
          onTap: item.id.isEmpty
              ? null
              : () => AnimeLinks.openDetails(context, item.id),
          borderRadius: BorderRadius.circular(12),
          child: Padding(
            padding: const EdgeInsets.only(bottom: AppSpacing.sm),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                if (item.imageUrl != null) ...<Widget>[
                  SizedBox(
                    width: 40,
                    height: 56,
                    child: AnimePoster(
                      images: AnimeImages(thumbnailUrl: item.imageUrl),
                      memCacheWidth: 80,
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                ],
                Expanded(
                  child: Text(
                    [
                      item.title,
                      if (item.role != null && item.role!.isNotEmpty)
                        item.role!,
                    ].join(' · '),
                  ),
                ),
              ],
            ),
          ),
        ),
    ];
  }
}

class _ReviewsSection extends StatelessWidget {
  const _ReviewsSection({required this.social, required this.anime});

  final AnimeHubSocialProvider? social;
  final Anime anime;

  @override
  Widget build(BuildContext context) {
    final reviews = social?.reviews ?? const <AnimeReview>[];
    if (reviews.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            AnimeCopy.of(context).reviewsTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: AppSpacing.md),
          for (final review in reviews.take(20))
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.md),
              child: PubgetCard(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            review.username.isEmpty
                                ? AnimeCopy.of(context).pubgetUser
                                : review.username,
                            style: Theme.of(context).textTheme.titleMedium,
                          ),
                        ),
                        Text(
                          review.overall.toStringAsFixed(1),
                          style: Theme.of(context).textTheme.titleMedium
                              ?.copyWith(color: AppColors.gold),
                        ),
                      ],
                    ),
                    if (review.comment.isNotEmpty) ...<Widget>[
                      const SizedBox(height: AppSpacing.sm),
                      Text(review.comment),
                    ],
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: PubgetTextButton(
                        onPressed: social == null
                            ? null
                            : () => _submitReviewReport(context, social!, review),
                        semanticLabel: AnimeCopy.of(context).reportReview,
                        child: Text(AnimeCopy.of(context).reportLabel),
                      ),
                    ),
                  ],
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _submitReviewReport(
    BuildContext context,
    AnimeHubSocialProvider social,
    AnimeReview review,
  ) async {
    final copy = AnimeCopy.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final submitted = await promptAnimeReport(
      context,
      onSubmit: (reason) async {
        final result = await social.reportReview(
          targetUserId: review.userId,
          reason: reason,
        );
        return result.isSuccess;
      },
    );
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          submitted ? copy.reportSubmitted : copy.reportFailed,
        ),
      ),
    );
  }
}

class _CustomListControls extends StatelessWidget {
  const _CustomListControls({required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context) {
    final library = maybeAnimeLibrary(context);
    if (library == null) return const SizedBox.shrink();
    final lists = library.customLists;
    final copy = AnimeCopy.of(context);
    if (library.customLists.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          const SizedBox(height: AppSpacing.xl),
          Text(copy.addToList, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: AppSpacing.md),
          Wrap(
            key: const Key('custom-list-controls'),
            spacing: AppSpacing.sm,
            runSpacing: AppSpacing.sm,
            children: [
              for (final list in lists)
                PubgetSelectionChip(
                  label: list.name,
                  selected: library.isInCustomList(anime.id, list.id),
                  onSelected: library.saving
                      ? null
                      : (selected) {
                          if (selected) {
                            library.addToCustomList(
                              listId: list.id,
                              animeId: anime.id,
                              title: anime.title,
                            );
                          } else {
                            library.removeFromCustomList(
                              listId: list.id,
                              animeId: anime.id,
                            );
                          }
                        },
                ),
              PubgetSelectionChip(
                label: copy.newCustomList,
                selected: false,
                onSelected: library.saving
                    ? null
                    : (_) => _newListFromDetails(context, library, anime),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

Future<void> _newListFromDetails(
  BuildContext context,
  AnimeLibraryProvider library,
  Anime anime,
) async {
  final copy = AnimeCopy.of(context);
  final nameController = TextEditingController();
  final descriptionController = TextEditingController();
  var private = false;
  var error = '';
  await PubgetBottomSheet.show<void>(
    context,
    isScrollControlled: true,
    title: copy.newCustomList,
    child: StatefulBuilder(
      builder: (context, setSheetState) {
        return SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              PubgetTextField(
                controller: nameController,
                label: copy.customListName,
                onChanged: (_) {
                  if (error.isNotEmpty) setSheetState(() => error = '');
                },
              ),
              if (error.isNotEmpty) ...[
                const SizedBox(height: AppSpacing.sm),
                Text(error, style: Theme.of(context).textTheme.bodySmall),
              ],
              const SizedBox(height: AppSpacing.md),
              PubgetTextField(
                controller: descriptionController,
                label: copy.customListDescription,
                maxLines: 2,
              ),
              const SizedBox(height: AppSpacing.md),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(copy.privateList),
                subtitle: Text(copy.privateListHint),
                value: private,
                onChanged: (value) => setSheetState(() => private = value),
              ),
              const SizedBox(height: AppSpacing.lg),
              PubgetPrimaryButton(
                semanticLabel: copy.createList,
                onPressed: () async {
                  final name = nameController.text.trim();
                  if (name.isEmpty) {
                    setSheetState(() => error = copy.listNameRequired);
                    return;
                  }
                  await library.createCustomList(
                    name: name,
                    description: descriptionController.text.trim(),
                    private: private,
                    animeIds: <String>[anime.id],
                  );
                  if (context.mounted) Navigator.of(context).pop();
                },
                child: Text(copy.createList),
              ),
            ],
          ),
        );
      },
    ),
  );
}

Future<void> _openRating(
  BuildContext context,
  Anime anime,
  AnimeHubSocialProvider social,
) async {
  var scores = social.myRating?.criteria ?? AnimeCriteriaScores.empty;
  var comment = social.myRating?.comment ?? '';
  await PubgetBottomSheet.show<void>(
    context,
    isScrollControlled: true,
    title: AnimeCopy.of(context).rateAnime,
    child: StatefulBuilder(
      builder: (context, setSheetState) {
        return ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 560),
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Text(
                  AnimeCopy.of(
                    context,
                  ).overallScore(scores.overall.toStringAsFixed(1)),
                  style: Theme.of(context).textTheme.headlineSmall,
                ),
                const SizedBox(height: AppSpacing.lg),
                for (final criterion
                    in AnimeRatingCriterion.values) ...<Widget>[
                  Text(AnimeCopy.of(context).criterion(criterion)),
                  Slider(
                    min: 0,
                    max: 10,
                    divisions: 10,
                    value: scores.scoreFor(criterion).toDouble(),
                    label: '${scores.scoreFor(criterion)}',
                    onChanged: (value) {
                      setSheetState(() {
                        scores = scores.withScore(criterion, value.round());
                      });
                    },
                  ),
                  const SizedBox(height: AppSpacing.sm),
                ],
                PubgetTextArea(
                  hint: AnimeCopy.of(context).reviewHint,
                  onChanged: (value) => comment = value,
                ),
                const SizedBox(height: AppSpacing.lg),
                PubgetPrimaryButton(
                  onPressed: social.saving
                      ? null
                      : () async {
                          await social.saveRating(
                            criteria: scores,
                            title: anime.title,
                            imageUrl: anime.images.displayUrl,
                            comment: comment,
                          );
                          if (context.mounted) Navigator.of(context).pop();
                        },
                  semanticLabel: AnimeCopy.of(context).submitRating,
                  loading: social.saving,
                  child: Text(AnimeCopy.of(context).submitRating),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class _RelatedWorksSection extends StatelessWidget {
  const _RelatedWorksSection({required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context) {
    final relations = anime.relations;
    if (relations.isEmpty) return const SizedBox.shrink();
    final copy = AnimeCopy.of(context);
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(copy.relatedTitle, style: theme.textTheme.titleLarge),
          const SizedBox(height: AppSpacing.md),
          SizedBox(
            height: 116,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: relations.length,
              separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
              itemBuilder: (context, index) {
                final relation = relations[index];
                final isAnime = relation.isAnime;
                return SizedBox(
                  width: 220,
                  child: PubgetCard(
                    padding: EdgeInsets.zero,
                    onTap: isAnime
                        ? () => AnimeLinks.openDetails(context, relation.id)
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.all(AppSpacing.md),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: <Widget>[
                          Text(
                            copy.relation(relation.relation),
                            style: theme.textTheme.labelLarge?.copyWith(
                              color: AppColors.goldSheen,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: AppSpacing.xs),
                          Text(
                            relation.title,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.titleSmall,
                          ),
                          if (relation.type != null &&
                              relation.type!.isNotEmpty) ...<Widget>[
                            const SizedBox(height: AppSpacing.xs),
                            Text(
                              copy.typeLabel(relation.type),
                              style: theme.textTheme.bodySmall,
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _RelatedFanWorksSection extends StatelessWidget {
  const _RelatedFanWorksSection({required this.feed});

  final FanWorkFeedProvider? feed;

  @override
  Widget build(BuildContext context) {
    final current = feed;
    if (current == null) return const SizedBox.shrink();
    return ListenableBuilder(
      listenable: current,
      builder: (context, _) {
        final items = current.items;
        if (items.isEmpty) {
          if (current.state == LoadingState.loading ||
              current.state == LoadingState.refreshing) {
            return const Padding(
              padding: EdgeInsets.fromLTRB(
                AppSpacing.lg, AppSpacing.xl, AppSpacing.lg, 0,
              ),
              child: PubgetSkeleton.card(height: 150),
            );
          }
          if (current.state == LoadingState.error ||
              current.state == LoadingState.offline) {
            final copy = AnimeCopy.of(context);
            return Padding(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.lg, AppSpacing.xl, AppSpacing.lg, 0,
              ),
              child: PubgetErrorState(
                title: copy.unableToLoad,
                message: copy.checkConnection,
                failure: current.failure,
                onRetry: () => current.load(
                  animeId: current.animeId,
                  characterId: current.characterId,
                  refresh: true,
                ),
                retryLabel: copy.retry,
              ),
            );
          }
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(
            AppSpacing.lg,
            AppSpacing.xl,
            AppSpacing.lg,
            0,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              Text(
                AnimeCopy.of(context).relatedFanWorksTitle,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: AppSpacing.md),
              SizedBox(
                height: 280,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: items.take(8).length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(width: AppSpacing.sm),
                  itemBuilder: (context, index) => SizedBox(
                    width: 140,
                    child: FanWorkPreviewCard(work: items[index]),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _RelatedGroupsSection extends StatelessWidget {
  const _RelatedGroupsSection({
    required this.groups,
    required this.failed,
    required this.onRetry,
  });

  final List<Group> groups;
  final bool failed;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    if (groups.isEmpty && !failed) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.lg,
        AppSpacing.xl,
        AppSpacing.lg,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Text(
            AnimeCopy.of(context).relatedGroupsTitle,
            style: Theme.of(context).textTheme.titleLarge,
          ),
          if (failed) ...<Widget>[
            const SizedBox(height: AppSpacing.md),
            Text(AnimeCopy.of(context).checkConnection),
            PubgetTextButton(onPressed: onRetry, semanticLabel: AnimeCopy.of(context).retry, child: Text(AnimeCopy.of(context).retry)),
          ],
          const SizedBox(height: AppSpacing.md),
          for (final group in groups.take(5)) ...<Widget>[
            GroupListCard(group: group),
            const SizedBox(height: AppSpacing.sm),
          ],
        ],
      ),
    );
  }
}

AnimeLinkedGroupRepository? _animeLinkedGroups(BuildContext context) {
  try {
    final repository = Provider.of<GroupRepository>(context, listen: false);
    return repository is AnimeLinkedGroupRepository
        ? repository as AnimeLinkedGroupRepository
        : null;
  } on ProviderNotFoundException {
    return null;
  }
}

FanWorkRepository? _fanWorkRepository(BuildContext context) {
  try {
    return Provider.of<FanWorkRepository>(context, listen: false);
  } on ProviderNotFoundException {
    return null;
  }
}

EventRepository? _eventRepository(BuildContext context) {
  try {
    return Provider.of<EventRepository>(context, listen: false);
  } on ProviderNotFoundException {
    return null;
  }
}



class _FavoriteHeart extends StatelessWidget {
  const _FavoriteHeart({required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context) {
    final details = context.watch<AnimeDetailsProvider>();
    final library = maybeAnimeLibrary(context);
    final copy = AnimeCopy.of(context);
    final favorite = library?.entryFor(anime.id)?.favorite ?? details.isFavorite;
    return IconButton(
      key: const Key('anime-favorite-heart'),
      tooltip: favorite ? copy.favorited : copy.favorite,
      icon: Icon(
        favorite ? Icons.favorite : Icons.favorite_border,
        color: favorite ? AppColors.gold : null,
      ),
      onPressed: library == null || library.saving
          ? null
          : () async {
              final result = await library.setFavorite(
                animeId: anime.id,
                favorite: !favorite,
                title: anime.title,
              );
              if (!context.mounted || !result.isSuccess) return;
              final uid = context.read<AuthProvider>().currentUser?.id;
              if (uid != null) {
                await context.read<OnboardingProvider>().loadProfile(uid);
              }
            },
    );
  }
}

class _MoreMenu extends StatelessWidget {
  const _MoreMenu({required this.anime});

  final Anime anime;

  Future<void> _report(BuildContext context) async {
    final copy = AnimeCopy.of(context);
    final social = maybeAnimeHubSocial(context, listen: false);
    if (social == null) return;
    final messenger = ScaffoldMessenger.of(context);
    final submitted = await promptAnimeReport(
      context,
      onSubmit: (reason) async {
        final result = await social.reportAnime(reason: reason);
        return result.isSuccess;
      },
    );
    if (!context.mounted) return;
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          submitted ? copy.reportSubmitted : copy.reportFailed,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    return PopupMenuButton<String>(
      icon: const Icon(Icons.more_vert),
      onSelected: (value) async {
        switch (value) {
          case 'share':
            await AnimeLinks.share(context, anime.id, title: anime.title);
            break;
          case 'copy':
            await AnimeLinks.copyCanonical(context, anime.id);
            break;
          case 'report':
            await _report(context);
            break;
        }
      },
      itemBuilder: (context) => <PopupMenuEntry<String>>[
        PopupMenuItem<String>(
          value: 'share',
          child: Text(copy.share),
        ),
        PopupMenuItem<String>(
          value: 'copy',
          child: Text(copy.copyLink),
        ),
        PopupMenuItem<String>(
          value: 'report',
          child: Text(copy.reportLabel),
        ),
      ],
    );
  }
}
