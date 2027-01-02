import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../../app/app_router.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/links/pubget_links.dart';
import '../l10n/anime_copy.dart';
import '../l10n/anime_failure_copy.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../models/anime_models.dart';
import '../repositories/provider_chain_anime_repository.dart';
import 'anime_hub_widgets.dart';
import '../models/anime_rating_models.dart';
import '../providers/anime_hub_social_provider.dart';
import '../providers/anime_providers.dart';
import '../../kirari/data/kirari_repository.dart';

abstract final class AnimeLinks {
  static String hubPath() => '/anime';

  static String detailsPath(String animeId) => PubgetLinks.animePath(animeId);

  static String canonical(String animeId) => PubgetLinks.anime(animeId);

  static String catalogPath(AnimeCatalogKind kind) =>
      '/anime/browse?kind=${Uri.encodeComponent(kind.routeValue)}';

  static String genrePath(String genreId, {String? name}) {
    final encoded = Uri.encodeComponent(genreId);
    if (name == null || name.isEmpty) return '/anime/genre?genreId=$encoded';
    return '/anime/genre?genreId=$encoded&name=${Uri.encodeComponent(name)}';
  }

  static String seasonPath(int year, AnimeSeason season) =>
      '/anime/season?year=$year&season=${Uri.encodeComponent(season.name)}';

  static String studioPath(String studioId, {String? name}) {
    final encoded = Uri.encodeComponent(studioId);
    if (name == null || name.isEmpty) return '/anime/studio?studioId=$encoded';
    return '/anime/studio?studioId=$encoded&name=${Uri.encodeComponent(name)}';
  }

  static void openHub(BuildContext context) =>
      AppNavigation.go(context, hubPath());

  static void openDetails(BuildContext context, String animeId) =>
      AppNavigation.go(context, detailsPath(animeId));

  static String characterPath(String characterId) =>
      PubgetLinks.characterPath(characterId);

  static void openCharacter(BuildContext context, String characterId) =>
      AppNavigation.go(context, characterPath(characterId));

  /// Opens the unified Reel/Kirari viewer for a catalog-linked clip.
  static void openReel(BuildContext context, String reelId) =>
      AppNavigation.go(
        context,
        '/kirari/reel/${Uri.encodeComponent(reelId)}',
      );

  static String castPath(String animeId) =>
      '/anime/cast?animeId=${Uri.encodeComponent(animeId)}';

  static void openCast(BuildContext context, String animeId) =>
      AppNavigation.go(context, castPath(animeId));

  static void openCatalog(BuildContext context, AnimeCatalogKind kind) =>
      AppNavigation.go(context, catalogPath(kind));

  static void openGenre(BuildContext context, AnimeGenre genre) =>
      AppNavigation.go(context, genrePath(genre.id, name: genre.name));

  static void openStudio(BuildContext context, AnimeStudio studio) =>
      AppNavigation.go(context, studioPath(studio.id, name: studio.name));

  static void openSeason(
    BuildContext context, {
    required int year,
    required AnimeSeason season,
  }) => AppNavigation.go(context, seasonPath(year, season));

  static Future<void> copyCanonical(BuildContext context, String animeId) =>
      PubgetLinks.copy(
        context,
        canonical(animeId),
        type: 'anime',
        message: AnimeCopy.of(context).copied,
      );

  static Future<void> share(
    BuildContext context,
    String animeId, {
    String? title,
  }) => PubgetLinks.share(
    context,
    url: canonical(animeId),
    title: title,
    type: 'anime',
  );

  static Future<void> copyUrl(BuildContext context, String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    if (!context.mounted) return;
    PubgetSnackbars.showInfo(context, AnimeCopy.of(context).copied);
  }
}

class AnimeCachedBanner extends StatelessWidget {
  const AnimeCachedBanner({this.offline = false, super.key});

