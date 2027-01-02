import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';
import 'package:pubget/core/analytics/analytics.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/core/network/network_service.dart';
import 'package:pubget/core/theme/app_theme.dart';
import 'package:pubget/core/widgets/pubget_design_system.dart';
import 'package:pubget/features/anime/models/anime_models.dart';
import 'package:pubget/features/anime/providers/anime_providers.dart';
import 'package:pubget/features/anime/providers/anime_hub_runtime_providers.dart';
import 'package:pubget/features/anime/providers/anime_hub_social_provider.dart';
import 'package:pubget/features/anime/providers/anime_library_provider.dart';
import 'package:pubget/features/anime/providers/anime_character_provider.dart';
import 'package:pubget/features/anime/repositories/anime_repository.dart';
import 'package:pubget/features/anime/repositories/unavailable_anime_hub_social_repository.dart';
import 'package:pubget/features/anime/repositories/anime_hub_social_repository.dart';
import 'package:pubget/features/anime/repositories/provider_chain_anime_repository.dart';
import 'package:pubget/features/anime/screens/anime_browse_page.dart';
import 'package:pubget/features/anime/screens/anime_character_page.dart';
import 'package:pubget/features/anime/screens/anime_details_page.dart';
import 'package:pubget/features/anime/screens/anime_hub_page.dart';
import 'package:pubget/features/anime/screens/anime_library_page.dart';
import 'package:pubget/features/anime/screens/anime_search_page.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/groups/repositories/group_repository.dart';
import 'package:pubget/features/kirari/data/kirari_repository.dart';
import 'package:pubget/features/authentication/models/auth_user.dart';
import 'package:pubget/features/authentication/providers/auth_provider.dart';
import 'package:pubget/features/authentication/providers/onboarding_provider.dart';

import 'anime_test_support.dart';
import 'authentication_test_support.dart';

