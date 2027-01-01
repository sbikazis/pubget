import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_back_button.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../authentication/providers/auth_provider.dart';
import '../l10n/anime_copy.dart';
import '../l10n/anime_failure_copy.dart';
import '../models/anime_list_models.dart';
import '../providers/anime_hub_social_provider.dart';
import '../providers/anime_library_provider.dart';
import '../widgets/anime_hub_drawer.dart';
import '../widgets/anime_hub_widgets.dart';
import '../widgets/anime_ranked_cards.dart';
import '../widgets/anime_widgets.dart';

/// Drawer "My Favorite Characters".
///
/// Spec: a three-column grid of the member's favorite characters, without the
/// year and rating overlays the anime grid uses, with search, cached reads, an
/// offline state and long press to remove.
class AnimeFavoriteCharactersPage extends StatefulWidget {
  const AnimeFavoriteCharactersPage({this.userId, super.key});

  final String? userId;

  @override
  State<AnimeFavoriteCharactersPage> createState() =>
      _AnimeFavoriteCharactersPageState();
}

class _AnimeFavoriteCharactersPageState
    extends State<AnimeFavoriteCharactersPage> {
  final _search = TextEditingController();
  var _query = '';

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _load() {
    if (!mounted) return;
    final social = maybeAnimeHubSocial(context, listen: false);
    // The route passes no id, so fall back to the signed-in viewer: this page
    // is only ever the current user's own favorites.
    final userId =
        widget.userId ?? context.read<AuthProvider>().currentUser?.id;
    if (social == null || userId == null || userId.isEmpty) return;
    social.loadUser(userId);
  }

  List<CharacterFavorite> _visible(List<CharacterFavorite> all) {
    final query = _query.trim().toLowerCase();
    if (query.isEmpty) return all;
    return all
        .where(
          (item) =>
              item.name.toLowerCase().contains(query) ||
              item.characterId.toLowerCase().contains(query),
        )
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    final copy = AnimeCopy.of(context);
    final social = maybeAnimeHubSocial(context);
    final library = maybeAnimeLibrary(context);
    final all = social?.userCharacters ?? const <CharacterFavorite>[];
    final items = _visible(all);

    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(copy.favoriteCharactersTitle),
      ),
      drawer: AnimeHubDrawer(current: '/anime/characters/favorites'),
      body: AnimeHubBackdrop(
        child: Column(
          children: <Widget>[
            if (all.length > 1)
              Padding(
                padding: const EdgeInsets.fromLTRB(
                  AppSpacing.md,
                  AppSpacing.sm,
                  AppSpacing.md,
                  0,
                ),
                child: PubgetSearchField(
                  key: const Key('anime-favorite-characters-search'),
                  controller: _search,
                  hint: copy.searchHint,
                  onChanged: (value) => setState(() => _query = value),
                ),
              ),
            Expanded(
              child: RefreshIndicator(
                onRefresh: () async {
                  final userId = widget.userId ??
                      context.read<AuthProvider>().currentUser?.id;
                  if (social != null && userId != null && userId.isNotEmpty) {
                    await social.loadUser(userId);
                  }
                },
                child: PubgetLoadingStateView(
                state: social?.userState ?? LoadingState.initial,
                onRetry: _load,
                empty: PubgetEmptyState(
                  title: copy.charactersEmpty,
                  icon: Icons.people_outline,
                ),
                error: PubgetErrorState(
                  title: copy.unableToLoad,
                  message: animeFailureMessage(copy, social?.userFailure),
                  onRetry: _load,
                ),
                offline: PubgetOfflineState(
                  message: copy.offlineCached,
                  onRetry: _load,
                ),
                child: all.isEmpty
                    ? PubgetEmptyState(
                        title: copy.charactersEmpty,
                        icon: Icons.people_outline,
                      )
                    : items.isEmpty
                    ? PubgetEmptyState(
                        title: copy.nothingFoundMessage,
                        icon: Icons.search_off,
                      )
                    : AnimeHubGrid(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: items.length,
                        // The same ranked character card the popular-characters
                        // page uses, so favourites are visually identical.
                        itemBuilder: (context, index) =>
                            AnimeRankedCharacterCard(
                              key: Key('character-fav-$index'),
                              name: items[index].name,
                              imageUrl: items[index].imageUrl ?? '',
                              heroTag: animeCharacterHeroTag(
                                items[index].characterId,
                              ),
                              onTap: () => AnimeLinks.openCharacter(
                                context,
                                items[index].characterId,
                              ),
                              onLongPress: library == null
                                  ? null
                                  : () => library.toggleCharacter(
                                      characterId: items[index].characterId,
                                      name: items[index].name,
                                      imageUrl: items[index].imageUrl,
                                    ),
                            ),
                      ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