  final bool offline;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.sm,
        AppSpacing.md,
        0,
      ),
      child: PubgetCard(
        padding: const EdgeInsets.all(AppSpacing.md),
        child: Row(
          children: <Widget>[
            Icon(
              offline ? Icons.cloud_off_outlined : Icons.cached_outlined,
              color: Theme.of(context).colorScheme.secondary,
            ),
            const SizedBox(width: AppSpacing.sm),
            Expanded(
              child: Text(
                offline
                    ? AnimeCopy.of(context).offlineCached
                    : AnimeCopy.of(context).cachedBanner,
                style: Theme.of(context).textTheme.bodyMedium,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AnimePoster extends StatelessWidget {
  const AnimePoster({
    required this.images,
    this.width,
    this.height,
    this.memCacheWidth = 240,
    this.fit = BoxFit.cover,
    super.key,
  });

  final AnimeImages images;
  final double? width;
  final double? height;
  final int memCacheWidth;
  final BoxFit fit;

  @override
  Widget build(BuildContext context) {
    final url = images.thumbnailUrl ?? images.largeUrl ?? '';
    final radius = BorderRadius.circular(AppRadius.md);
    if (url.isEmpty) {
      return Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: radius,
        ),
        child: const Icon(Icons.movie_filter_outlined),
      );
    }
    return AppImageLoader(
      imageUrl: url,
      width: width,
      height: height,
      fit: fit,
      memCacheWidth: memCacheWidth,
      borderRadius: radius,
    );
  }
}

/// Compact Kirari card used by anime and character context rails.
class AnimeKirariReelCard extends StatelessWidget {
  const AnimeKirariReelCard({required this.reel, super.key});

  final KirariReel reel;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final theme = Theme.of(context);
    return SizedBox(
      width: 150,
      child: PubgetCard(
        padding: EdgeInsets.zero,
        onTap: () => AnimeLinks.openReel(context, reel.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            AspectRatio(
              aspectRatio: 16 / 10,
              child: AnimePoster(
                images: AnimeImages(thumbnailUrl: reel.coverUrl),
                memCacheWidth: 320,
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    reel.caption.isEmpty ? copy.relatedReels : reel.caption,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodyMedium,
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Row(
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          reel.creatorUsername.isEmpty
                              ? copy.pubgetUser
                              : reel.creatorUsername,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelSmall,
                        ),
                      ),
                      const Icon(Icons.favorite_border, size: 12),
                      const SizedBox(width: 4),
                      Text(
                        '${reel.likesCount}',
                        style: theme.textTheme.labelSmall,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

KirariRepository? maybeKirariRepository(
  BuildContext context, {
  bool listen = false,
}) {
  try {
    return Provider.of<KirariRepository>(context, listen: listen);
  } on ProviderNotFoundException {
    return null;
  }
}

class AnimePosterCard extends StatelessWidget {
  const AnimePosterCard({required this.anime, this.width = 128, super.key});

  final Anime anime;
  final double width;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SizedBox(
      width: width,
      child: PubgetCard(
        padding: EdgeInsets.zero,
        onTap: () => AnimeLinks.openDetails(context, anime.id),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Stack(
              children: <Widget>[
                AspectRatio(
                  aspectRatio: 2 / 3,
                  child: AnimePoster(images: anime.images, memCacheWidth: 320),
                ),
                Positioned(
                  top: 8,
                  left: 8,
                  child: AnimeScoreBadge(
                    malScore: anime.score,
                    community: maybeAnimeHubSocial(context)?.statsFor(anime.id),
                  ),
                ),
              ],
            ),
            Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    anime.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Text(
                    AnimeCopy.of(context).meta(anime),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class AnimeResultTile extends StatelessWidget {
  const AnimeResultTile({required this.anime, this.grid = false, super.key});

  final Anime anime;

  /// Hub layout: a poster tile that fills one cell of the three column grid.
  final bool grid;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (grid) {
      final social = maybeAnimeHubSocial(context);
      final stats = social?.statsFor(anime.id);
      final copy = AnimeCopy.of(context);
      return AnimeHubPosterCard(
        title: anime.title,
        imageUrl: anime.images.thumbnailUrl ?? anime.images.largeUrl ?? '',
        year: anime.year,
        subtitle: copy.meta(anime),
        rating: stats != null && stats.averageScore > 0
            ? (stats.averageScore * 10).round()
            : null,
        heroTag: animePosterHeroTag(anime.id),
        onTap: () => AnimeLinks.openDetails(context, anime.id),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        0,
        AppSpacing.md,
        AppSpacing.sm,
      ),
      child: PubgetCard(
        padding: EdgeInsets.zero,
        onTap: () => AnimeLinks.openDetails(context, anime.id),
        child: SizedBox(
          height: 112,
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 80,
                child: AnimePoster(images: anime.images, memCacheWidth: 160),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.all(AppSpacing.sm),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        anime.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      Text(
                        AnimeCopy.of(context).meta(anime),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall,
                      ),
                      const Spacer(),
                      Row(
                        children: <Widget>[
                          AnimeScoreBadge(
                            malScore: anime.score,
                            community: maybeAnimeHubSocial(
                              context,
                            )?.statsFor(anime.id),
                          ),
                          if (anime.studios.isNotEmpty) ...<Widget>[
                            const SizedBox(width: AppSpacing.sm),
                            Expanded(
                              child: Text(
                                anime.studios.first,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: theme.textTheme.labelSmall,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AnimeHorizontalStrip extends StatelessWidget {
  const AnimeHorizontalStrip({
    required this.title,
    required this.items,
    required this.state,
    this.subtitle,
    this.onSeeAll,
    this.onRetry,
    this.failure,
    this.posterWidth = 128,
    this.highlightFirst = false,
    super.key,
  });

  final String title;
  final String? subtitle;
  final List<Anime> items;
  final LoadingState state;
  final VoidCallback? onSeeAll;
  final VoidCallback? onRetry;
  final String? failure;
  final double posterWidth;
  final bool highlightFirst;

  double get _stripHeight {
    final width = highlightFirst ? posterWidth + 28 : posterWidth;
    return width * 1.5 + 86;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.xl),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            child: Row(
              children: <Widget>[
                Container(
                  width: 4,
                  height: 22,
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(99),
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: <Color>[Color(0xFFF4D37D), Color(0xFF6C3FC5)],
                    ),
                  ),
                ),
                const SizedBox(width: AppSpacing.sm),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Text(
                        title,
                        style: theme.textTheme.headlineSmall?.copyWith(
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                      if (subtitle != null && subtitle!.isNotEmpty) ...<Widget>[
                        const SizedBox(height: 2),
                        Text(subtitle!, style: theme.textTheme.bodySmall),
                      ],
                    ],
                  ),
                ),
                if (onSeeAll != null)
                  PubgetTextButton(
                    onPressed: onSeeAll,
                    semanticLabel: AnimeCopy.of(context).seeAll,
                    child: Text(AnimeCopy.of(context).seeAll),
                  ),
              ],
            ),
          ),
          const SizedBox(height: AppSpacing.sm),
          if (state == LoadingState.loading && items.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetSkeleton.card(height: 180),
            )
          else if (state == LoadingState.error && items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetErrorState(
                title: AnimeCopy.of(context).unableToLoad,
                message: failure ?? AnimeCopy.of(context).checkConnection,
                onRetry: onRetry,
                retryLabel: AnimeCopy.of(context).retry,
              ),
            )
          else if (items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetEmptyState(
                title: AnimeCopy.of(context).emptyCatalog,
                icon: Icons.movie_filter_outlined,
              ),
            )
          else
            SizedBox(
              height: _stripHeight,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                scrollDirection: Axis.horizontal,
                itemCount: items.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: AppSpacing.md),
                itemBuilder: (context, index) => AnimePosterCard(
                  anime: items[index],
                  width: highlightFirst && index == 0
                      ? posterWidth + 28
                      : posterWidth,
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class AnimeHomeStrip extends StatelessWidget {
  const AnimeHomeStrip({super.key});

  @override
  Widget build(BuildContext context) {
    final hub = context.watch<AnimeHubProvider>();
    if (hub.state == LoadingState.initial) {
      Future<void>.microtask(hub.load);
    }
    final seasonal = hub.section(AnimeCatalogKind.thisSeason);
    final trending = seasonal.items;
    final copy = AnimeCopy.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: AppSpacing.lg),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          PubgetSectionHeader(
            title: AppStrings.of(context).sectionAnime,
            actionLabel: copy.seeAll,
            onAction: () => AnimeLinks.openHub(context),
          ),
          const SizedBox(height: AppSpacing.sm),
          if ((seasonal.state == LoadingState.initial ||
                  seasonal.state == LoadingState.loading) &&
              trending.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetSkeleton.card(height: 180),
            )
          else if (seasonal.state == LoadingState.error && trending.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetErrorState(
                title: copy.unableToLoad,
                message: animeFailureMessage(copy, seasonal.failure),
                failure: seasonal.failure,
                onRetry: () => hub.ensureSectionLoaded(
                  AnimeCatalogKind.thisSeason,
                  refresh: true,
                ),
                retryLabel: copy.retry,
              ),
            )
          else if (seasonal.state == LoadingState.offline && trending.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetOfflineState(
                message: copy.checkConnection,
                onRetry: () => hub.ensureSectionLoaded(
                  AnimeCatalogKind.thisSeason,
                  refresh: true,
                ),
              ),
            )
          else if (trending.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetEmptyState(
                title: copy.emptyCatalog,
                icon: Icons.movie_filter_outlined,
              ),
            )
          else
            SizedBox(
              height: 250,
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
                scrollDirection: Axis.horizontal,
                itemCount: trending.length,
                separatorBuilder: (_, _) =>
                    const SizedBox(width: AppSpacing.sm),
                itemBuilder: (context, index) =>
                    AnimePosterCard(anime: trending[index]),
              ),
            ),
        ],
      ),
    );
  }
}

class AnimePaginatedList extends StatefulWidget {
  const AnimePaginatedList({
    required this.list,
    this.header,
    this.itemBuilder,
    this.alwaysScrollable = false,
    super.key,
  });

  final AnimeListProvider list;
  final Widget? header;
  final bool alwaysScrollable;

  /// Overrides the default poster-wall tile. Ranking pages pass a list-shaped
  /// card here instead of forking the whole paginated scroller.
  final NullableIndexedWidgetBuilder? itemBuilder;

  @override
  State<AnimePaginatedList> createState() => _AnimePaginatedListState();
}

class _AnimePaginatedListState extends State<AnimePaginatedList> {
  final ScrollController _controller = ScrollController();
  bool _autoFilling = false;

  AnimeListProvider get list => widget.list;

  @override
  void initState() {
    super.initState();
    _controller.addListener(_maybeAutoFill);
    widget.list.addListener(_refreshCommunityStats);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _refreshCommunityStats(),
    );
  }

  @override
  void dispose() {
    widget.list.removeListener(_refreshCommunityStats);
    _controller
      ..removeListener(_maybeAutoFill)
      ..dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(AnimePaginatedList oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.list != widget.list) {
      oldWidget.list.removeListener(_refreshCommunityStats);
      widget.list.addListener(_refreshCommunityStats);
    }
  }

  /// Keeps the poster wall's score badges honest: when a page of titles lands,
  /// ask the social provider for their real community aggregates in one batch.
  /// The provider de-dupes, so this is cheap to fire on every list update.
  void _refreshCommunityStats() {
    if (!mounted) return;
    if (list.state != LoadingState.loaded || list.items.isEmpty) return;
    final ids = <String>[for (final anime in list.items) anime.id];
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      maybeAnimeHubSocial(context, listen: false)?.loadStatsFor(ids);
    });
  }

  /// Keeps pulling pages until the grid is taller than the viewport.
  ///
  /// Without this, a page that arrives while the device is offline, or a
  /// provider that returns a short first page, leaves the user staring at blank
  /// space with no scrollbar to trigger the next page. Guarded so only one
  /// extra request is ever in flight.
  void _maybeAutoFill() {
    if (_autoFilling) return;
    if (!_controller.hasClients) return;
    if (list.state != LoadingState.loaded) return;
    if (!list.hasNextPage) return;
    if (_controller.position.maxScrollExtent > 0) return;
    _autoFilling = true;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      await list.loadMore();
      _autoFilling = false;
    });
  }

  @override
  Widget build(BuildContext context) {
    final providerStatus = context.watch<ValueNotifier<AnimeProviderStatus>>();
    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification.metrics.pixels >
            notification.metrics.maxScrollExtent - 420) {
          list.loadMore();
        }
        return false;
      },
      // Spec: three columns with infinite scroll. The header, the cached
      // banner and the footer states stay full width above and below the grid.
      child: CustomScrollView(
        controller: _controller,
        physics: widget.alwaysScrollable
            ? const AlwaysScrollableScrollPhysics()
            : null,
        slivers: <Widget>[
          if (widget.header != null) SliverToBoxAdapter(child: widget.header!),
          if (list.fromCache)
            SliverToBoxAdapter(
              child: AnimeCachedBanner(
                offline: list.state == LoadingState.offline,
              ),
            ),
          SliverToBoxAdapter(
            child: ValueListenableBuilder<AnimeProviderStatus>(
              valueListenable: providerStatus,
              builder: (context, status, _) {
                if (status != AnimeProviderStatus.secondary) {
                  return const SizedBox.shrink();
                }
                return Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: AppSpacing.md,
                    vertical: AppSpacing.sm,
                  ),
                  child: Text(
                    AnimeCopy.of(context).backupProviderBanner,
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: Theme.of(context).colorScheme.secondary,
                    ),
                  ),
                );
              },
            ),
          ),
          SliverPadding(
            padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
            // A custom item builder means a row-shaped card, which cannot live
            // in the three-column poster grid, so the sliver switches shape.
            sliver: widget.itemBuilder == null
                ? SliverLayoutBuilder(
                    builder: (context, constraints) {
                      final columns = constraints.crossAxisExtent >= 900
                          ? 5
                          : constraints.crossAxisExtent >= 640
                          ? 4
                          : 3;
                      final spacing = AppSpacing.md;
                      final cellWidth =
                          (constraints.crossAxisExtent -
                              spacing * (columns - 1)) /
                          columns;
                      final textScale = MediaQuery.textScalerOf(context)
                          .scale(1)
                          .clamp(1.0, 2.0)
                          .toDouble();
                      return SliverGrid(
                        gridDelegate:
                            SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: columns,
                              mainAxisSpacing: spacing,
                              crossAxisSpacing: spacing,
                              mainAxisExtent:
                                  cellWidth * 4 / 3 + (82 * textScale),
                            ),
                        delegate: SliverChildBuilderDelegate(
                          (context, index) => AnimeResultTile(
                            anime: list.items[index],
                            grid: true,
                          ),
                          childCount: list.items.length,
                        ),
                      );
                    },
                  )
                : SliverList(
                    delegate: SliverChildBuilderDelegate(
                      (context, index) => Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: AppSpacing.sm,
                        ),
                        child: widget.itemBuilder!(context, index),
                      ),
                      childCount: list.items.length,
                    ),
                  ),
          ),
          SliverToBoxAdapter(child: _PaginationFooter(list: list)),
        ],
      ),
    );
  }
}

/// End-of-list, loading-more and page-failure states for a paginated grid.
class _PaginationFooter extends StatelessWidget {
  const _PaginationFooter({required this.list});

  final AnimeListProvider list;

  @override
  Widget build(BuildContext context) {
    if (list.state == LoadingState.loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: PubgetPageLoading(compact: true),
      );
    }
    if (list.pageFailure != null) {
      return PubgetErrorState(
        title: AnimeCopy.of(context).unableToLoad,
        failure: list.pageFailure,
        onRetry: list.retryLoadMore,
        retryLabel: AnimeCopy.of(context).retry,
      );
    }
    if (!list.hasNextPage && list.items.isNotEmpty) {
      return Padding(
        padding: const EdgeInsets.all(AppSpacing.lg),
        child: Center(child: Text(AnimeCopy.of(context).endOfList)),
      );
    }
    return const SizedBox.shrink();
  }
}

