import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/groups/models/group_catalog_models.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/groups/providers/group_catalog_provider.dart';
import 'package:pubget/features/groups/repositories/group_catalog_repository.dart';

void main() {
  test('anime catalog thrown failure exits loading and retry succeeds', () async {
    final repository = _FakeGroupCatalogRepository()..throwAnime = true;
    final provider = GroupCatalogProvider(
      repository: repository,
      debounce: Duration.zero,
    );
    addTearDown(provider.dispose);

    await provider.openAnime(const GroupCatalogRequest());
    expect(provider.animeState, LoadingState.error);
    expect(provider.animeFailure, isNotNull);

    repository.throwAnime = false;
    await provider.retryAnime();
    expect(provider.animeState, LoadingState.loaded);
    expect(provider.anime, hasLength(1));
    expect(provider.animeFailure, isNull);
  });

  test('character catalog thrown failure exits loading and retry succeeds', () async {
    final repository = _FakeGroupCatalogRepository()..throwCharacters = true;
    final provider = GroupCatalogProvider(
      repository: repository,
      debounce: Duration.zero,
    );
    addTearDown(provider.dispose);

    await provider.openCharacters(
      const GroupCharacterRequest.forAnime('jikan:52991'),
    );
    expect(provider.charactersState, LoadingState.error);
    expect(provider.charactersFailure, isNotNull);

    repository.throwCharacters = false;
    await provider.retryCharacters();
    expect(provider.charactersState, LoadingState.loaded);
    expect(provider.characters, hasLength(1));
    expect(provider.charactersFailure, isNull);
  });

  test('failed pagination clears loading and can retry the next page', () async {
    final repository = _FakeGroupCatalogRepository();
    final provider = GroupCatalogProvider(
      repository: repository,
      debounce: Duration.zero,
    );
    addTearDown(provider.dispose);

    await provider.openAnime(const GroupCatalogRequest());
    expect(provider.animeHasNextPage, isTrue);

    repository.throwAnime = true;
    await provider.loadMoreAnime();
    expect(provider.animeLoadingMore, isFalse);
    expect(provider.animeState, LoadingState.loaded);
    expect(provider.animePageFailure, isNotNull);
    expect(provider.anime, hasLength(1));

    repository.throwAnime = false;
    await provider.retryAnimePage();
    expect(provider.animeLoadingMore, isFalse);
    expect(provider.animeState, LoadingState.loaded);
    expect(provider.anime, hasLength(2));
    expect(provider.animePageFailure, isNull);
  });
}

final class _FakeGroupCatalogRepository implements GroupCatalogRepository {
  bool throwAnime = false;
  bool throwCharacters = false;

  @override
  Future<Result<GroupCatalogPage>> browseAnime(
    GroupCatalogRequest request, {
    int page = 1,
  }) async {
    if (throwAnime) throw StateError('anime catalog failed');
    return Success(
      GroupCatalogPage(
        items: <CatalogAnime>[
          CatalogAnime(
            id: page == 1 ? 'jikan:52991' : 'jikan:21',
            title: page == 1 ? 'Frieren' : 'One Piece',
          ),
        ],
        page: page,
        hasNextPage: page == 1,
      ),
    );
  }

  @override
  Future<Result<GroupCharacterPage>> browseCharacters(
    GroupCharacterRequest request, {
    int page = 1,
  }) async {
    if (throwCharacters) throw StateError('character catalog failed');
    return Success(
      GroupCharacterPage(
        items: <RoleplayCharacter>[
          RoleplayCharacter(
            key: page == 1 ? 'jikan:10' : 'jikan:11',
            name: page == 1 ? 'Frieren' : 'Fern',
            avatarUrl: '',
          ),
        ],
        page: page,
        hasNextPage: page == 1,
      ),
    );
  }
}
