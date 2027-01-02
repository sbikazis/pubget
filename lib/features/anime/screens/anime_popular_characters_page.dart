import 'package:flutter/material.dart';

import '../../../app/app_back_button.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../l10n/anime_copy.dart';
import '../l10n/anime_failure_copy.dart';
import '../providers/anime_hub_social_provider.dart';
import '../widgets/anime_hub_drawer.dart';
import '../widgets/anime_hub_widgets.dart';
import '../widgets/anime_ranked_cards.dart';
import '../widgets/anime_widgets.dart';

class AnimePopularCharactersPage extends StatefulWidget {
  const AnimePopularCharactersPage({super.key});

  @override
  State<AnimePopularCharactersPage> createState() =>
      _AnimePopularCharactersPageState();
}

class _AnimePopularCharactersPageState
    extends State<AnimePopularCharactersPage> {
  final _search = TextEditingController();
  var _query = '';

  @override
  void initState() {
    super.initState();
    final social = maybeAnimeHubSocial(context, listen: false);
    Future<void>.microtask(() => social?.loadPopularCharacters());
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final social = maybeAnimeHubSocial(context);
    final all = social?.popularCharacters ?? const [];
    final query = _query.trim().toLowerCase();
    final items = query.isEmpty
        ? all
        : all
            .where(
              (item) =>
                  item.name.toLowerCase().contains(query) ||
                  item.characterId.toLowerCase().contains(query),
            )
            .toList(growable: false);
    return Scaffold(
      appBar: AppBar(
        leading: AppBackButton.maybeOf(context),
        title: Text(AnimeCopy.of(context).popularCharactersTitle),
      ),
      drawer: AnimeHubDrawer(current: '/anime/characters'),
      body: Column(
        children: <Widget>[
          if (all.length > 1)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
              child: PubgetSearchField(
                key: const Key('anime-popular-characters-search'),
                controller: _search,
                hint: AnimeCopy.of(context).searchInCharacters,
                onChanged: (value) => setState(() => _query = value),
              ),
            ),
          Expanded(
            child: RefreshIndicator(
              onRefresh: () async {
                await maybeAnimeHubSocial(context, listen: false)
                    ?.loadPopularCharacters();
              },
              child: PubgetLoadingStateView(
              state: social?.popularCharactersState ?? LoadingState.empty,
              onRetry: social?.loadPopularCharacters,
              empty: PubgetEmptyState(
                title: AnimeCopy.of(context).noRatingsYet,
                icon: Icons.people_outline,
              ),
              error: PubgetErrorState(
                title: AnimeCopy.of(context).unableToLoad,
                message: animeFailureMessage(
                  AnimeCopy.of(context),
                  social?.popularCharactersFailure,
                ),
                onRetry: social?.loadPopularCharacters,
              ),
              offline: PubgetOfflineState(
                message: AnimeCopy.of(context).offlineCached,
                onRetry: social?.loadPopularCharacters,
              ),
              child: items.isEmpty
                  ? PubgetEmptyState(
                      title: query.isEmpty
                          ? AnimeCopy.of(context).noRatingsYet
                          : AnimeCopy.of(context).charactersSearchEmpty,
                      icon: Icons.search_off,
                    )
                  : AnimeHubGrid(
                      physics: const AlwaysScrollableScrollPhysics(),
                      itemCount: items.length,
                      itemBuilder: (context, index) {
                        final item = items[index];
                        return AnimeRankedCharacterCard(
                          key: Key('character-rank-${item.characterId}'),
                          rank: index + 1,
                          name: item.name,
                          imageUrl: item.imageUrl ?? '',
                          likes: item.favoritesCount,
                          heroTag: animeCharacterHeroTag(item.characterId),
                          onTap: () =>
                              AnimeLinks.openCharacter(context, item.characterId),
                        );
                      },
                    ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