class AnimeScoreBadge extends StatelessWidget {
  const AnimeScoreBadge({
    this.malScore,
    this.community,
    this.large = false,
    super.key,
  });

  final double? malScore;
  final AnimeCommunityStats? community;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final scores = AnimeDisplayedScore.resolveAll(
      malScore: malScore,
      community: community,
    );
    if (scores.isEmpty) return const SizedBox.shrink();
    return Column(
      key: const Key('score-badge-stack'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (var index = 0; index < scores.length; index++) ...<Widget>[
          if (index > 0) SizedBox(height: large ? 4 : 3),
          _AnimeScorePill(score: scores[index], large: large),
        ],
      ],
    );
  }
}

class _AnimeScorePill extends StatelessWidget {
  const _AnimeScorePill({required this.score, required this.large});

  final AnimeDisplayedScore score;
  final bool large;

  @override
  Widget build(BuildContext context) {
    final isApp = score.source == AnimeScoreSource.app;
    final theme = Theme.of(context);
    return DecoratedBox(
      key: Key(isApp ? 'score-badge-app' : 'score-badge-mal'),
      decoration: BoxDecoration(
        color: AppColors.royalNight.withValues(alpha: 0.88),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(
          color: isApp ? AppColors.goldSheen : const Color(0xFF2E51A2),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: large ? 10 : 8,
          vertical: large ? 5 : 3,
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: large ? 18 : 16,
              height: large ? 18 : 16,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: isApp ? AppColors.gold : const Color(0xFF2E51A2),
                shape: BoxShape.circle,
              ),
              child: Text(
                score.badge,
                style: theme.textTheme.labelSmall?.copyWith(
                  color: Colors.white,
                  fontWeight: FontWeight.w900,
                  fontSize: large ? 11 : 10,
                ),
              ),
            ),
            const SizedBox(width: 6),
            Text(
              score.value.toStringAsFixed(1),
              style:
                  (large
                          ? theme.textTheme.titleMedium
                          : theme.textTheme.labelSmall)
                      ?.copyWith(
                        color: AppColors.goldPale,
                        fontWeight: FontWeight.w800,
                      ),
            ),
          ],
        ),
      ),
    );
  }
}
