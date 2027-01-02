import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../app/app_router.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../l10n/anime_copy.dart';
import '../l10n/anime_failure_copy.dart';
import '../models/anime_models.dart';
import '../providers/anime_providers.dart';
import '../widgets/anime_hub_drawer.dart';
import '../widgets/anime_widgets.dart';

class AnimeBrowsePage extends StatefulWidget {
  const AnimeBrowsePage({
    this.kind,
    this.genreId,
    this.genreName,
    this.studioId,
    this.studioName,
    this.year,
    this.season,
    this.latest = false,
    super.key,
  });

  final AnimeCatalogKind? kind;
  final String? genreId;
  final String? genreName;
  final String? studioId;
  final String? studioName;
  final int? year;
  final AnimeSeason? season;

  /// Drawer "Latest Updates": the whole catalog newest first.
  final bool latest;

  @override
  State<AnimeBrowsePage> createState() => _AnimeBrowsePageState();
}

class _AnimeBrowsePageState extends State<AnimeBrowsePage> {
  @override
  void initState() {
    super.initState();
    final list = context.read<AnimeListProvider>();
    Future<void>.microtask(() => _open(list));
  }

  Future<void> _open(AnimeListProvider list) {
    if (widget.genreId != null && widget.genreId!.isNotEmpty) {
      return list.openGenre(
        AnimeGenre(id: widget.genreId!, name: widget.genreName ?? 'Genre'),
      );
    }
    if (widget.studioId != null && widget.studioId!.isNotEmpty) {
      return list.openStudio(
        AnimeStudio(id: widget.studioId!, name: widget.studioName ?? 'Studio'),
      );
    }
    if (widget.latest) {
      return list.openLatest();
    }
    if (widget.year != null && widget.season != null) {
      return list.openSeason(year: widget.year!, season: widget.season!);
    }
    return list.openCatalog(widget.kind ?? AnimeCatalogKind.trending);
  }

  PreferredSizeWidget _latestAppBar(BuildContext context, AnimeCopy copy) {
    // Search lives in `leading` and the utility actions in `actions` so the
    // whole bar mirrors automatically in RTL.
    return AppBar(
      leading: IconButton(
        key: const Key('anime-latest-search'),
        tooltip: copy.openSearch,
        onPressed: () => AppNavigation.go(context, '/anime/search'),
        icon: const Icon(Icons.search_rounded),
      ),
      centerTitle: true,
      title: Text(copy.latestUpdates),
      actions: <Widget>[
        IconButton(
          key: const Key('anime-latest-home'),
          tooltip: copy.hubTitle,
          onPressed: () => AppNavigation.go(context, AnimeLinks.hubPath()),
          icon: const Icon(Icons.home_outlined),
        ),
        Builder(
          builder: (innerContext) => IconButton(
            key: const Key('anime-latest-drawer'),
            tooltip: MaterialLocalizations.of(innerContext).openAppDrawerTooltip,
            onPressed: () => Scaffold.of(innerContext).openDrawer(),
            icon: const Icon(Icons.menu_rounded),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final list = context.watch<AnimeListProvider>();
    final copy = AnimeCopy.of(context);
    return Scaffold(
      appBar: widget.latest
          ? _latestAppBar(context, copy)
          : AppBar(
              leading: AppBackButton.maybeOf(context),
              title: Text(copy.pageTitle(list.title)),
            ),
      drawer: AnimeHubDrawer(current: '/anime/updated'),
      body: PubgetLoadingStateView(
        state:
            list.state == LoadingState.loadingMore ||
                list.state == LoadingState.refreshing
            ? LoadingState.loaded
            : list.state,
        onRetry: list.retry,
        empty: PubgetEmptyState(
          title: copy.emptyCatalog,
          message: copy.nothingFoundMessage,
          icon: Icons.movie_filter_outlined,
        ),
        error: PubgetErrorState(
          title: copy.unableToLoad,
          message: animeFailureMessage(copy, list.failure),
          failure: list.failure,
          onRetry: list.retry,
          retryLabel: copy.retry,
        ),
        offline: PubgetOfflineState(
          message: copy.checkConnection,
          onRetry: list.retry,
        ),
        child: RefreshIndicator(
          onRefresh: list.retry,
          child: AnimePaginatedList(list: list, alwaysScrollable: true),
        ),
      ),
    );
  }
}
