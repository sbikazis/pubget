import '../../../core/errors/failure.dart';
import '../../../core/errors/firebase_failure_mapper.dart';
import '../../../core/errors/result.dart';
import '../../../core/errors/retry.dart';
import '../../groups/repositories/group_worker_client.dart';
import '../models/anime_list_models.dart';
import 'anime_library_repository.dart';

final class FirebaseAnimeLibraryRepository implements AnimeLibraryRepository {
  FirebaseAnimeLibraryRepository({GroupWorkerClient? workerClient})
    : _workerClient = workerClient ?? HttpGroupWorkerClient.forFirebase();

  final GroupWorkerClient _workerClient;

  Future<Map<String, dynamic>> _call(
    String name, [
    Map<String, dynamic> data = const <String, dynamic>{},
  ]) => _workerClient.post('/callables/$name', data);

  @override
  Future<Result<AnimeListPage>> getList({
    AnimeListStatus? status,
    String? cursor,
    int limit = 20,
  }) => _guard(() async {
    final data = await _call('getAnimeList', <String, dynamic>{
      'status': ?status?.wireValue,
      'cursor': ?cursor,
      'limit': limit,
    });
    return AnimeListPage.fromMap(data);
  });

  @override
  Future<Result<AnimeListEntry>> setEntry({
    required String animeId,
    required AnimeListStatus status,
    String title = '',
    int? rating,
    bool? favorite,
  }) => _guard(() async {
    final data = await _call('setAnimeListEntry', <String, dynamic>{
      'animeId': animeId,
      'status': status.wireValue,
      'title': title,
      'rating': ?rating,
      'favorite': ?favorite,
    });
    return AnimeListEntry(
      animeId: data['animeId'] as String? ?? animeId,
      status: AnimeListStatusCodec.tryParse(data['status'] as String?) ?? status,
      title: data['title'] as String? ?? title,
      rating: (data['rating'] as num?)?.toInt() ?? rating,
      favorite: data['favorite'] == true || favorite == true,
      updatedAt: readAnimeTimestamp(data['updatedAt']) ?? DateTime.now().toUtc(),
    );
  });

  @override
  Future<Result<AnimeListEntry?>> setFavorite({
    required String animeId,
    required bool favorite,
    String title = '',
  }) => _guard(() async {
    final data = await _call('setAnimeListEntry', <String, dynamic>{
      'animeId': animeId,
      'favorite': favorite,
      'title': title,
    });
    if (data['removed'] == true) return null;
    return AnimeListEntry(
      animeId: data['animeId'] as String? ?? animeId,
      status: AnimeListStatusCodec.tryParse(data['status'] as String?) ??
          AnimeListStatus.wantToWatch,
      title: data['title'] as String? ?? title,
      rating: (data['rating'] as num?)?.toInt(),
      favorite: data['favorite'] == true,
      updatedAt: readAnimeTimestamp(data['updatedAt']) ?? DateTime.now().toUtc(),
    );
  });

  @override
  Future<Result<void>> syncFavorites({
    required List<String> favoriteAnimeIds,
    Map<String, String> titles = const <String, String>{},
  }) => _guard(() async {
    await _call('syncAnimeFavorites', <String, dynamic>{
      'favoriteAnimeIds': favoriteAnimeIds,
      'titles': titles,
    });
  });

  @override
  Future<Result<void>> removeEntry(String animeId) => _guard(() async {
    await _call('removeAnimeListEntry', <String, dynamic>{'animeId': animeId});
  });

  @override
  Future<Result<List<CharacterFavorite>>> getCharacterFavorites() =>
      _guard(() async {
        final data = await _call('getCharacterFavorites');
        final raw = data['items'] as List<Object?>? ?? const <Object?>[];
        return raw.whereType<Map>().map((item) =>
          CharacterFavorite.fromMap(Map<String, dynamic>.from(item)),
        ).toList(growable: false);
      });

