import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/repositories/firebase_anime_library_repository.dart';
import 'package:pubget/features/groups/repositories/group_worker_client.dart';

void main() {
  test('anime library reads and writes use authenticated Worker callables', () async {
    final worker = _FakeWorker({
      'getAnimeList': {
        'items': [
          {'animeId': '21', 'status': 'watching', 'title': 'One Piece'},
        ],
        'hasMore': false,
      },
      'setAnimeListEntry': {
        'animeId': '21',
        'status': 'completed',
        'title': 'One Piece',
        'rating': 10,
        'favorite': true,
      },
      'getCharacterFavorites': {
        'items': [
          {'characterId': 'luffy', 'name': 'Luffy', 'rating': 9},
        ],
      },
      'getCustomAnimeLists': {
        'items': [
          {'id': 'list-1', 'name': 'Favorites', 'private': false},
        ],
      },
    });
    final repository = FirebaseAnimeLibraryRepository(workerClient: worker);

    final list = await repository.getList(status: AnimeListStatus.watching);
    expect(list, isA<Success<AnimeListPage>>());
    expect((list as Success<AnimeListPage>).value.items.single.animeId, '21');
    expect(worker.calls.first.$1, '/callables/getAnimeList');
    expect(worker.calls.first.$2, containsPair('status', 'watching'));
    expect(worker.calls.first.$2, containsPair('limit', 20));

    final updated = await repository.setEntry(
      animeId: '21',
      status: AnimeListStatus.completed,
      title: 'One Piece',
      rating: 10,
      favorite: true,
    );
    expect(updated, isA<Success<AnimeListEntry>>());
    expect((updated as Success<AnimeListEntry>).value.status, AnimeListStatus.completed);

    final characters = await repository.getCharacterFavorites();
    expect(characters, isA<Success<List<CharacterFavorite>>>());
    expect((characters as Success<List<CharacterFavorite>>).value.single.characterId, 'luffy');

    final customLists = await repository.getCustomLists();
    expect(customLists, isA<Success<List<AnimeCustomList>>>());
    expect((customLists as Success<List<AnimeCustomList>>).value.single.id, 'list-1');

    expect(worker.calls.map((call) => call.$1), [
      '/callables/getAnimeList',
      '/callables/setAnimeListEntry',
      '/callables/getCharacterFavorites',
      '/callables/getCustomAnimeLists',
    ]);
  });
}

final class _FakeWorker implements GroupWorkerClient {
  _FakeWorker(this.responses);

  final Map<String, Map<String, dynamic>> responses;
  final List<(String, Map<String, dynamic>)> calls = [];

  @override
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> payload,
  ) async {
    calls.add((path, payload));
    final route = path.split('/').last;
    return responses[route] ?? <String, dynamic>{};
  }
}
