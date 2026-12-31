import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../authentication/providers/onboarding_provider.dart';
import '../../social/providers/profile_provider.dart';
import '../l10n/anime_copy.dart';
import '../l10n/anime_failure_copy.dart';
import '../models/anime_list_models.dart';
import '../models/anime_models.dart';
import '../providers/anime_hub_social_provider.dart';
import '../providers/anime_library_provider.dart';
import '../widgets/anime_widgets.dart';
import 'anime_custom_list_page.dart';

class AnimeMyPage extends StatefulWidget {
  const AnimeMyPage({this.userId, super.key});

  final String? userId;

  @override
  State<AnimeMyPage> createState() => _AnimeMyPageState();
}

class _AnimeMyPageState extends State<AnimeMyPage> {
  @override
  void initState() {
    super.initState();
    final viewerId = context.read<AuthProvider>().currentUser?.id;
    final target = widget.userId ?? viewerId;
    final social = maybeAnimeHubSocial(context, listen: false);
    final library = maybeAnimeLibrary(context, listen: false);
    final onboarding = context.read<OnboardingProvider>();
    final profile = context.read<ProfileProvider>();
    Future<void>.microtask(() async {
      final tasks = <Future<void>>[];
      if (target != null && social != null) {
        tasks.add(social.loadUser(target));
      }
      if (target != null && target == viewerId) {
        if (onboarding.state != LoadingState.loading &&
            (onboarding.profile?.id != target ||
                onboarding.state != LoadingState.loaded)) {
          tasks.add(onboarding.loadProfile(target).then((_) {}));
        }
        if (library != null) tasks.add(library.load());
      } else if (target != null &&
          profile.state != LoadingState.loading &&
          profile.state != LoadingState.refreshing &&
          profile.publicProfile?.uid != target) {
        tasks.add(profile.load(viewerId: viewerId ?? '', profileId: target));
      }
      await Future.wait(tasks);
    });
  }

  @override
  Widget build(BuildContext context) {
    final viewerId = context.watch<AuthProvider>().currentUser?.id;
    final target = widget.userId ?? viewerId;
    final own = target != null && target == viewerId;
    return DefaultTabController(
      length: 4,
      child: Scaffold(
        appBar: AppBar(
          leading: AppBackButton.maybeOf(context),
          title: Text(
            own
                ? AnimeCopy.of(context).myAnimeTitle
                : AnimeCopy.of(context).theirAnimeTitle,
          ),
          bottom: TabBar(
            isScrollable: true,
            tabs: <Widget>[
              Tab(text: AnimeCopy.of(context).favoriteCharactersTab),
              Tab(text: AnimeCopy.of(context).favoriteAnimeTab),
              Tab(text: AnimeCopy.of(context).listsTab),
              Tab(text: AnimeCopy.of(context).ratingsTab),
            ],
          ),
        ),
        body: TabBarView(
          children: <Widget>[
            _FavoriteCharactersTab(own: own, userId: target),
            _FavoriteAnimeTab(own: own, userId: target),
            _ListsTab(own: own, userId: target),
            _RatingsTab(userId: target),
          ],
        ),
      ),
    );
  }
}

class _FavoriteCharactersTab extends StatelessWidget {
  const _FavoriteCharactersTab({required this.own, required this.userId});

  final bool own;
  final String? userId;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final social = maybeAnimeHubSocial(context);
    final library = maybeAnimeLibrary(context);
    final items = social?.userCharacters ?? const [];
    if (social?.userCharactersState == LoadingState.loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: PubgetSkeleton.card(height: 160),
      );
    }
    if (social?.userCharactersState == LoadingState.error ||
        social?.userCharactersState == LoadingState.offline) {
      return PubgetErrorState(
        title: copy.unableToLoad,
        message: animeFailureMessage(copy, social?.userCharactersFailure),
        onRetry: social == null || userId == null
            ? null
            : () => social.loadUser(userId!),
      );
    }
    if (items.isEmpty) {
      return PubgetEmptyState(
        title: copy.noFavoriteCharacters,
        icon: Icons.people_outline,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.lg),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
      itemBuilder: (context, index) {
        final item = items[index];
        return PubgetCard(
          child: Row(
            children: <Widget>[
              SizedBox(
                width: 56,
                child: AnimePoster(
                  images: AnimeImages(thumbnailUrl: item.imageUrl),
                  memCacheWidth: 120,
                ),
              ),
              const SizedBox(width: AppSpacing.md),
              Expanded(
                child: Text(
                  item.name.isEmpty ? item.characterId : item.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              if (own)
                PubgetIconButton(
                  icon: Icons.favorite,
                  tooltip: AnimeCopy.of(context).favorited,
                  onPressed: library == null
                      ? null
                      : () => library.toggleCharacter(
                          characterId: item.characterId,
                          name: item.name,
                          imageUrl: item.imageUrl,
                        ),
                ),
            ],
          ),
        );
      },
    );
  }
}

