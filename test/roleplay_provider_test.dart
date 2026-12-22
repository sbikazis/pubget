import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pubget/core/errors/failure.dart';
import 'package:pubget/core/errors/result.dart';
import 'package:pubget/core/loading/loading_state.dart';
import 'package:pubget/features/groups/models/group_catalog_models.dart';
import 'package:pubget/features/groups/models/group_models.dart';
import 'package:pubget/features/groups/providers/roleplay_provider.dart';
import 'package:pubget/features/groups/repositories/group_catalog_repository.dart';
import 'package:pubget/features/groups/repositories/roleplay_repository.dart';

void main() {
  test('a thrown roleplay context read becomes a retryable error', () async {
    final repository = _FakeRoleplayRepository()
      ..contextError = StateError('context unavailable');
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: _FakeCatalogRepository(),
    );
    addTearDown(provider.dispose);

    await provider.load('group-1');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isA<UnknownError>());
    expect(provider.characters, isEmpty);
  });

  test('a thrown character catalog read does not leave the tray loading', () async {
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: _FakeCatalogRepository()
        ..charactersError = StateError('catalog unavailable'),
    );
    addTearDown(provider.dispose);

    await provider.load('group-1');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isA<UnknownError>());
    expect(provider.characters, isEmpty);
  });

  test('a thrown reserve mutation returns a failure and restores the error state', () async {
    final repository = _FakeRoleplayRepository()
      ..reserveError = StateError('reservation unavailable');
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: _FakeCatalogRepository(),
    );
    addTearDown(provider.dispose);

    await provider.load('group-1');
    final result = await provider.reserve(
      'group-1',
      const RoleplayCharacter(
        key: 'character-1',
        name: 'Character One',
        avatarUrl: '',
      ),
    );

    expect(result.isSuccess, isFalse);
    expect(result.failureOrNull, isA<UnknownError>());
    expect(provider.state, LoadingState.error);
    expect(provider.failure, isA<UnknownError>());
  });

  test('a stale group route cannot reserve a character in another group', () async {
    final repository = _FakeRoleplayRepository();
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: _FakeCatalogRepository(),
    );
    addTearDown(provider.dispose);
    await provider.load('group-1');
    await provider.load('group-2');

    final result = await provider.reserve(
      'group-1',
      const RoleplayCharacter(key: 'character-1', name: 'Character One', avatarUrl: ''),
    );

    expect(result.isSuccess, isFalse);
    expect(repository.reserveCalls, 0);
  });

  test('a thrown character release returns a recoverable failure', () async {
    final repository = _FakeRoleplayRepository()
      ..releaseError = StateError('release unavailable');
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: _FakeCatalogRepository(),
    );
    addTearDown(provider.dispose);
    await provider.load('group-1');

    final result = await provider.release('group-1', 'character-1');

    expect(result.isSuccess, isFalse);
    expect(result.failureOrNull, isA<UnknownError>());
    expect(provider.state, LoadingState.error);
  });

  test('successful character release refreshes the available roster', () async {
    final catalog = _FakeCatalogRepository();
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);
    await provider.load('group-1');

    final result = await provider.release('group-1', 'character-1');

    expect(result.isSuccess, isTrue);
    expect(provider.state, LoadingState.loaded);
    expect(provider.characters.single.key, 'character-1');
    expect(catalog.characterCalls, 2);
  });

  test('a later catalog page failure never publishes a partial roster', () async {
    final catalog = _FakeCatalogRepository()
      ..pageResults = <int, Result<GroupCharacterPage>>{
        1: const Success(
          GroupCharacterPage(
            items: <RoleplayCharacter>[
              RoleplayCharacter(key: 'character-1', name: 'Character One', avatarUrl: ''),
            ],
            page: 1,
            hasNextPage: true,
          ),
        ),
        2: const FailureResult(
          UnknownError('page two unavailable'),
        ),
      };
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: catalog,
      maxPages: 2,
    );
    addTearDown(provider.dispose);

    await provider.load('group-1');

    expect(provider.state, LoadingState.error);
    expect(provider.failure, isA<UnknownError>());
    expect(provider.characters, isEmpty);
    expect(catalog.characterCalls, 2);
  });

  test('catalog page cap is an explicit incomplete-catalog error', () async {
    final catalog = _FakeCatalogRepository()
      ..pageResults = <int, Result<GroupCharacterPage>>{
        1: const Success(
          GroupCharacterPage(
            items: <RoleplayCharacter>[
              RoleplayCharacter(key: 'character-1', name: 'Character One', avatarUrl: ''),
            ],
            page: 1,
            hasNextPage: true,
          ),
        ),
      };
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: catalog,
      maxPages: 1,
    );
    addTearDown(provider.dispose);

    await provider.load('group-1');

    expect(provider.state, LoadingState.error);
    expect(provider.characters, isEmpty);
    expect(catalog.characterCalls, 1);
  });

  test('character search is sent to the server catalog in the active group scope', () async {
    final catalog = _FakeCatalogRepository();
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);
    await provider.load('group-1');

    await provider.searchCharacters('  Character Two  ');

    expect(catalog.requests.last.query, 'Character Two');
    expect(catalog.characterCalls, 2);
    expect(provider.state, LoadingState.loaded);
  });

  test('a stale context response cannot replace the newer group roster', () async {
    final repository = _FakeRoleplayRepository();
    final firstContext = Completer<Result<RoleplayGroupContext>>();
    repository.delayedGroupId = 'group-old';
    repository.delayedContext = firstContext;
    final catalog = _FakeCatalogRepository();
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);

    final oldLoad = provider.load('group-old');
    await Future<void>.delayed(Duration.zero);
    await provider.load('group-new');
    firstContext.complete(
      const Success(
        RoleplayGroupContext(
          type: GroupType.openRoleplay,
          reservedKeys: <String>{},
        ),
      ),
    );
    await oldLoad;

    expect(provider.state, LoadingState.loaded);
    expect(provider.characters.single.key, 'character-1');
    expect(catalog.characterCalls, 1);
  });
}