void main() {
  testWidgets('community tab has its production recommendation provider', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeHubPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Tab).last);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('anime details loads its Kirari rail by canonical anime id', (
    tester,
  ) async {
    final kirari = _FakeAnimeKirariRepository();
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        kirari: kirari,
        child: const AnimeDetailsPage(animeId: '21'),
      ),
    );
    await tester.pumpAndSettle();

    expect(kirari.entityType, 'anime');
    expect(kirari.entityIds, contains('21'));
    expect(kirari.entityIds, contains('jikan:21'));
    await tester.drag(find.byType(ListView).first, const Offset(0, -1800));
    await tester.pumpAndSettle();
    expect(find.text('A Kirari edit for One Piece'), findsOneWidget);
  });

  test('character provider maps thrown detail reads and retries', () async {
    final repository = FakeAnimeRepository()
      ..characterDetailsError = StateError('character detail transport failed');
    final provider = AnimeCharacterProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.load('10');
    expect(provider.state, LoadingState.error);
    expect(provider.failure, isNotNull);

    repository.characterDetailsError = null;
    await provider.retry();
    expect(provider.state, LoadingState.loaded);
    expect(provider.character?.name, 'Frieren');
  });

  testWidgets('character page owns and loads its route-scoped provider', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeCharacterPage(characterId: '10'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Frieren'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hub shows loading then trending titles', (tester) async {
    final repository = FakeAnimeRepository()..gate = Completer<void>();
    await tester.pumpWidget(
      _harness(
        repository: repository,
        child: const AnimeHubPage(),
      ),
    );
    await tester.pump();
    expect(find.byType(PubgetSkeleton), findsWidgets);
    repository.gate!.complete();
    await tester.pumpAndSettle();
    expect(find.text('Frieren'), findsWidgets);
    expect(find.text('Top rated'), findsNothing);
    expect(find.text('Trending'), findsNothing);
    expect(find.text('Upcoming'), findsNothing);
    expect(find.text('This season', skipOffstage: false), findsWidgets);
    expect(find.text('Most popular', skipOffstage: false), findsWidgets);
  });

  testWidgets('hub empty state', (tester) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(
          page: const AnimePage(items: <Anime>[]),
          genres: const <AnimeGenre>[],
          seasons: const <AnimeSeasonYear>[],
        ),
        child: const AnimeHubPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(AnimeStrings.emptyCatalog), findsWidgets);
  });

  testWidgets('hub error state has retry', (tester) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(failure: const UnavailableError()),
        child: const AnimeHubPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(AnimeStrings.unableToLoad), findsWidgets);
    expect(find.text(AnimeStrings.retry), findsWidgets);
  });

  testWidgets('community tab exposes failed reads and retry controls', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeHubPage(),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(AnimeStrings.communityStats).first);
    await tester.pumpAndSettle();

    expect(find.text(AnimeStrings.unableToLoad), findsWidgets);
    expect(find.text(AnimeStrings.retry), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('anime hub remains layout-safe in RTL with enlarged text', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        textDirection: TextDirection.rtl,
        child: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.35)),
          child: const AnimeHubPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(AnimeHubPage), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty library tab remains pull-to-refreshable', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeLibraryPage(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search grid supports refresh and enlarged RTL text', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        textDirection: TextDirection.rtl,
        child: MediaQuery(
          data: const MediaQueryData(textScaler: TextScaler.linear(1.5)),
          child: const AnimeSearchPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('anime-hub-search')), 'frieren');
    await tester.pump(const Duration(milliseconds: 320));
    await tester.pumpAndSettle();

    expect(find.byType(RefreshIndicator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search empty results', (tester) async {
    final repository = FakeAnimeRepository(
      page: const AnimePage(items: <Anime>[]),
    );
    await tester.pumpWidget(
      _harness(repository: repository, child: const AnimeHubPage()),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('hub-open-search')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'zzz');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pumpAndSettle();
    expect(find.text(AnimeStrings.nothingFound), findsWidgets);
  });

  testWidgets('hub search field stays mounted while typing a name', (
    tester,
  ) async {
    final repository = FakeAnimeRepository();
    await tester.pumpWidget(
      _harness(repository: repository, child: const AnimeHubPage()),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('filter-type-tv')), findsNothing);
    await tester.tap(find.byKey(const Key('hub-search-cta')));
    await tester.pumpAndSettle();
    final search = find.byKey(const Key('anime-hub-search'));
    final element = tester.element(search);
    await tester.enterText(find.byType(TextField), 'frieren');
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 20));
    expect(tester.element(search), same(element));
    await tester.pumpAndSettle();
    expect(repository.searchCalls, greaterThan(0));
    expect(find.text('Frieren'), findsWidgets);
  });

  testWidgets('hub type and season chips search without a name', (tester) async {
    final repository = FakeAnimeRepository();
    await tester.pumpWidget(
      _harness(repository: repository, child: const AnimeHubPage()),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('filter-season-fall')), findsNothing);
    await tester.tap(find.byKey(const Key('hub-open-search')));
    await tester.pumpAndSettle();

    // Non-text constraints live in the filter sheet and only commit on Apply.
    await tester.tap(find.byKey(const Key('anime-search-filter')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('filter-type-tv')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-type-tv')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('filter-apply')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-apply')));
    await tester.pumpAndSettle();
    expect(repository.lastFilter?.type, AnimeTypeFilter.tv);
    expect(repository.searchCalls, greaterThan(0));
    expect(find.text('Frieren'), findsWidgets);

    await tester.tap(find.byKey(const Key('anime-search-filter')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('filter-season-fall')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-season-fall')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('filter-apply')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-apply')));
    await tester.pumpAndSettle();
    expect(repository.lastFilter?.season, AnimeSeason.fall);
    expect(repository.lastFilter?.year, isNotNull);
    expect(find.text('Frieren'), findsWidgets);

    await tester.tap(find.byKey(const Key('anime-search-filter')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('filter-sort-title')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-sort-title')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('filter-apply')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('filter-apply')));
    await tester.pumpAndSettle();
    expect(repository.lastFilter?.sort, AnimeSearchSort.title);
  });

  testWidgets('details success, character failure does not hide anime', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(
          charactersFailure: const NetworkError(),
        ),
        child: const AnimeDetailsPage(animeId: '52991'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Frieren'), findsWidgets);
    expect(find.text(AnimeStrings.rateAnime), findsWidgets);

    await tester.tap(find.byType(Tab).at(1));
    await tester.pumpAndSettle();
    expect(find.text(AnimeStrings.unableToLoad), findsWidgets);
  });

  testWidgets('character sheet labels a preview without a matching full profile', (
    tester,
  ) async {
    final repository = FakeAnimeRepository(
      characters: const <AnimeCharacter>[
        AnimeCharacter(
          id: '10',
          name: 'Jikan character',
          role: 'Main',
          imageUrl: 'https://example.test/character.jpg',
        ),
      ],
    )..characterDetailsReturnedId = 'anilist:10';
    await tester.pumpWidget(
      _harness(
        repository: repository,
        child: const AnimeDetailsPage(animeId: '52991'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Tab).at(1));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('character-10')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byKey(const Key('character-profile-unavailable')), findsOneWidget);
  });

  testWidgets('related groups are queried with canonical and provider anime IDs', (
    tester,
  ) async {
    final groups = _FakeAnimeLinkedGroups();
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        groupRepository: groups,
        child: const AnimeDetailsPage(animeId: '52991'),
      ),
    );
    await tester.pumpAndSettle();

    expect(groups.requestedIds, contains('52991'));
    expect(groups.requestedIds, contains('jikan:52991'));
  });

  testWidgets('favorite toggle writes through the canonical anime library', (
    tester,
  ) async {
    final libraryRepository = FakeAnimeLibraryRepository();
    final users = FakeUserRepository();
    final onboarding = OnboardingProvider(repository: users);
    await onboarding.saveProfile(
      authUser: const AuthUser(id: 'user-1', email: 'fan@example.com'),
      username: 'anime_fan',
      displayName: 'Anime Fan',
      avatarUrl: 'https://example.test/fan.jpg',
      favoriteAnimeIds: const <String>[],
      isProfileCompleted: true,
    );
    users.user = onboarding.profile;
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        libraryRepository: libraryRepository,
        onboarding: onboarding,
        child: const AnimeDetailsPage(animeId: '52991'),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('anime-favorite-heart')));
    await tester.pump();
    // The heart is icon-only; its state is the accessible tooltip.
    expect(find.byTooltip(AnimeStrings.favorited), findsWidgets);
    await tester.pumpAndSettle();
    expect(libraryRepository.entries['52991']?.favorite, isTrue);
  });

  testWidgets('character sheet opens immediately then fills in Jikan details', (
    tester,
  ) async {
    final gate = Completer<void>();
    final repository = FakeAnimeRepository(
      characters: const <AnimeCharacter>[
        AnimeCharacter(
          id: '10',
          name: 'Frieren',
          role: 'Main',
          imageUrl: 'https://example.test/char.jpg',
        ),
      ],
    )..characterDetailsGate = gate;
    await tester.pumpWidget(
      _harness(
        repository: repository,
        child: const AnimeDetailsPage(animeId: '52991'),
      ),
    );
    await tester.pumpAndSettle();
    // Characters live on the dedicated second tab, not the details tab.
    await tester.tap(find.byType(Tab).at(1));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const Key('character-10')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('character-10')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byKey(const Key('character-sheet')), findsOneWidget);
    expect(find.byKey(const Key('character-sheet-name')), findsOneWidget);
    expect(find.text('An elf mage.'), findsNothing);
    expect(repository.characterDetailsCalls, 1);
    gate.complete();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('An elf mage.'), findsWidgets);
    expect(find.text('フリーレン'), findsWidgets);
    expect(find.text(AnimeStrings.characterAbout), findsWidgets);
    expect(find.text(AnimeStrings.characterAnime), findsWidgets);
    expect(find.textContaining(AnimeStrings.malFavorites), findsWidgets);
  });

  testWidgets('details missing anime', (tester) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeDetailsPage(animeId: 'missing'),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(AnimeStrings.detailsMissing), findsWidgets);
  });

  testWidgets('genre browse shows list', (tester) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeBrowsePage(
          genreId: '1',
          genreName: 'Action',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Action'), findsWidgets);
    expect(find.text('Frieren'), findsWidgets);
  });

  testWidgets('season browse shows list', (tester) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        child: const AnimeBrowsePage(
          year: 2026,
          season: AnimeSeason.winter,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Winter 2026'), findsWidgets);
  });

  testWidgets('light and dark themes render hub cards', (tester) async {
    for (final theme in <ThemeData>[AppTheme.light, AppTheme.dark]) {
      await tester.pumpWidget(
        _harness(
          repository: FakeAnimeRepository(),
          theme: theme,
          child: AnimeHubPage(key: UniqueKey()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Frieren'), findsWidgets);
    }
  });

  testWidgets('rtl hub still shows titles', (tester) async {
    await tester.pumpWidget(
      _harness(
        repository: FakeAnimeRepository(),
        textDirection: TextDirection.rtl,
        child: const AnimeHubPage(),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Frieren'), findsWidgets);
  });
}

bool _containsAnimeHubPage(Widget widget) {
  if (widget is AnimeHubPage) return true;
  if (widget is MediaQuery) return _containsAnimeHubPage(widget.child);
  if (widget is Directionality) return _containsAnimeHubPage(widget.child);
  return false;
}

Widget _harness({
  required FakeAnimeRepository repository,
  required Widget child,
  ThemeData? theme,
  TextDirection textDirection = TextDirection.ltr,
  KirariRepository? kirari,
  OnboardingProvider? onboarding,
  FakeAnimeLibraryRepository? libraryRepository,
  GroupRepository? groupRepository,
}) {
  final network = NetworkService(probe: () async => true);
  final hub = AnimeHubProvider(repository: repository);
  final list = AnimeListProvider(
    repository: repository,
    debounce: Duration.zero,
  );
  final details = AnimeDetailsProvider(repository: repository);
  final library = AnimeLibraryProvider(
    repository: libraryRepository ?? FakeAnimeLibraryRepository(),
  )..bindUser('user-1');
  final auth = AuthProvider(
    repository: FakeAuthRepository(
      user: const AuthUser(id: 'user-1', email: 'fan@example.com'),
    ),
  )..initialize();
  final onboardingProvider =
      onboarding ?? OnboardingProvider(repository: FakeUserRepository());
  return MultiProvider(
    providers: [
      ChangeNotifierProvider<NetworkService>.value(value: network),
      ChangeNotifierProvider<ValueNotifier<AnimeProviderStatus>>.value(
        value: ValueNotifier(AnimeProviderStatus.primary),
      ),
      ChangeNotifierProvider<AnimeHubProvider>.value(value: hub),
      ChangeNotifierProvider<AnimeListProvider>.value(value: list),
      ChangeNotifierProvider<AnimeDetailsProvider>.value(value: details),
      ChangeNotifierProvider<AnimeLibraryProvider>.value(value: library),
      ChangeNotifierProvider<AuthProvider>.value(value: auth),
      ChangeNotifierProvider<OnboardingProvider>.value(
        value: onboardingProvider,
      ),
      if (groupRepository != null)
        Provider<GroupRepository>.value(value: groupRepository),
      if (kirari != null) Provider<KirariRepository>.value(value: kirari),
      if (child is AnimeCharacterPage) ...<SingleChildWidget>[
        Provider<AnimeRepository>.value(value: repository),
        Provider<AnimeHubSocialRepository>.value(
          value: const UnavailableAnimeHubSocialRepository(
            'Unavailable in this widget test.',
          ),
        ),
      ],
      if (_containsAnimeHubPage(child)) ...<SingleChildWidget>[
        Provider<AnimeRepository>.value(value: repository),
        Provider<Analytics>.value(value: const _NoopAnalytics()),
        ChangeNotifierProvider<AnimeHubSocialProvider>(
          create: (_) => AnimeHubSocialProvider(
            repository: const UnavailableAnimeHubSocialRepository(
              'Unavailable in this widget test.',
            ),
          ),
        ),
        ...animeHubRuntimeProviders(),
      ],
    ],
    child: MaterialApp(
      theme: theme ?? AppTheme.light,
      home: Directionality(textDirection: textDirection, child: child),
    ),
  );
}

final class _NoopAnalytics implements Analytics {
  const _NoopAnalytics();

  @override
  void logEvent(String name, {Map<String, Object?> parameters = const {}}) {}
}

final class _FakeAnimeKirariRepository extends Fake
    implements KirariRepository {
  String? entityType;
  final List<String> entityIds = <String>[];

  @override
  Future<List<KirariReel>> getReelsByEntity({
    required String entityType,
    required String entityId,
    int limit = 12,
  }) async {
    this.entityType = entityType;
    entityIds.add(entityId);
    return const <KirariReel>[
      KirariReel(
        id: 'reel-1',
        creatorId: 'creator-1',
        caption: 'A Kirari edit for One Piece',
        videoUrl: 'https://cdn.example/reel.mp4',
        coverUrl: 'https://cdn.example/cover.jpg',
        durationSeconds: 15,
        likesCount: 4,
        commentsCount: 1,
        creatorUsername: 'animefan',
      ),
    ];
  }
}

final class _FakeAnimeLinkedGroups extends Fake
    implements GroupRepository, AnimeLinkedGroupRepository {
  final List<String> requestedIds = <String>[];

  @override
  Future<Result<List<Group>>> listGroupsByAnime(
    String animeId, {
    int limit = 20,
  }) async {
    requestedIds.add(animeId);
    return const Success<List<Group>>(<Group>[]);
  }
}