class _FavoriteAnimeTab extends StatelessWidget {
  const _FavoriteAnimeTab({required this.own, required this.userId});

  final bool own;
  final String? userId;

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final onboarding = context.watch<OnboardingProvider>();
    final profile = context.watch<ProfileProvider>();
    final viewerId = context.watch<AuthProvider>().currentUser?.id ?? '';
    final ownProfileMatches = onboarding.profile?.id == userId;
    final publicProfileMatches = profile.publicProfile?.uid == userId;
    final ownProfilePending =
        userId != null &&
        (onboarding.state == LoadingState.initial ||
            onboarding.state == LoadingState.loading ||
            onboarding.state == LoadingState.refreshing ||
            (onboarding.profile != null && !ownProfileMatches));
    final publicProfilePending =
        userId != null &&
        (profile.state == LoadingState.initial ||
            profile.state == LoadingState.loading ||
            profile.state == LoadingState.refreshing ||
            (profile.publicProfile != null && !publicProfileMatches));
    if ((own && ownProfilePending) || (!own && publicProfilePending)) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: PubgetSkeleton.card(height: 160),
      );
    }
    if (own &&
        (onboarding.state == LoadingState.error ||
            onboarding.state == LoadingState.offline)) {
      return PubgetErrorState(
        title: copy.unableToLoad,
        message: animeFailureMessage(copy, onboarding.failure),
        onRetry: userId == null
            ? null
            : () => onboarding.loadProfile(userId!),
      );
    }
    if (!own &&
        (profile.state == LoadingState.error ||
            profile.state == LoadingState.offline)) {
      return PubgetErrorState(
        title: copy.unableToLoad,
        message: animeFailureMessage(copy, profile.failure),
        onRetry: userId == null
            ? null
            : () => profile.load(viewerId: viewerId, profileId: userId!),
      );
    }
    final ids = own
        ? (ownProfileMatches
              ? onboarding.profile?.favoriteAnimeIds ?? const <String>[]
              : const <String>[])
        : (publicProfileMatches
              ? profile.publicProfile?.favoriteAnimeIds ?? const <String>[]
              : const <String>[]);
    if (ids.isEmpty) {
      return PubgetEmptyState(
        title: copy.noFavoriteAnime,
        icon: Icons.favorite_border,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.lg),
      itemCount: ids.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
      itemBuilder: (context, index) {
        final id = ids[index];
        return PubgetCard(
          onTap: () => AnimeLinks.openDetails(context, id),
          child: Text(id, style: Theme.of(context).textTheme.titleMedium),
        );
      },
    );
  }
}

class _ListsTab extends StatelessWidget {
  const _ListsTab({required this.own, required this.userId});

  final bool own;
  final String? userId;

