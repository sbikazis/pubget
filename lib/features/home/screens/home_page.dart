import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_router.dart';
import '../../../app/app_shell_scope.dart';
import '../../../core/branding/pubget_logo.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../authentication/providers/onboarding_provider.dart';
import '../../economy/models/economy_types.dart';
import '../../economy/providers/economy_provider.dart';
import '../../economy/widgets/economy_widgets.dart';
import '../../events/models/event_models.dart';
import '../../events/providers/event_providers.dart';
import '../../events/widgets/home_event_card.dart';
import '../../fan_works/providers/fan_work_providers.dart';
import '../../fan_works/widgets/home_fan_work_card.dart';
import '../../notifications/providers/unread_engine.dart';
import '../../kirari/data/kirari_repository.dart';
import '../../kirari/l10n/kirari_copy.dart';
import '../../../core/links/pubget_links.dart';
import '../models/home_models.dart';
import '../providers/home_provider.dart';
import '../widgets/home_luxury_tiles.dart';
import '../widgets/home_ranked_sections.dart';
import '../../achievements/widgets/home_achievements_strip.dart';
import '../../anime/l10n/anime_copy.dart';
import '../../anime/models/anime_models.dart';
import '../../anime/providers/anime_providers.dart';
import '../../anime/widgets/anime_widgets.dart';

