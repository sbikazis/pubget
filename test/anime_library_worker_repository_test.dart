import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/repositories/firebase_anime_library_repository.dart';
import 'package:pubget/features/groups/repositories/group_worker_client.dart';

void main() {
  test('Worker outages are surfaced as unavailable, not offline', () async {
    final repository = FirebaseAnimeLibraryRepository(
      workerClient: _FakeWorker({}, error: const GroupWorkerException(503, 'backend unavailable')),
    );
    final result = await repository.getList();
    expect(result.failureOrNull, isA<UnavailableError>());
  });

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

    final favorite = await repository.setFavorite(
      animeId: '21',
      favorite: true,
      title: 'One Piece',
    );
    expect(favorite, isA<Success<AnimeListEntry?>>());
    final favoriteEntry = (favorite as Success<AnimeListEntry?>).value!;
    expect(favoriteEntry.status, AnimeListStatus.completed);
    expect(favoriteEntry.rating, 10);
    expect(favoriteEntry.favorite, isTrue);
    expect(worker.calls[2].$2, <String, dynamic>{
      'animeId': '21',
      'favorite': true,
      'title': 'One Piece',
    });

    final synced = await repository.syncFavorites(
      favoriteAnimeIds: const <String>['21', '22'],
      titles: const <String, String>{'21': 'One Piece'},
    );
    expect(synced.isSuccess, isTrue);
    expect(worker.calls[3].$1, '/callables/syncAnimeFavorites');
    expect(worker.calls[3].$2, <String, dynamic>{
      'favoriteAnimeIds': <String>['21', '22'],
      'titles': <String, String>{'21': 'One Piece'},
    });

    worker.responses['setAnimeListEntry'] = <String, dynamic>{
      'removed': true,
    };
    final clearedLegacyFavorite = await repository.setFavorite(
      animeId: 'legacy-21',
      favorite: false,
    );
    expect(clearedLegacyFavorite, isA<Success<AnimeListEntry?>>());
    expect((clearedLegacyFavorite as Success<AnimeListEntry?>).value, isNull);

    final characters = await repository.getCharacterFavorites();
    expect(characters, isA<Success<List<CharacterFavorite>>>());
    expect((characters as Success<List<CharacterFavorite>>).value.single.characterId, 'luffy');

    final customLists = await repository.getCustomLists();
    expect(customLists, isA<Success<List<AnimeCustomList>>>());
    expect((customLists as Success<List<AnimeCustomList>>).value.single.id, 'list-1');

    expect(worker.calls.map((call) => call.$1), [
      '/callables/getAnimeList',
      '/callables/setAnimeListEntry',
      '/callables/setAnimeListEntry',
      '/callables/syncAnimeFavorites',
      '/callables/setAnimeListEntry',
      '/callables/getCharacterFavorites',
      '/callables/getCustomAnimeLists',
    ]);
  });
}

final class _FakeWorker implements GroupWorkerClient {
  _FakeWorker(this.responses, {this.error});

  final Object? error;

  final Map<String, Map<String, dynamic>> responses;
  final List<(String, Map<String, dynamic>)> calls = [];

  @override
  Future<Map<String, dynamic>> post(
    String path,
    Map<String, dynamic> payload,
  ) async {
    calls.add((path, payload));
    if (error != null) throw error!;
    final route = path.split('/').last;
    return responses[route] ?? <String, dynamic>{};
  }
}