  @override
  Widget build(BuildContext context) {
    final social = maybeAnimeHubSocial(context);
    final library = maybeAnimeLibrary(context);
    final copy = AnimeCopy.of(context);
    const statuses = AnimeListStatus.tabs;
    if (own &&
        userId != null &&
        (library?.state == LoadingState.initial ||
            library?.state == LoadingState.loading ||
            library?.state == LoadingState.refreshing)) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: PubgetSkeleton.card(height: 180),
      );
    }
    if (own &&
        (library?.state == LoadingState.error ||
            library?.state == LoadingState.offline)) {
      return PubgetErrorState(
        title: copy.unableToLoad,
        message: animeFailureMessage(copy, library?.failure),
        onRetry: library?.load,
      );
    }
    if (!own && social?.userState == LoadingState.loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: PubgetSkeleton.card(height: 180),
      );
    }
    if (!own &&
        (social?.userState == LoadingState.error ||
            social?.userState == LoadingState.offline)) {
      return PubgetErrorState(
        title: copy.unableToLoad,
        message: animeFailureMessage(copy, social?.userFailure),
        onRetry: social == null || userId == null
            ? null
            : () => social.loadUser(userId!),
      );
    }
    final customLists = own
        ? library?.customLists ?? const <AnimeCustomList>[]
        : social?.userCustomLists ?? const <AnimeCustomList>[];
    return ListView(
      padding: const EdgeInsets.all(AppSpacing.lg),
      children: <Widget>[
        if (!own &&
            (social?.userListState == LoadingState.error ||
                social?.userListState == LoadingState.offline))
          PubgetErrorState(
            title: copy.unableToLoad,
            message: animeFailureMessage(copy, social?.userListFailure),
            onRetry: social == null || userId == null
                ? null
                : () => social.loadUser(userId!),
          )
        else
          for (final status in statuses) ...<Widget>[
          Text(
            // The five personal states are keyed by wire value, so they go
            // through `listStatusLabel`. Printing `AnimeListStatus.label` - the
            // stable English source string - directly showed "plan to watch"
            // and "dropped" to an Arabic member.
            copy.listStatusLabel(status),
            style: Theme.of(context).textTheme.titleLarge,
          ),
          const SizedBox(height: AppSpacing.md),
          ..._entriesFor(
            status,
            own: own,
            social: social,
            library: library,
          ).map(
            (entry) => Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: PubgetCard(
                onTap: () => AnimeLinks.openDetails(context, entry.animeId),
                child: Text(
                  entry.title.isEmpty ? entry.animeId : entry.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
          ),
          const SizedBox(height: AppSpacing.xl),
        ],
        Text(copy.customLists, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: AppSpacing.md),
        if (own && library?.customListsState == LoadingState.loading)
          const PubgetSkeleton.card(height: 112)
        else if (own &&
            (library?.customListsState == LoadingState.error ||
                library?.customListsState == LoadingState.offline))
          PubgetErrorState(
            title: copy.unableToLoad,
            message: animeFailureMessage(
              copy,
              library?.customListsFailure,
            ),
            onRetry: library?.load,
          )
        else if (!own &&
            (social?.userCustomListsState == LoadingState.error ||
                social?.userCustomListsState == LoadingState.offline))
          PubgetErrorState(
            title: copy.unableToLoad,
            message: animeFailureMessage(copy, social?.userCustomListsFailure),
            onRetry: social == null || userId == null
                ? null
                : () => social.loadUser(userId!),
          )
        else if (customLists.isEmpty)
          Text(
            copy.customListsEmpty,
            style: Theme.of(context).textTheme.bodyMedium,
          )
        else
          for (final list in customLists)
            Padding(
              padding: const EdgeInsets.only(bottom: AppSpacing.sm),
              child: PubgetCard(
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => AnimeCustomListPage(
                      listId: list.id,
                      list: list,
                      userId: own ? null : userId,
                      own: own,
                    ),
                  ),
                ),
                child: Text(
                  '${list.name} · ${copy.customListItemCount(list.itemsCount)}',
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
            ),
      ],
    );
  }

  List<AnimeListEntry> _entriesFor(
    AnimeListStatus status, {
    required bool own,
    required AnimeHubSocialProvider? social,
    required AnimeLibraryProvider? library,
  }) {
    if (own && library != null) return library.byStatus(status);
    return (social?.userList ?? const <AnimeListEntry>[])
        .where((entry) => entry.status == status)
        .toList(growable: false);
  }
}

class _RatingsTab extends StatelessWidget {
  const _RatingsTab({required this.userId});

  final String? userId;

  @override
  Widget build(BuildContext context) {
    final social = maybeAnimeHubSocial(context);
    final items = social?.userRatings ?? const [];
    final copy = AnimeCopy.of(context);
    if (social?.userRatingsState == LoadingState.loading) {
      return const Padding(
        padding: EdgeInsets.all(AppSpacing.lg),
        child: PubgetSkeleton.card(height: 160),
      );
    }
    if (social?.userRatingsState == LoadingState.error ||
        social?.userRatingsState == LoadingState.offline) {
      return PubgetErrorState(
        title: copy.unableToLoad,
        message: animeFailureMessage(copy, social?.userRatingsFailure),
        onRetry: social == null || userId == null
            ? null
            : () => social.loadUser(userId!),
      );
    }
    if (items.isEmpty) {
      return PubgetEmptyState(
        title: AnimeCopy.of(context).noRatingsYet,
        icon: Icons.star_outline,
      );
    }
    return ListView.separated(
      padding: const EdgeInsets.all(AppSpacing.lg),
      itemCount: items.length,
      separatorBuilder: (_, _) => const SizedBox(height: AppSpacing.md),
      itemBuilder: (context, index) {
        final item = items[index];
        return PubgetCard(
          onTap: () => AnimeLinks.openDetails(context, item.animeId),
          child: Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  item.title.isEmpty ? item.animeId : item.title,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              Text(
                item.overall.toStringAsFixed(1),
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(color: AppColors.gold),
              ),
            ],
          ),
        );
      },
    );
  }
}