/// One entry per concrete Home surface. Keeping the tree as tokens lets the
/// sliver list build only the sections that are actually near the viewport.
enum _HomeSectionToken {
  promoted,
  reels,
  ad,
  people,
  suggested,
  rising,
  events,
  fanWorks,
  currentSeasonAnime,
  animeOfWeek,
  popularCharacters,
  risingCreators,
  friendsActivity,
  freshestContent,
  achievementsProgress,
  trailingSpace,
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  @override
  void initState() {
    super.initState();
    final auth = context.read<AuthProvider>();
    final home = context.read<HomeProvider>();
    final uid = auth.currentUser?.id;
    if (uid != null) {
      Future<void>.microtask(() => home.load(uid));
      final economy = maybeEconomy(context, listen: false);
      if (economy != null) {
        Future<void>.microtask(economy.load);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final profile = context.watch<OnboardingProvider>().profile;
    final auth = context.watch<AuthProvider>();
    final home = context.watch<HomeProvider>();
    final unread = context.watch<UnreadEngine>();
    final economy = maybeEconomy(context);
    final copy = AppStrings.of(context);
    final name =
        profile?.displayName ?? profile?.username ?? auth.currentUser?.email;
    final tokens = <_HomeSectionToken>[
      // §5.2.1: promoted groups are pinned. §5.2.2: the reels surface follows.
      _HomeSectionToken.promoted,
      _HomeSectionToken.reels,
      if (economy != null) _HomeSectionToken.ad,
      // §5.2.3: the rest comes from the provider's rotated display order.
      ...home.displayOrder
          .skip(1)
          .map(_tokenFor)
          .whereType<_HomeSectionToken>(),
      _HomeSectionToken.trailingSpace,
    ];
    return Scaffold(
      backgroundColor: Colors.transparent,
      appBar: HomeTopBar(
        name: name,
        avatarUrl: profile?.avatarUrl ?? auth.currentUser?.avatarUrl,
        frameId: economy?.equipped.frameId,
        coins: economy?.coins,
        notifyCount: unread.notifications,
      ),
      body: PubgetAtmosphere(
        child: RefreshIndicator(
          onRefresh: home.refresh,
          child: CustomScrollView(
            slivers: <Widget>[
              // §25/§33: one lazy sliver list instead of eagerly constructing
              // every section body on the first frame.
              SliverList.builder(
                itemCount: tokens.length,
                itemBuilder: (context, index) =>
                    _buildSection(tokens[index], copy),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Kinds without a real surface yet are skipped rather than padded with
  /// fabricated content (§5.4).
  _HomeSectionToken? _tokenFor(HomeSectionKind kind) => switch (kind) {
    HomeSectionKind.recommendedPeople => _HomeSectionToken.people,
    HomeSectionKind.recommendedGroups => _HomeSectionToken.suggested,
    HomeSectionKind.risingGroups => _HomeSectionToken.rising,
    HomeSectionKind.eventsPlaceholder => _HomeSectionToken.events,
    HomeSectionKind.fanWorksPlaceholder => _HomeSectionToken.fanWorks,
    HomeSectionKind.animePlaceholder => _HomeSectionToken.currentSeasonAnime,
    HomeSectionKind.animeOfWeek => _HomeSectionToken.animeOfWeek,
    HomeSectionKind.popularCharacters => _HomeSectionToken.popularCharacters,
    HomeSectionKind.risingCreators => _HomeSectionToken.risingCreators,
    HomeSectionKind.friendsActivity => _HomeSectionToken.friendsActivity,
    HomeSectionKind.freshestContent => _HomeSectionToken.freshestContent,
    HomeSectionKind.achievementsProgress =>
      _HomeSectionToken.achievementsProgress,
    _ => null,
  };

  Widget _buildSection(_HomeSectionToken token, AppStrings copy) =>
      switch (token) {
        _HomeSectionToken.promoted => _GroupSection(
          key: const Key('home-promoted'),
          title: copy.sectionPromoted,
          kind: HomeSectionKind.promotedGroups,
          finish: HomeGroupFinish.gold,
        ),
        _HomeSectionToken.reels => const _KirariDiscoverySection(),
        _HomeSectionToken.ad => const _HomeAdSlot(),
        _HomeSectionToken.people => const _PeopleSection(),
        _HomeSectionToken.suggested => _GroupSection(
          key: const Key('home-suggested'),
          title: copy.sectionRecommended,
          kind: HomeSectionKind.recommendedGroups,
          finish: HomeGroupFinish.silver,
        ),
        _HomeSectionToken.rising => _GroupSection(
          key: const Key('home-rising'),
          title: copy.sectionRising,
          kind: HomeSectionKind.risingGroups,
          finish: HomeGroupFinish.rising,
        ),
        _HomeSectionToken.events => const _EventsSection(),
        _HomeSectionToken.fanWorks => const _FanWorksSection(),
        _HomeSectionToken.currentSeasonAnime => const _CurrentSeasonAnimeSection(),
        _HomeSectionToken.animeOfWeek => HomeRankedSection(
          kind: HomeSectionKind.animeOfWeek,
          title: copy.sectionAnimeOfTheWeek,
          seeMoreRoute: '/anime',
        ),
        _HomeSectionToken.popularCharacters => HomeRankedSection(
          kind: HomeSectionKind.popularCharacters,
          title: copy.sectionPopularCharacters,
          seeMoreRoute: '/anime',
        ),
        _HomeSectionToken.risingCreators => HomeRankedSection(
          kind: HomeSectionKind.risingCreators,
          title: copy.sectionRisingCreators,
          seeMoreRoute: '/search',
        ),
        _HomeSectionToken.friendsActivity => HomeRankedSection(
          kind: HomeSectionKind.friendsActivity,
          title: copy.sectionFriendsActivity,
          seeMoreRoute: '/search',
        ),
        _HomeSectionToken.freshestContent => HomeRankedSection(
          kind: HomeSectionKind.freshestContent,
          title: copy.sectionFreshestContent,
          seeMoreRoute: '/edits',
        ),
        _HomeSectionToken.achievementsProgress => _SectionFrame(
          title: copy.sectionAchievements,
          actionLabel: copy.seeMore,
          onAction: () => AppNavigation.go(context, '/achievements'),
          child: HomeAchievementsStrip(
            onSeeAll: () => AppNavigation.go(context, '/achievements'),
          ),
        ),
        _HomeSectionToken.trailingSpace => const SizedBox(
          height: AppSpacing.xl,
        ),
      };
}

class HomeTopBar extends StatelessWidget implements PreferredSizeWidget {
  const HomeTopBar({
    required this.name,
    required this.avatarUrl,
    required this.frameId,
    required this.coins,
    required this.notifyCount,
    super.key,
  });

  final String? name;
  final String? avatarUrl;
  final String? frameId;
  final int? coins;
  final int notifyCount;

  static const barHeight = 56.0;
  static const iconSize = 36.0;
  static const logoSize = 54.0;
  static const edgePad = 8.0;

  bool get _showCoins => coins != null;

  @override
  Size get preferredSize => const Size.fromHeight(barHeight);

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    // Master Spec §4.1 fixes this RTL order: logo, coins+, Dragon Store,
    // search, notifications with a counted badge, avatar, then the drawer.
    // Settings deliberately lives in the drawer, not in this crowded row.
    return AppBar(
      automaticallyImplyLeading: false,
      toolbarHeight: barHeight,
      titleSpacing: 0,
      clipBehavior: Clip.none,
      title: SizedBox(
        height: barHeight,
        width: double.infinity,
        child: Align(
          alignment: AlignmentDirectional.centerStart,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: edgePad),
              // The shell owns Directionality. Forcing RTL here mirrored the
              // entire bar in English while the rest of the app stayed LTR.
              child: Row(
                mainAxisSize: MainAxisSize.max,
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: <Widget>[
                  const PubgetLogoMark(key: Key('home-logo'), size: logoSize),
                  if (_showCoins)
                    Flexible(
                      child: FittedBox(
                        fit: BoxFit.scaleDown,
                        alignment: AlignmentDirectional.centerStart,
                        child: PubgetKatanaCoinChip(
                          balance: coins!,
                          tooltip: copy.store,
                          compact: true,
                          onPressed: () => AppNavigation.go(context, '/store'),
                        ),
                      ),
                    ),
                  PubgetLuxuryStoreButton(
                    tooltip: copy.store,
                    size: iconSize,
                    onPressed: () => AppNavigation.go(context, '/store'),
                  ),
                  PubgetLuxurySearchButton(
                    tooltip: copy.search,
                    size: iconSize,
                    onPressed: () => AppNavigation.go(context, '/search'),
                  ),
                  PubgetLuxuryNotifyButton(
                    tooltip: copy.notifications,
                    badge: notifyCount,
                    size: iconSize,
                    onPressed: () =>
                        AppNavigation.go(context, '/notifications'),
                  ),
                  _BarIconBox(
                    child: GestureDetector(
                      key: const Key('home-avatar'),
                      onTap: () => AppNavigation.go(context, '/profile'),
                      child: FittedBox(
                        child: EquippedAvatar(
                          imageUrl: avatarUrl,
                          name: name,
                          frameId: frameId,
                          size: PubgetAvatarSize.nav,
                          compactFrame: true,
                        ),
                      ),
                    ),
                  ),
                  const _BarIconBox(child: AppShellMenuButton(size: iconSize)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _BarIconBox extends StatelessWidget {
  const _BarIconBox({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return SizedBox.square(dimension: HomeTopBar.iconSize, child: child);
  }
}

class _GroupSection extends StatelessWidget {
  const _GroupSection({
    required this.title,
    required this.kind,
    required this.finish,
    super.key,
  });

  final String title;
  final HomeSectionKind kind;
  final HomeGroupFinish finish;

  @override
  Widget build(BuildContext context) {
    final home = context.watch<HomeProvider>();
    final state = home.section(kind);
    if (state.state == LoadingState.initial) {
      Future<void>.microtask(() => home.ensureLoaded(kind));
    }
    return _SectionFrame(
      title: title,
      actionLabel: AppStrings.of(context).seeMore,
      onAction: () => AppNavigation.go(context, '/groups'),
      child: _stateChild(
        context,
        state: state,
        kind: kind,
        loaded: HomeHorizontalStrip(
          height: 214,
          itemCount: state.groups.length + (state.hasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= state.groups.length) {
              return _MoreCell(
                loading: state.state == LoadingState.loadingMore,
                onPressed: () => home.loadMore(kind),
              );
            }
            return HomeSquareGroupCard(
              group: state.groups[index],
              finish: finish,
            );
          },
        ),
      ),
    );
  }
}

class _PeopleSection extends StatelessWidget {
  const _PeopleSection();

  @override
  Widget build(BuildContext context) {
    final home = context.watch<HomeProvider>();
    const kind = HomeSectionKind.recommendedPeople;
    final state = home.section(kind);
    if (state.state == LoadingState.initial) {
      Future<void>.microtask(() => home.ensureLoaded(kind));
    }
    final copy = AppStrings.of(context);
    return _SectionFrame(
      key: const Key('home-people'),
      title: copy.sectionPeople,
      actionLabel: copy.seeMore,
      onAction: () => AppNavigation.go(context, '/search'),
      child: _stateChild(
        context,
        state: state,
        kind: kind,
        loaded: HomeHorizontalStrip(
          height: 188,
          itemCount: state.people.length + (state.hasMore ? 1 : 0),
          itemBuilder: (context, index) {
            if (index >= state.people.length) {
              return _MoreCell(
                loading: state.state == LoadingState.loadingMore,
                onPressed: () => home.loadMore(kind),
              );
            }
            return HomePersonCard(person: state.people[index]);
          },
        ),
      ),
    );
  }
}

class _CurrentSeasonAnimeSection extends StatelessWidget {
  const _CurrentSeasonAnimeSection();

  @override
  Widget build(BuildContext context) {
    final hub = context.watch<AnimeHubProvider>();
    const kind = AnimeCatalogKind.thisSeason;
    final section = hub.section(kind);
    if (section.state == LoadingState.initial) {
      Future<void>.microtask(() => hub.ensureSectionLoaded(kind));
    }
    final copy = AnimeCopy.of(context);
    Widget content;
    if ((section.state == LoadingState.initial ||
            section.state == LoadingState.loading ||
            section.state == LoadingState.refreshing) &&
        section.items.isEmpty) {
      content = const Padding(
        padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetSkeleton.card(height: 190),
      );
    } else if (section.state == LoadingState.error && section.items.isEmpty) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetErrorState(
          title: copy.unableToLoad,
          failure: section.failure,
          onRetry: () => hub.ensureSectionLoaded(kind, refresh: true),
          retryLabel: copy.retry,
        ),
      );
    } else if (section.state == LoadingState.offline &&
        section.items.isEmpty) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetOfflineState(
          message: copy.checkConnection,
          onRetry: () => hub.ensureSectionLoaded(kind, refresh: true),
        ),
      );
    } else if (section.items.isEmpty) {
      content = Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetEmptyState(
          compact: true,
          title: copy.emptyCatalog,
        ),
      );
    } else {
      content = HomeHorizontalStrip(
        height: 238,
        itemCount: section.items.length,
        itemBuilder: (context, index) {
          final anime = section.items[index];
          return _CurrentSeasonAnimeCard(anime: anime);
        },
      );
    }
    return _SectionFrame(
      title: copy.catalog(kind),
      actionLabel: copy.seeAll,
      onAction: () => AnimeLinks.openCatalog(context, kind),
      child: content,
    );
  }
}

class _CurrentSeasonAnimeCard extends StatelessWidget {
  const _CurrentSeasonAnimeCard({required this.anime});

  final Anime anime;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 132,
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => AnimeLinks.openDetails(context, anime.id),
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: <Widget>[
              ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: AnimePoster(
                  images: anime.images,
                  width: 128,
                  height: 176,
                ),
              ),
              const SizedBox(height: AppSpacing.xs),
              Text(
                anime.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Theme.of(context).textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _EventsSection extends StatelessWidget {
  const _EventsSection();

  @override
  Widget build(BuildContext context) {
    final list = context.watch<EventListProvider>();
    if (list.state == LoadingState.initial) {
      Future<void>.microtask(list.loadHome);
    }
    final copy = AppStrings.of(context);
    if (list.state == LoadingState.error &&
        list.active.isEmpty &&
        list.upcoming.isEmpty) {
      return _SectionFrame(
        title: copy.sectionEvents,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: PubgetErrorState(
            title: copy.sectionFailed,
            failure: list.failure,
            onRetry: list.loadHome,
          ),
        ),
      );
    }
    if (list.state == LoadingState.offline &&
        list.active.isEmpty &&
        list.upcoming.isEmpty) {
      return _SectionFrame(
        title: copy.sectionEvents,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: PubgetOfflineState(
            failure: list.failure,
            onRetry: list.loadHome,
          ),
        ),
      );
    }
    if (list.state == LoadingState.loading &&
        list.active.isEmpty &&
        list.upcoming.isEmpty) {
      return _SectionFrame(
        title: copy.sectionEvents,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: PubgetSkeleton.card(height: 160),
        ),
      );
    }
    final now = DateTime.now();
    final recent = list.recent.where((event) {
      final end = event.endAt;
      return end != null && now.difference(end) <= const Duration(hours: 24);
    });
    final picked = HomeEventsSection.pickHome(<PubgetEvent>[
      ...list.active,
      ...list.upcoming,
      ...recent,
    ], now);
    if (picked.isEmpty) {
      return _SectionFrame(
        title: copy.sectionEvents,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
          child: PubgetEmptyState(
            compact: true,
            title: copy.nothingHereYet,
            action: PubgetTextButton(
              onPressed: () => AppNavigation.go(context, '/events'),
              semanticLabel: copy.seeMore,
              child: Text(copy.seeMore),
            ),
          ),
        ),
      );
    }
    return HomeEventsSection(events: picked);
  }
}

class _FanWorksSection extends StatelessWidget {
  const _FanWorksSection();

  @override
  Widget build(BuildContext context) {
    final feed = context.watch<FanWorkFeedProvider>();
    if (feed.state == LoadingState.initial) {
      Future<void>.microtask(feed.load);
    }
    final copy = AppStrings.of(context);
    final works = diversifyFanWorks(feed.items);
    return _SectionFrame(
      key: const Key('home-fan-works'),
      title: copy.sectionFanWorks,
      child: feed.state == LoadingState.loading && feed.items.isEmpty
          ? const _SkeletonSection()
          : feed.state == LoadingState.error && feed.items.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetErrorState(
                title: copy.sectionFailed,
                failure: feed.failure,
                onRetry: () => feed.load(refresh: true),
              ),
            )
          : feed.state == LoadingState.offline && feed.items.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetOfflineState(
                failure: feed.failure,
                onRetry: () => feed.load(refresh: true),
              ),
            )
          : works.isEmpty
          ? Padding(
              padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
              child: PubgetEmptyState(
                compact: true,
                title: copy.nothingHereYet,
              ),
            )
          : HomeHorizontalStrip(
              height: 286,
              itemCount: works.length + 1,
              itemBuilder: (context, index) {
                if (index == works.length) {
                  return const HomeFanWorksSeeAllCard();
                }
                return HomeFanWorkCard(work: works[index]);
              },
            ),
    );
  }
}

class _SectionFrame extends StatelessWidget {
  const _SectionFrame({
    required this.title,
    required this.child,
    this.actionLabel,
    this.onAction,
    super.key,
  });

  final String title;
  final Widget child;
  final String? actionLabel;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          PubgetSectionHeader(
            title: title,
            actionLabel: actionLabel,
            onAction: onAction,
          ),
          child,
        ],
      ),
    );
  }
}

Widget _stateChild(
  BuildContext context, {
  required HomeSectionState state,
  required HomeSectionKind kind,
  required Widget loaded,
}) {
  final copy = AppStrings.of(context);
  final home = context.read<HomeProvider>();
  if (state.state == LoadingState.loading && !state.hasContent) {
    return const _SkeletonSection();
  }
  if (state.state == LoadingState.error && !state.hasContent) {
    return PubgetErrorState(
      title: copy.sectionFailed,
      message: copy.tryAgainShort,
      failure: state.failure,
      onRetry: () => home.retrySection(kind),
    );
  }
  if (state.state == LoadingState.empty) {
    return PubgetEmptyState(
      compact: true,
      title: copy.nothingHereYet,
      message: kind == HomeSectionKind.recommendedPeople
          ? copy.findPeopleHint
          : copy.discoverGroupsHint,
      action: PubgetTextButton(
        onPressed: () => AppNavigation.go(
          context,
          kind == HomeSectionKind.recommendedPeople ? '/search' : '/groups',
        ),
        semanticLabel: kind == HomeSectionKind.recommendedPeople
            ? copy.searchPeople
            : copy.exploreGroups,
        child: Text(
          kind == HomeSectionKind.recommendedPeople
              ? copy.searchPeople
              : copy.exploreGroups,
        ),
      ),
    );
  }
  // The provider deliberately keeps cached rows and marks the section offline
  // when a refresh fails. Show the rows, but never pretend the signal is fresh.
  if (state.state == LoadingState.offline && state.hasContent) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PubgetStaleBanner(onRetry: () => home.retrySection(kind)),
        loaded,
      ],
    );
  }
  return loaded;
}