final class _FakeRoleplayRepository implements RoleplayRepository {
  Object? contextError;
  Object? reserveError;
  Object? releaseError;
  int reserveCalls = 0;
  String? delayedGroupId;
  Completer<Result<RoleplayGroupContext>>? delayedContext;

  @override
  Future<Result<RoleplayGroupContext>> roleplayContext(String groupId) async {
    if (groupId == delayedGroupId && delayedContext != null) {
      return delayedContext!.future;
    }
    if (contextError != null) throw contextError!;
    return const Success(
      RoleplayGroupContext(
        type: GroupType.openRoleplay,
        reservedKeys: <String>{},
      ),
    );
  }

  @override
  Future<Result<void>> reserveCharacter({
    required String groupId,
    required String characterKey,
    required RoleplayCharacter character,
  }) async {
    reserveCalls += 1;
    if (reserveError != null) throw reserveError!;
    return const Success<void>(null);
  }

  @override
  Future<Result<void>> releaseCharacter({
    required String groupId,
    required String characterKey,
  }) async {
    if (releaseError != null) throw releaseError!;
    return const Success<void>(null);
  }
}

final class _FakeCatalogRepository implements GroupCatalogRepository {
  Object? charactersError;
  Map<int, Result<GroupCharacterPage>>? pageResults;
  final List<GroupCharacterRequest> requests = <GroupCharacterRequest>[];
  int characterCalls = 0;

  @override
  Future<Result<GroupCatalogPage>> browseAnime(
    GroupCatalogRequest request, {
    int page = 1,
  }) async => const Success<GroupCatalogPage>(GroupCatalogPage.empty());

  @override
  Future<Result<GroupCharacterPage>> browseCharacters(
    GroupCharacterRequest request, {
    int page = 1,
  }) async {
    characterCalls += 1;
    requests.add(request);
    if (charactersError != null) throw charactersError!;
    final configured = pageResults?[page];
    if (configured != null) return configured;
    return const Success<GroupCharacterPage>(
      GroupCharacterPage(
        items: <RoleplayCharacter>[
          RoleplayCharacter(
            key: 'character-1',
            name: 'Character One',
            avatarUrl: '',
          ),
        ],
        page: 1,
        hasNextPage: false,
      ),
    );
  }
}