  @override
  Future<Result<CharacterFavorite>> setCharacterFavorite({
    required String characterId,
    required bool favorite,
    String name = '',
    String? imageUrl,
    int? rating,
  }) => _guard(() async {
    final data = await _call('setCharacterFavorite', <String, dynamic>{
      'characterId': characterId,
      'favorite': favorite,
      'name': name,
      'imageUrl': ?imageUrl,
      'rating': ?rating,
    });
    return CharacterFavorite(
      characterId: data['characterId'] as String? ?? characterId,
      name: name,
      imageUrl: imageUrl,
      rating: (data['rating'] as num?)?.toInt() ?? rating,
    );
  });

  @override
  Future<Result<List<AnimeCustomList>>> getCustomLists({String? userId}) =>
      _guard(() async {
        final data = await _call('getCustomAnimeLists', <String, dynamic>{
          'userId': ?userId,
        });
        final raw = data['items'] as List<Object?>? ?? const <Object?>[];
        return raw.whereType<Map>().map((item) =>
          AnimeCustomList.fromMap(Map<String, dynamic>.from(item)),
        ).toList(growable: false);
      });

  @override
  Future<Result<AnimeCustomListDetail>> getCustomList({
    required String listId,
    String? userId,
  }) => _guard(() async {
    final data = await _call('getCustomAnimeList', <String, dynamic>{
      'listId': listId,
      'userId': ?userId,
    });
    return AnimeCustomListDetail.fromMap(data);
  });

  @override
  Future<Result<AnimeCustomList>> createCustomList({
    required String name,
    String description = '',
    bool private = false,
    List<String> animeIds = const <String>[],
  }) => _guard(() async {
    final data = await _call('createCustomAnimeList', <String, dynamic>{
      'name': name,
      'description': description,
      'private': private,
      'animeIds': animeIds,
    });
    return AnimeCustomList(
      id: data['id'] as String? ?? '',
      name: name,
      description: data['description'] as String? ?? description,
      private: data['private'] == true || private,
      itemsCount: (data['itemsCount'] as num?)?.toInt() ?? animeIds.length,
      ownerUid: '',
    );
  });

  @override
  Future<Result<void>> updateCustomList({
    required String listId,
    String? name,
    String? description,
    bool? private,
  }) => _guard(() async {
    await _call('updateCustomAnimeList', <String, dynamic>{
      'listId': listId,
      'name': ?name,
      'description': ?description,
      'private': ?private,
    });
  });

  @override
  Future<Result<void>> deleteCustomList(String listId) => _guard(() async {
    await _call('deleteCustomAnimeList', <String, dynamic>{'listId': listId});
  });

  @override
  Future<Result<void>> addToCustomList({
    required String listId,
    required String animeId,
    String title = '',
  }) => _guard(() async {
    await _call('addAnimeToCustomList', <String, dynamic>{
      'listId': listId,
      'animeId': animeId,
      'title': title,
    });
  });

  @override
  Future<Result<void>> removeFromCustomList({
    required String listId,
    required String animeId,
  }) => _guard(() async {
    await _call('removeAnimeFromCustomList', <String, dynamic>{
      'listId': listId,
      'animeId': animeId,
    });
  });

  @override
  Future<Result<List<CustomListMembership>>> getCustomListMembership(
    String animeId,
  ) => _guard(() async {
    final data = await _call('getCustomListsForAnime', <String, dynamic>{
      'animeId': animeId,
    });
    final raw = data['items'] as List<Object?>? ?? const <Object?>[];
    return raw.whereType<Map>().map((item) =>
      CustomListMembership.fromMap(Map<String, dynamic>.from(item)),
    ).toList(growable: false);
  });

  Future<Result<T>> _guard<T>(Future<T> Function() action) async {
    try {
      return Success(await runWithRetry(action, mapError: _fail));
    } on Object catch (error) {
      return FailureResult(_fail(error));
    }
  }
}

Failure _fail(Object error) {
  if (error is GroupWorkerException && error.statusCode == 401) {
    return PermissionError('Anime lists require a signed-in account.');
  }
  return mapFirebaseFailure(error, message: 'Anime list update failed.');
}