class _MoreCell extends StatelessWidget {
  const _MoreCell({required this.loading, required this.onPressed});

  final bool loading;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 120,
      child: Center(
        child: loading
            ? const CircularProgressIndicator()
            : TextButton(
                onPressed: onPressed,
                child: Text(AppStrings.of(context).loadMore),
              ),
      ),
    );
  }
}

class _HomeAdSlot extends StatefulWidget {
  const _HomeAdSlot();

  @override
  State<_HomeAdSlot> createState() => _HomeAdSlotState();
}

class _HomeAdSlotState extends State<_HomeAdSlot> {
  bool? _visible;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final economy = maybeEconomy(context, listen: false);
      setState(() {
        _visible = economy?.showAd(AdPlacement.homeFeed) ?? false;
      });
    });
  }

  @override
  Widget build(BuildContext context) {
    final economy = maybeEconomy(context);
    if (_visible == null) return const SizedBox.shrink();
    return AdPlacementView(
      visible: _visible!,
      adFree: economy?.isAdFree ?? false,
    );
  }
}

class _SkeletonSection extends StatelessWidget {
  const _SkeletonSection();

  @override
  Widget build(BuildContext context) => SizedBox(
    height: 214,
    child: ListView.separated(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      scrollDirection: Axis.horizontal,
      itemCount: 2,
      separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
      itemBuilder: (_, _) =>
          const SizedBox(width: 168, child: PubgetSkeleton.card(height: 200)),
    ),
  );
}

