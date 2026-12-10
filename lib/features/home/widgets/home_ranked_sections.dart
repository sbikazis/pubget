import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../core/l10n/app_strings.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../../app/app_router.dart';
import '../models/home_models.dart';
import '../providers/home_provider.dart';

/// Master Spec §5.3 sections that need a real backend signal.
///
/// A section with no signal renders an honest empty state. Nothing here
/// fabricates rows to fill space (§5.4), and each section has its own surface
/// rather than reusing the group card with a different title.
class HomeRankedSection extends StatelessWidget {
  const HomeRankedSection({
    required this.kind,
    required this.title,
    required this.seeMoreRoute,
    super.key,
  });

  final HomeSectionKind kind;
  final String title;
  final String seeMoreRoute;

  @override
  Widget build(BuildContext context) {
    final home = context.watch<HomeProvider>();
    final state = home.section(kind);
    final copy = AppStrings.of(context);
    if (state.state == LoadingState.initial) {
      Future<void>.microtask(() => home.ensureLoaded(kind));
    }
    return Padding(
      padding: const EdgeInsets.only(top: AppSpacing.md),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PubgetSectionHeader(
            title: title,
            actionLabel: copy.seeMore,
            onAction: () => AppNavigation.go(context, seeMoreRoute),
          ),
          _body(context, home, state),
        ],
      ),
    );
  }

  Widget _body(
    BuildContext context,
    HomeProvider home,
    HomeSectionState state,
  ) {
    final copy = AppStrings.of(context);
    if ((state.state == LoadingState.loading ||
            state.state == LoadingState.refreshing ||
            state.state == LoadingState.loadingMore) &&
        !state.hasContent) {
      return const Padding(
        padding: EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetSkeleton.card(height: 140),
      );
    }
    if (state.state == LoadingState.error && !state.hasContent) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetErrorState(
          title: copy.sectionFailed,
          message: copy.tryAgainShort,
          failure: state.failure,
          onRetry: () => home.retrySection(kind),
        ),
      );
    }
    if (state.state == LoadingState.empty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        child: PubgetEmptyState(
          compact: true,
          title: copy.nothingHereYet,
          message: copy.newContentAppearsLater,
        ),
      );
    }
    final items = _items(context, state.items);
    if (state.state == LoadingState.offline) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          PubgetStaleBanner(onRetry: () => home.retrySection(kind)),
          items,
        ],
      );
    }
    return items;
  }

  Widget _items(BuildContext context, List<DiscoveryItem> items) =>
      switch (kind) {
        HomeSectionKind.animeOfWeek => _heroRail(context, items),
        HomeSectionKind.popularCharacters => _characterGrid(context, items),
        HomeSectionKind.risingCreators => _creatorRail(context, items),
        HomeSectionKind.friendsActivity => _activityList(context, items),
        HomeSectionKind.freshestContent => _freshRail(context, items),
        _ => const SizedBox.shrink(),
      };

  Widget _frame({
    required BuildContext context,
    required List<DiscoveryItem> items,
    required double height,
    required Widget Function(DiscoveryItem) tile,
  }) {
    return SizedBox(
      height: height,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
        itemCount: items.length,
        separatorBuilder: (_, _) => const SizedBox(width: AppSpacing.sm),
        itemBuilder: (context, index) => tile(items[index]),
      ),
    );
  }

  Widget _heroRail(BuildContext context, List<DiscoveryItem> items) {
    final theme = Theme.of(context);
    final copy = AppStrings.of(context);
    return _frame(
      context: context,
      items: items,
      height: 182,
      tile: (item) => Semantics(
        label: '${_titleOf(item)} — ${copy.reasonThisWeek}',
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.lg),
          onTap: () => AppNavigation.go(context, '/anime'),
          child: ClipRRect(
            borderRadius: BorderRadius.circular(AppRadius.lg),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: theme.colorScheme.surfaceContainerHighest,
              ),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if ((item.metadata['imageUrl'] as String?)?.isNotEmpty ??
                      false)
                    AppImageLoader(
                      imageUrl: item.metadata['imageUrl'] as String,
                      fit: BoxFit.cover,
                      memCacheWidth: 420,
                    ),
                  const DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: <Color>[Colors.transparent, Color(0xB3000000)],
                      ),
                    ),
                  ),
                  Positioned(
                    bottom: AppSpacing.sm,
                    left: AppSpacing.sm,
                    right: AppSpacing.sm,
                    child: Text(
                      _titleOf(item),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        color: Colors.white,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _characterGrid(BuildContext context, List<DiscoveryItem> items) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: GridView.builder(
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        itemCount: items.length,
        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
          crossAxisCount: 3,
          mainAxisExtent: 116,
          crossAxisSpacing: AppSpacing.sm,
          mainAxisSpacing: AppSpacing.sm,
        ),
        itemBuilder: (context, index) {
          final item = items[index];
          final image = item.metadata['imageUrl'] as String?;
          return Semantics(
            label: '${_titleOf(item)} — ${_countLabel(item, 'favouriteCount')}',
            child: InkWell(
              borderRadius: BorderRadius.circular(AppRadius.md),
              onTap: () => AppNavigation.go(context, '/anime'),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: theme.colorScheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(AppRadius.md),
                  border: Border.all(color: theme.colorScheme.outlineVariant),
                ),
                child: Column(
                  children: <Widget>[
                    Expanded(
                      child: ClipRRect(
                        borderRadius: const BorderRadius.vertical(
                          top: Radius.circular(AppRadius.md),
                        ),
                        child: image != null && image.isNotEmpty
                            ? AppImageLoader(imageUrl: image, fit: BoxFit.cover)
                            : Icon(
                                Icons.person_outline,
                                color: theme.colorScheme.primary,
                              ),
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(AppSpacing.xs),
                      child: Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.labelMedium,
                        textAlign: TextAlign.center,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _creatorRail(BuildContext context, List<DiscoveryItem> items) {
    final theme = Theme.of(context);
    final copy = AppStrings.of(context);
    return _frame(
      context: context,
      items: items,
      height: 108,
      tile: (item) => Semantics(
        label: '${_titleOf(item)} — ${copy.reasonRisingCreator}',
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () =>
              AppNavigation.go(context, '/profile?uid=${item.targetId}'),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  CircleAvatar(
                    backgroundColor: theme.colorScheme.primaryContainer,
                    child: Text(
                      _titleOf(item).isEmpty
                          ? '?'
                          : _titleOf(item).characters.first,
                      style: TextStyle(
                        color: theme.colorScheme.onPrimaryContainer,
                      ),
                    ),
                  ),
                  const SizedBox(width: AppSpacing.sm),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: <Widget>[
                      Text(
                        item.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall,
                      ),
                      Text(
                        '${item.metadata['editCount'] ?? 0} + '
                        '${item.metadata['fanWorkCount'] ?? 0}',
                        style: theme.textTheme.labelSmall,
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _activityList(BuildContext context, List<DiscoveryItem> items) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppSpacing.md),
      child: Column(
        children: <Widget>[
          for (final item in items.take(4))
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: CircleAvatar(
                backgroundColor: theme.colorScheme.primaryContainer,
                child: Icon(
                  item.metadata['kind'] == 'fanWork'
                      ? Icons.palette_outlined
                      : Icons.movie_outlined,
                  size: 18,
                  color: theme.colorScheme.onPrimaryContainer,
                ),
              ),
              title: Text(
                item.title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                '${item.metadata['uid'] ?? ''}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              onTap: () => AppNavigation.go(
                context,
                '/profile?uid=${item.metadata['uid'] ?? item.targetId}',
              ),
            ),
        ],
      ),
    );
  }

  Widget _freshRail(BuildContext context, List<DiscoveryItem> items) {
    final theme = Theme.of(context);
    return _frame(
      context: context,
      items: items,
      height: 128,
      tile: (item) => Semantics(
        label: '${_titleOf(item)} — ${_freshRoute(item)}',
        child: InkWell(
          borderRadius: BorderRadius.circular(AppRadius.md),
          onTap: () => AppNavigation.go(context, _freshRoute(item)),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerLowest,
              borderRadius: BorderRadius.circular(AppRadius.md),
              border: Border.all(color: theme.colorScheme.outlineVariant),
            ),
            child: Padding(
              padding: const EdgeInsets.all(AppSpacing.sm),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    '${item.metadata['kind'] ?? ''}',
                    style: theme.textTheme.labelSmall?.copyWith(
                      color: theme.colorScheme.primary,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: AppSpacing.xs),
                  Expanded(
                    child: Text(
                      item.title,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.bodyMedium,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  String _freshRoute(DiscoveryItem item) => switch (item.metadata['kind']) {
    'fanWork' => '/fan-works',
    'groupJoin' => '/groups',
    'event' => '/events',
    _ => '/edits',
  };

  String _titleOf(DiscoveryItem item) {
    if (item.title.isNotEmpty) return item.title;
    return item.metadata['title'] as String? ?? '';
  }

  String _countLabel(DiscoveryItem item, String key) {
    final value = item.metadata[key] ?? 0;
    return '$value';
  }
}
