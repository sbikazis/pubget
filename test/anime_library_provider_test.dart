import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/providers/anime_library_provider.dart';
import 'package:pubget/features/anime/repositories/anime_library_repository.dart';

void main() {
  test('thrown library reads and writes leave retryable states', () async {
    final repository = _FakeLibraryRepository()
      ..throwOnList = true
      ..throwOnCustomLists = true
      ..throwOnCustomListDetail = true
      ..throwOnWrite = true;
    final library = AnimeLibraryProvider(repository: repository);
    addTearDown(library.dispose);

    library.bindUser('alice');
    await Future<void>.delayed(Duration.zero);
    expect(library.state, LoadingState.error);

    repository.throwOnList = false;
    await library.load();
    expect(library.state, LoadingState.loaded);
    expect(library.customListsState, LoadingState.error);

    repository.throwOnCustomLists = false;
    await library.load();
    expect(library.customListsState, LoadingState.loaded);

    await library.loadCustomList('list-1');
    expect(library.customListLoading('list-1'), isFalse);
    expect(library.customListFailure('list-1'), isNotNull);
    repository.throwOnCustomListDetail = false;
    await library.loadCustomList('list-1');
    expect(library.customListLoading('list-1'), isFalse);
    expect(library.customListFailure('list-1'), isNull);
    expect(library.customListDetail('list-1'), isNotNull);

    final saved = await library.setStatus(
      animeId: '21',
      status: AnimeListStatus.watching,
      title: 'One Piece',
    );
    expect(saved.isSuccess, isFalse);
    expect(library.saving, isFalse);

    repository.throwOnWrite = false;
    final retried = await library.setStatus(
      animeId: '21',
      status: AnimeListStatus.watching,
      title: 'One Piece',
    );
    expect(retried.isSuccess, isTrue);
  });

  test('list status upserts one entry per anime', () async {
    final repository = _FakeLibraryRepository();
    final library = AnimeLibraryProvider(repository: repository);
    addTearDown(library.dispose);
    library.bindUser('alice');
    await library.load();
    await library.setStatus(
      animeId: '21',
      status: AnimeListStatus.watching,
      title: 'One Piece',
      rating: 9,
    );
    await library.setStatus(
      animeId: '21',
      status: AnimeListStatus.completed,
      title: 'One Piece',
      rating: 10,
    );
    expect(library.entryFor('21')?.status, AnimeListStatus.completed);
    expect(library.entryFor('21')?.rating, 10);
    expect(library.byStatus(AnimeListStatus.watching), isEmpty);
    expect(repository.writes, 2);
  });

  test('character favorites toggle without duplicating ids', () async {
    final repository = _FakeLibraryRepository();
    final library = AnimeLibraryProvider(repository: repository);
    addTearDown(library.dispose);
    library.bindUser('alice');
    await library.load();
    await library.toggleCharacter(characterId: 'luffy', name: 'Luffy');
    expect(library.isCharacterFavorite('luffy'), isTrue);
    await library.toggleCharacter(characterId: 'luffy', name: 'Luffy');
    expect(library.isCharacterFavorite('luffy'), isFalse);
  });

  test('unauthenticated library stays empty', () async {
    final library = AnimeLibraryProvider(repository: _FakeLibraryRepository());
    addTearDown(library.dispose);
    await library.load();
    expect(library.state, LoadingState.empty);
  });
}

final class _FakeLibraryRepository implements AnimeLibraryRepository {
  bool throwOnList = false;
  bool throwOnCustomLists = false;
  bool throwOnCustomListDetail = false;
  bool throwOnWrite = false;
  final Map<String, AnimeListEntry> entries = <String, AnimeListEntry>{};
  final Set<String> characters = <String>{};
  int writes = 0;

  @override
  Future<Result<AnimeListPage>> getList({
    AnimeListStatus? status,
    String? cursor,
    int limit = 20,
  }) async {
    if (throwOnList) throw StateError('anime list failed');
    final items = entries.values
        .where((entry) => status == null || entry.status == status)
        .toList(growable: false);
    return Success(AnimeListPage(items: items, hasMore: false));
  }

  @override
  Future<Result<AnimeListEntry>> setEntry({
    required String animeId,
    required AnimeListStatus status,
    String title = '',
    int? rating,
    bool? favorite,
  }) async {
    if (throwOnWrite) throw StateError('anime list write failed');
    writes += 1;
    final entry = AnimeListEntry(
      animeId: animeId,
      status: status,
      title: title,
      rating: rating,
    );
    entries[animeId] = entry;
    return Success(entry);
  }

  @override
  Future<Result<void>> removeEntry(String animeId) async {
    entries.remove(animeId);
    return const Success<void>(null);
  }

  @override
  Future<Result<List<CharacterFavorite>>> getCharacterFavorites() async =>
      Success(
        characters
            .map((id) => CharacterFavorite(characterId: id, name: id))
            .toList(growable: false),
      );

  @override
  Future<Result<CharacterFavorite>> setCharacterFavorite({
    required String characterId,
    required bool favorite,
    String name = '',
    String? imageUrl,
    int? rating,
  }) async {
    if (favorite) {
      characters.add(characterId);
    } else {
      characters.remove(characterId);
    }
    return Success(
      CharacterFavorite(characterId: characterId, name: name, rating: rating),
    );
  }

  @override
  Future<Result<AnimeCustomListDetail>> getCustomList({
    required String listId,
    String? userId,
  }) async {
    if (throwOnCustomListDetail) {
      throw StateError('custom list detail failed');
    }
    return Success(
      AnimeCustomListDetail(
        list: AnimeCustomList(id: listId, name: 'My list'),
        items: const <AnimeCustomListItem>[
          AnimeCustomListItem(animeId: '21', title: 'One Piece'),
        ],
      ),
    );
  }

  @override
  Future<Result<List<AnimeCustomList>>> getCustomLists({String? userId}) async {
    if (throwOnCustomLists) throw StateError('custom lists failed');
    return const Success<List<AnimeCustomList>>(<AnimeCustomList>[]);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
