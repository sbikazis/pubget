import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/groups/models/group_catalog_models.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/groups/providers/group_catalog_provider.dart';
import 'package:pubget/features/groups/repositories/group_catalog_repository.dart';

void main() {
  test('a thrown character catalog read becomes a recoverable error', () async {
    final repository = _FakeCatalogRepository()..throwCharacterReads = true;
    final provider = GroupCatalogProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.openCharacters(const GroupCharacterRequest.open());

    expect(provider.charactersState, LoadingState.error);
    expect(provider.charactersFailure, isA<UnknownError>());
    expect(provider.characters, isEmpty);
    expect(provider.charactersLoadingMore, isFalse);
  });

  test('character catalog retry recovers after a thrown read', () async {
    final repository = _FakeCatalogRepository()..throwCharacterReads = true;
    final provider = GroupCatalogProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.openCharacters(const GroupCharacterRequest.open());
    repository.throwCharacterReads = false;
    await provider.retryCharacters();

    expect(provider.charactersState, LoadingState.loaded);
    expect(provider.characters.single.key, 'character-1');
    expect(provider.charactersFailure, isNull);
  });

  test('a thrown pagination read keeps the roster and exposes page failure', () async {
    final repository = _FakeCatalogRepository();
    final provider = GroupCatalogProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.openCharacters(const GroupCharacterRequest.open());
    repository.throwSecondCharacterPage = true;
    await provider.loadMoreCharacters();

    expect(provider.charactersState, LoadingState.loaded);
    expect(provider.characters.single.key, 'character-1');
    expect(provider.charactersPageFailure, isA<UnknownError>());
    expect(provider.charactersLoadingMore, isFalse);
  });

  test('a thrown anime catalog read does not leave its picker loading', () async {
    final repository = _FakeCatalogRepository()..throwAnimeReads = true;
    final provider = GroupCatalogProvider(repository: repository);
    addTearDown(provider.dispose);

    await provider.openAnime(const GroupCatalogRequest());

    expect(provider.animeState, LoadingState.error);
    expect(provider.animeFailure, isA<UnknownError>());
    expect(provider.animeLoadingMore, isFalse);
  });
}

final class _FakeCatalogRepository implements GroupCatalogRepository {
  bool throwCharacterReads = false;
  bool throwSecondCharacterPage = false;
  bool throwAnimeReads = false;

  @override
  Future<Result<GroupCatalogPage>> browseAnime(
    GroupCatalogRequest request, {
    int page = 1,
  }) async {
    if (throwAnimeReads) throw StateError('anime catalog unavailable');
    return const Success<GroupCatalogPage>(GroupCatalogPage.empty());
  }

  @override
  Future<Result<GroupCharacterPage>> browseCharacters(
    GroupCharacterRequest request, {
    int page = 1,
  }) async {
    if (throwCharacterReads ||
        (throwSecondCharacterPage && page > 1)) {
      throw StateError('character catalog unavailable');
    }
    return Success<GroupCharacterPage>(
      GroupCharacterPage(
        items: const <RoleplayCharacter>[
          RoleplayCharacter(
            key: 'character-1',
            name: 'Character One',
            avatarUrl: '',
          ),
        ],
        page: page,
        hasNextPage: page == 1,
      ),
    );
  }
}
