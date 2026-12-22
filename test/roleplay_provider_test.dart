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
  test('a later catalog page failure never exposes a partial roster as complete', () async {
    final catalog = _FakeCatalogRepository(
      page: (request, page) => page == 1
          ? const Success<GroupCharacterPage>(
              GroupCharacterPage(
                items: <RoleplayCharacter>[
                  RoleplayCharacter(key: 'jikan:1', name: 'One', avatarUrl: ''),
                ],
                page: 1,
                hasNextPage: true,
              ),
            )
          : const FailureResult<GroupCharacterPage>(
              UnavailableError('page two failed'),
            ),
    );
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);

    await provider.load('g1');

    expect(provider.characters, isEmpty);
    expect(provider.state, LoadingState.error);
    expect(provider.failure?.message, 'page two failed');
  });

  test('a capped catalog is reported as incomplete, not a successful roster', () async {
    final catalog = _FakeCatalogRepository(
      page: (_, page) => Success<GroupCharacterPage>(
        GroupCharacterPage(
          items: <RoleplayCharacter>[
            RoleplayCharacter(
              key: 'jikan:$page',
              name: 'Character $page',
              avatarUrl: '',
            ),
          ],
          page: page,
          hasNextPage: true,
        ),
      ),
    );
    final provider = RoleplayProvider(
      repository: _FakeRoleplayRepository(),
      catalogRepository: catalog,
      maxPages: 2,
    );
    addTearDown(provider.dispose);

    await provider.load('g1');

    expect(provider.characters, isEmpty);
    expect(provider.state, LoadingState.error);
    expect(provider.failure?.message, contains('incomplete'));
  });

  test('search stays scoped to the linked anime and group membership', () async {
    final catalog = _FakeCatalogRepository();
    final repository = _FakeRoleplayRepository(
      context: const RoleplayGroupContext(
        type: GroupType.animeRoleplay,
        animeId: 'jikan:42',
        reservedKeys: <String>{},
      ),
    );
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);

    await provider.load('g1');
    await provider.searchCharacters('  naruto  ');
    await Future<void>.delayed(const Duration(milliseconds: 350));

    expect(catalog.requests.last.animeId, 'jikan:42');
    expect(catalog.requests.last.query, 'naruto');
    expect(catalog.requests.last.groupId, 'g1');
  });

  test('reserve and release refresh the owned character and available roster', () async {
    final repository = _FakeRoleplayRepository(
      context: RoleplayGroupContext(
        type: GroupType.openRoleplay,
        reservedKeys: <String>{'jikan:1'},
        currentCharacter: const RoleplayCharacter(
          key: 'jikan:1',
          name: 'One',
          avatarUrl: '',
        ),
      ),
    );
    final catalog = _FakeCatalogRepository();
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);

    await provider.load('g1');
    expect(provider.currentCharacter?.key, 'jikan:1');
    expect(provider.characters.map((item) => item.key), <String>['jikan:2']);

    final reserve = await provider.reserve(
      'g1',
      const RoleplayCharacter(
        key: 'jikan:2',
        name: 'Two',
        avatarUrl: 'https://img.example.test/two.jpg',
      ),
    );
    expect(reserve.isSuccess, isTrue);
    expect(provider.currentCharacter?.key, 'jikan:2');
    expect(provider.characters.map((item) => item.key), <String>['jikan:1']);

    final release = await provider.release('g1');
    expect(release.isSuccess, isTrue);
    expect(provider.currentCharacter, isNull);
    expect(provider.characters.map((item) => item.key), <String>['jikan:1', 'jikan:2']);
  });

  test('a reservation conflict refreshes the server roster before returning', () async {
    final repository = _FakeRoleplayRepository(
      reserveResult: const FailureResult<void>(
        TransactionConflictError('already reserved'),
      ),
    );
    final catalog = _FakeCatalogRepository();
    final provider = RoleplayProvider(
      repository: repository,
      catalogRepository: catalog,
    );
    addTearDown(provider.dispose);

    await provider.load('g1');
    final result = await provider.reserve(
      'g1',
      const RoleplayCharacter(key: 'jikan:1', name: 'One', avatarUrl: ''),
    );

    expect(result.isSuccess, isFalse);
    expect(provider.failure?.message, 'already reserved');
    expect(catalog.requests.length, greaterThan(1));
  });
}

final class _FakeRoleplayRepository implements RoleplayRepository {
  _FakeRoleplayRepository({
    RoleplayGroupContext? context,
    this.reserveResult,
  }) : context = context ??
            const RoleplayGroupContext(
              type: GroupType.openRoleplay,
              reservedKeys: <String>{},
            );

  RoleplayGroupContext context;
  final Result<void>? reserveResult;

  @override
  Future<Result<RoleplayGroupContext>> roleplayContext(String groupId) async =>
      Success<RoleplayGroupContext>(context);

  @override
  Future<Result<void>> reserveCharacter({
    required String groupId,
    required String characterKey,
    required RoleplayCharacter character,
  }) async {
    final result = reserveResult ?? const Success<void>(null);
    if (result.isSuccess) {
      context = RoleplayGroupContext(
        type: context.type,
        animeId: context.animeId,
        reservedKeys: <String>{characterKey},
        currentCharacter: character,
      );
    }
    return result;
  }

  @override
  Future<Result<void>> releaseCharacter({
    required String groupId,
    required String characterKey,
  }) async {
    context = RoleplayGroupContext(
      type: context.type,
      animeId: context.animeId,
      reservedKeys: const <String>{},
    );
    return const Success<void>(null);
  }
}

final class _FakeCatalogRepository implements GroupCatalogRepository {
  _FakeCatalogRepository({this.page});

  final Result<GroupCharacterPage> Function(
    GroupCharacterRequest request,
    int page,
  )? page;
  final List<GroupCharacterRequest> requests = <GroupCharacterRequest>[];

  @override
  Future<Result<GroupCharacterPage>> browseCharacters(
    GroupCharacterRequest request, {
    int page = 1,
  }) async {
    requests.add(request);
    final custom = this.page;
    if (custom != null) return custom(request, page);
    final all = <RoleplayCharacter>[
      const RoleplayCharacter(key: 'jikan:1', name: 'One', avatarUrl: ''),
      const RoleplayCharacter(key: 'jikan:2', name: 'Two', avatarUrl: ''),
    ];
    final query = request.query.toLowerCase();
    final items = query.isEmpty
        ? all
        : all.where((item) => item.name.toLowerCase().contains(query)).toList();
    return Success<GroupCharacterPage>(
      GroupCharacterPage(items: items, page: page, hasNextPage: false),
    );
  }

  @override
  Future<Result<GroupCatalogPage>> browseAnime(
    GroupCatalogRequest request, {
    int page = 1,
  }) async => const Success<GroupCatalogPage>(
    GroupCatalogPage(items: <CatalogAnime>[], page: 1, hasNextPage: false),
  );
}