class _KirariDiscoverySection extends StatefulWidget {
  const _KirariDiscoverySection();

  @override
  State<_KirariDiscoverySection> createState() =>
      _KirariDiscoverySectionState();
}

class _KirariDiscoverySectionState extends State<_KirariDiscoverySection> {
  late Future<KirariFeedPageResult> _future;

  @override
  void initState() {
    super.initState();
    _future = context.read<KirariRepository>().getFeed(
      type: 'forYou',
      limit: 6,
    );
  }

  void _retry() {
    setState(() {
      _future = context.read<KirariRepository>().getFeed(
        type: 'forYou',
        limit: 6,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    final copy = KirariCopy.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        AppSpacing.md,
        AppSpacing.md,
        AppSpacing.md,
        0,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  copy.title,
                  style: Theme.of(context).textTheme.titleLarge,
                ),
              ),
              TextButton(
                onPressed: () => AppNavigation.go(context, '/reels'),
                child: Text(AppStrings.of(context).seeAll),
              ),
            ],
          ),
          SizedBox(
            height: 190,
            child: FutureBuilder<KirariFeedPageResult>(
              future: _future,
              builder: (context, snapshot) {
                if (snapshot.hasError) {
                  return Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(copy.loadError),
                        const SizedBox(height: AppSpacing.xs),
                        TextButton.icon(
                          onPressed: _retry,
                          icon: const Icon(Icons.refresh, size: 16),
                          label: Text(AppStrings.of(context).retry),
                        ),
                      ],
                    ),
                  );
                }
                if (!snapshot.hasData) {
                  return const PubgetPageLoading();
                }
                final reels = snapshot.data!.items;
                if (reels.isEmpty) {
                  return Center(child: Text(copy.noVideos));
                }
                return ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: reels.length,
                  separatorBuilder: (_, _) =>
                      const SizedBox(width: AppSpacing.sm),
                  itemBuilder: (context, index) {
                    final reel = reels[index];
                    return SizedBox(
                      width: 118,
                      child: InkWell(
                        borderRadius: BorderRadius.circular(16),
                        onTap: () => AppNavigation.go(
                          context,
                          PubgetLinks.reelPath(reel.id),
                        ),
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(16),
                          child: Stack(
                            fit: StackFit.expand,
                            children: [
                              if (reel.coverUrl.isNotEmpty)
                                AppImageLoader(
                                  imageUrl: reel.coverUrl,
                                  fit: BoxFit.cover,
                                  errorWidget: const ColoredBox(
                                    color: Colors.black12,
                                  ),
                                ),
                              if (reel.coverUrl.isEmpty)
                                const ColoredBox(color: Colors.black12),
                              Align(
                                alignment: Alignment.bottomCenter,
                                child: Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.all(8),
                                  color: Colors.black54,
                                  child: Text(
                                    reel.caption.isEmpty
                                        ? '@${reel.creatorId}'
                                        : reel.caption,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(color: Colors.white),
                                  ),
                                ),
                              ),
                              const Center(
                                child: Icon(
                                  Icons.play_circle_fill,
                                  color: Colors.white,
                                  size: 34,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    );
                  },
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
