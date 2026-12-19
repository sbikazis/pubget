import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/providers/anime_cast_provider.dart';
import 'package:pubget/features/anime/providers/anime_my_list_provider.dart';

import 'anime_test_support.dart';

void main() {
  test('cast provider recovers after an unexpected repository exception', () async {
    final repository = FakeAnimeRepository()
      ..charactersError = StateError('cast transport failed')
      ..characters = const <AnimeCharacter>[
        AnimeCharacter(id: '10', name: 'Frieren', role: 'Main'),
      ];
    final provider = AnimeCastProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.load('52991');
    expect(provider.state, LoadingState.error);
    expect(provider.failure, isNotNull);

    repository.charactersError = null;
    await provider.retry();
    expect(provider.state, LoadingState.loaded);
    expect(provider.characters.single.name, 'Frieren');
  });

  test('My List hydration releases loading and allows retry after a throw', () async {
    final repository = FakeAnimeRepository()
      ..summariesError = StateError('summary transport failed');
    final entries = <AnimeListEntry>[
      const AnimeListEntry(
        animeId: '52991',
        status: AnimeListStatus.wantToWatch,
        title: 'Frieren',
      ),
    ];
    final provider = AnimeMyListProvider(
      repository: repository,
      entries: () => entries,
    );
    addTearDown(provider.dispose);

    await provider.hydrate();
    expect(provider.catalogState, LoadingState.error);
    expect(provider.catalogFailure, isNotNull);

    repository.summariesError = null;
    await provider.retry();
    expect(provider.catalogState, LoadingState.loaded);
    expect(provider.animeFor('52991')?.title, 'Frieren');
  });
}
