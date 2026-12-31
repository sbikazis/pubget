import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/providers/anime_providers.dart';
import 'package:pubget/features/anime/providers/anime_character_provider.dart';
import 'package:pubget/features/anime/providers/anime_cast_provider.dart';
import 'package:pubget/features/authentication/models/auth_user.dart';
import 'package:pubget/features/authentication/models/pubget_user.dart';
import 'package:pubget/features/authentication/providers/onboarding_provider.dart';

import 'anime_test_support.dart';
import 'authentication_test_support.dart';
import 'social_test_support.dart';

void main() {
  test('hub loads catalog sections, genres, and seasons', () async {
    final hub = AnimeHubProvider(repository: FakeAnimeRepository());
    addTearDown(hub.dispose);
    await hub.load();
    expect(hub.state, LoadingState.loaded);
    expect(hub.section(AnimeCatalogKind.thisSeason).items, isNotEmpty);
    expect(hub.section(AnimeCatalogKind.popular).items, isNotEmpty);
    expect(hub.section(AnimeCatalogKind.trending).items, isEmpty);
    expect(hub.genres, isNotEmpty);
    expect(hub.seasons, isNotEmpty);
    expect(hub.section(AnimeCatalogKind.top).items, isEmpty);
  });

  test('Home can load only the current-season catalog section', () async {
    final repository = FakeAnimeRepository();
    final hub = AnimeHubProvider(repository: repository);
    addTearDown(hub.dispose);
    var notifications = 0;
    hub.addListener(() => notifications++);

    await hub.ensureSectionLoaded(AnimeCatalogKind.thisSeason);

    expect(notifications, greaterThanOrEqualTo(2));
    expect(hub.section(AnimeCatalogKind.thisSeason).items, isNotEmpty);
    expect(hub.section(AnimeCatalogKind.thisSeason).state, LoadingState.loaded);
    expect(repository.thisSeasonCalls, 1);
    expect(repository.popularCalls, 0);
    expect(repository.trendingCalls, 0);
    expect(repository.upcomingCalls, 0);
    expect(repository.topCalls, 0);
    expect(repository.airingCalls, 0);
  });

  test('hub does not fetch Jikan top-rated or currently-airing strips', () async {
    final repository = FakeAnimeRepository();
    final hub = AnimeHubProvider(repository: repository);
    addTearDown(hub.dispose);
    await hub.load();
    expect(repository.trendingCalls, 0);
    expect(repository.thisSeasonCalls, 1);
    expect(repository.popularCalls, 1);
    expect(repository.upcomingCalls, 0);
    expect(repository.topCalls, 0);
    expect(repository.airingCalls, 0);
  });

  test('hub error without content becomes error state', () async {
    final hub = AnimeHubProvider(
      repository: FakeAnimeRepository(failure: const UnavailableError()),
    );
    addTearDown(hub.dispose);
    await hub.load();
    expect(hub.state, LoadingState.error);
  });

  test('details success and independent character failure', () async {
    final details = AnimeDetailsProvider(
      repository: FakeAnimeRepository(
        charactersFailure: const NetworkError(),
      ),
    );
    addTearDown(details.dispose);
    await details.load('52991');
    expect(details.state, LoadingState.loaded);
    expect(details.anime?.title, 'Frieren');
    expect(details.charactersState, LoadingState.offline);
  });

  test('details missing id is empty', () async {
    final details = AnimeDetailsProvider(repository: FakeAnimeRepository());
    addTearDown(details.dispose);
    await details.load('missing');
    expect(details.state, LoadingState.empty);
  });

  test('favorite projection is visible only for the matching profile', () async {
    final details = AnimeDetailsProvider(
      repository: FakeAnimeRepository(),
    );
    addTearDown(details.dispose);

    details.bindFavorites(
      userId: 'user-1',
      profileId: 'user-1',
      favoriteIds: const <String>['52991'],
    );
    await details.load('52991');
    expect(details.isFavorite, isTrue);

    details.bindFavorites(
      userId: 'user-2',
      profileId: 'user-2',
      favoriteIds: const <String>[],
    );
    expect(details.isFavorite, isFalse);

    details.bindFavorites(
      userId: 'user-2',
      profileId: 'user-1',
      favoriteIds: const <String>['52991'],
    );
    expect(details.isFavorite, isFalse);
  });

  test('cast search matches native names, nicknames and voice actors', () async {
    final repository = FakeAnimeRepository(
      characters: const <AnimeCharacter>[
        AnimeCharacter(
          id: 'anilist:10',
          name: 'Frieren',
          nameKanji: 'フリーレン',
          nicknames: <String>['The Slayer'],
          voiceActors: <VoiceActor>[
            VoiceActor(id: '44', name: 'Atsumi Tanezaki'),
          ],
        ),
        AnimeCharacter(id: '11', name: 'Fern'),
      ],
    );
    final provider = AnimeCastProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.load('52991');
    provider.search('フリーレン');
    expect(provider.visible.map((item) => item.name), <String>['Frieren']);
    provider.search('The Slayer');
    expect(provider.visible.map((item) => item.name), <String>['Frieren']);
    provider.search('Atsumi');
    expect(provider.visible.map((item) => item.name), <String>['Frieren']);
  });

  test('cast provider converts thrown cast reads into retryable errors', () async {
    final repository = FakeAnimeRepository()
      ..charactersError = StateError('anime cast failed');
    final provider = AnimeCastProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.load('52991');
    expect(provider.state, LoadingState.error);
    expect(provider.failure, isNotNull);

    repository.charactersError = null;
    await provider.retry();
    expect(provider.state, LoadingState.empty);
    expect(provider.characters, isEmpty);
    expect(provider.failure, isNull);
  });

  test('character provider converts thrown detail reads into retryable errors', () async {
    final repository = FakeAnimeRepository()
      ..characterDetailsError = StateError('character details failed');
    final provider = AnimeCharacterProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.load('10');
    expect(provider.state, LoadingState.error);
    expect(provider.failure, isNotNull);

    repository.characterDetailsError = null;
    await provider.retry();
    expect(provider.state, LoadingState.loaded);
    expect(provider.character?.id, '10');
    expect(provider.failure, isNull);
  });

  test('character provider rejects a fallback record with a different identity', () async {
    final repository = FakeAnimeRepository()
      ..characterDetailsReturnedId = 'anilist:10';
    final provider = AnimeCharacterProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.load('10');

    expect(provider.character, isNull);
    expect(provider.state, LoadingState.empty);
    expect(provider.failure, isA<NotFoundError>());
  });

  test('cast preview is not enriched with a different character profile', () async {
    const preview = AnimeCharacter(
      id: '10',
      name: 'Jikan character',
      role: 'Main',
    );
    final repository = FakeAnimeRepository(
      characters: const <AnimeCharacter>[preview],
    )..characterDetailsReturnedId = 'anilist:10';
    final details = AnimeDetailsProvider(repository: repository);
    addTearDown(details.dispose);

    await details.load('52991');
    final profile = await details.characterProfile(preview);

    expect(profile.id, '10');
    expect(profile.name, 'Jikan character');
    expect(profile.hasFullProfile, isFalse);
  });

  test('favorite projection is cleared when the bound profile changes', () async {
    final details = AnimeDetailsProvider(
      repository: FakeAnimeRepository(),
    );
    addTearDown(details.dispose);
    details.bindFavorites(
      userId: 'user-1',
      profileId: 'user-1',
      favoriteIds: const <String>['52991'],
    );
    await details.load('52991');
    expect(details.isFavorite, isTrue);

    details.bindFavorites(
      userId: 'user-2',
      profileId: 'user-2',
      favoriteIds: const <String>['21'],
    );
    expect(details.isFavorite, isFalse);
  });

  test('offline catalog maps to offline state', () async {
    final list = AnimeListProvider(
      repository: FakeAnimeRepository(failure: const NetworkError()),
    );
    addTearDown(list.dispose);
    await list.openCatalog(AnimeCatalogKind.top);
    expect(list.state, LoadingState.offline);
  });

  test('character profiles are prefetched and reused instantly', () async {
    const preview = AnimeCharacter(
      id: '10',
      name: 'Frieren',
      role: 'Main',
    );
    final repository = FakeAnimeRepository(
      characters: const <AnimeCharacter>[preview],
    );
    final details = AnimeDetailsProvider(repository: repository);
    addTearDown(details.dispose);
    await details.load('52991');
    await Future<void>.delayed(Duration.zero);
    expect(repository.characterDetailsCalls, 1);
    final profile = await details.characterProfile(preview);
    expect(profile.about, 'An elf mage.');
    expect(profile.nameKanji, 'フリーレン');
    expect(profile.role, 'Main');
    expect(repository.characterDetailsCalls, 1);
  });
}
