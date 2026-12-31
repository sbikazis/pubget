import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/anime/models/anime_list_models.dart';
import 'package:pubget/features/anime/providers/anime_library_provider.dart';
import 'package:pubget/features/anime/repositories/anime_library_repository.dart';

void main() {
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

  test('favorite toggles preserve watch status and later status edits', () async {
    final repository = _FakeLibraryRepository();
    final library = AnimeLibraryProvider(repository: repository);
    addTearDown(library.dispose);
    library.bindUser('alice');
    await library.load();

    await library.setStatus(
      animeId: '21',
      status: AnimeListStatus.watching,
      title: 'One Piece',
    );
    await library.setFavorite(
      animeId: '21',
      favorite: true,
      title: 'One Piece',
    );
    expect(library.entryFor('21')?.status, AnimeListStatus.watching);
    expect(library.isFavorite('21'), isTrue);

    await library.setStatus(
      animeId: '21',
      status: AnimeListStatus.completed,
      title: 'One Piece',
    );
    expect(library.entryFor('21')?.status, AnimeListStatus.completed);
    expect(library.isFavorite('21'), isTrue);
  });

  test('late writes from a previous account cannot populate the new library', () async {
    final repository = _FakeLibraryRepository();
    final library = AnimeLibraryProvider(repository: repository);
    addTearDown(library.dispose);
    library.bindUser('alice');
    await library.load();

    final pending = Completer<Result<AnimeListEntry>>();
    repository.pendingWrite = pending;
    final write = library.setStatus(
      animeId: '21',
      status: AnimeListStatus.watching,
      title: 'One Piece',
    );
    await Future<void>.delayed(Duration.zero);

    library.bindUser('bob');
    pending.complete(
      Success(
        AnimeListEntry(
          animeId: '21',
          status: AnimeListStatus.watching,
          title: 'One Piece',
        ),
      ),
    );
    await write;

    expect(library.entries, isEmpty);
    expect(library.saving, isFalse);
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

  test('thrown library reads leave an error state and can retry', () async {
    final repository = _FakeLibraryRepository()..throwOnRead = true;
    final library = AnimeLibraryProvider(repository: repository);
    addTearDown(library.dispose);

    library.bindUser('alice');
    await library.load();
    expect(library.state, LoadingState.error);
    expect(library.failure, isNotNull);

    repository.throwOnRead = false;
    await library.load();
    expect(library.state, LoadingState.loaded);
  });

  test('unauthenticated library stays empty', () async {
    final library = AnimeLibraryProvider(repository: _FakeLibraryRepository());
    addTearDown(library.dispose);
    await library.load();
    expect(library.state, LoadingState.empty);
  });
}

final class _FakeLibraryRepository implements AnimeLibraryRepository {
  final Map<String, AnimeListEntry> entries = <String, AnimeListEntry>{};
  final Set<String> characters = <String>{};
  int writes = 0;
  bool throwOnRead = false;
  Completer<Result<AnimeListEntry>>? pendingWrite;

  @override
  Future<Result<AnimeListPage>> getList({
    AnimeListStatus? status,
    String? cursor,
    int limit = 20,
  }) async {
    if (throwOnRead) throw StateError('library read failed');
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
    writes += 1;
    final entry = AnimeListEntry(
      animeId: animeId,
      status: status,
      title: title,
      rating: rating,
      favorite: favorite ?? entries[animeId]?.favorite ?? false,
    );
    final pending = pendingWrite;
    if (pending != null) return pending.future;
    entries[animeId] = entry;
    return Success(entry);
  }

  @override
  Future<Result<AnimeListEntry?>> setFavorite({
    required String animeId,
    required bool favorite,
    String title = '',
  }) async {
    final previous = entries[animeId];
    if (!favorite && previous == null) {
      return const Success<AnimeListEntry?>(null);
    }
    final entry = AnimeListEntry(
      animeId: animeId,
      status: previous?.status ?? AnimeListStatus.wantToWatch,
      title: title.isEmpty ? previous?.title ?? '' : title,
      rating: previous?.rating,
      favorite: favorite,
    );
    entries[animeId] = entry;
    return Success<AnimeListEntry?>(entry);
  }

  @override
  Future<Result<void>> syncFavorites({
    required List<String> favoriteAnimeIds,
    Map<String, String> titles = const <String, String>{},
  }) async {
    final requested = favoriteAnimeIds.toSet();
    for (final id in entries.keys.toList(growable: false)) {
      if (!requested.contains(id) && entries[id]!.favorite) {
        final current = entries[id]!;
        entries[id] = AnimeListEntry(
          animeId: id,
          status: current.status,
          title: current.title,
          rating: current.rating,
          favorite: false,
        );
      }
    }
    for (final id in favoriteAnimeIds) {
      final result = await setFavorite(
        animeId: id,
        favorite: true,
        title: titles[id] ?? '',
      );
      if (result.failureOrNull != null) return FailureResult<void>(result.failureOrNull!);
    }
    return const Success<void>(null);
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
  Future<Result<List<AnimeCustomList>>> getCustomLists({String? userId}) async =>
      const Success<List<AnimeCustomList>>(<AnimeCustomList>[]);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
