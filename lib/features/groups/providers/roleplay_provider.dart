import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/group_catalog_models.dart';
import '../models/group_models.dart';
import '../repositories/group_catalog_repository.dart';
import '../repositories/roleplay_repository.dart';

/// Server-backed roleplay roster and the signed-in member's reservation.
final class RoleplayProvider extends ChangeNotifier {
  RoleplayProvider({
    required RoleplayRepository repository,
    required GroupCatalogRepository catalogRepository,
    this.pageSize = 25,
    this.maxPages = 20,
  }) : _repository = repository,
       _catalog = catalogRepository;

  final RoleplayRepository _repository;
  final GroupCatalogRepository _catalog;
  final int pageSize;
  final int maxPages;

  List<RoleplayCharacter> _characters = const <RoleplayCharacter>[];
  RoleplayCharacter? _currentCharacter;
  RoleplayGroupContext? _context;
  String? _groupId;
  String _query = '';
  int _generation = 0;
  bool _mutating = false;
  LoadingState _state = LoadingState.initial;
  Failure? _failure;

  List<RoleplayCharacter> get characters => _characters;
  RoleplayCharacter? get currentCharacter => _currentCharacter;
  LoadingState get state => _state;
  Failure? get failure => _failure;
  bool get isMutating => _mutating;
  String get query => _query;

  Future<void> load(String groupId) async {
    _groupId = groupId;
    _query = '';
    await _refresh(showLoading: true);
  }

  Future<void> searchCharacters(String query) async {
    final normalized = query.trim();
    if (normalized == _query || _groupId == null) return;
    _query = normalized;
    await _refresh(showLoading: false);
  }

  Future<void> refresh() => _refresh(showLoading: false);

  Future<void> _refresh({required bool showLoading}) async {
    final groupId = _groupId;
    if (groupId == null || groupId.isEmpty) return;
    final generation = ++_generation;
    if (showLoading || _characters.isEmpty) {
      _state = LoadingState.loading;
    } else {
      _state = LoadingState.refreshing;
    }
    _failure = null;
    notifyListeners();

    final contextResult = await _repository.roleplayContext(groupId);
    if (generation != _generation) return;
    if (contextResult case FailureResult<RoleplayGroupContext> failed) {
      _setFailure(failed.failure);
      return;
    }
    final context = contextResult.valueOrNull!;
    _context = context;
    _currentCharacter = context.currentCharacter;
    if (context.type != GroupType.animeRoleplay &&
        context.type != GroupType.openRoleplay) {
      _characters = const <RoleplayCharacter>[];
      _state = LoadingState.empty;
      notifyListeners();
      return;
    }

    final roster = await _roster(groupId, context, _query);
    if (generation != _generation) return;
    roster.fold(
      onSuccess: (items) {
        _characters = items;
        _state = items.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
        _failure = null;
      },
      onFailure: _setFailure,
    );
    notifyListeners();
  }

  /// Fetch every page or surface an explicit error. Never present a partial
  /// roster as a complete catalog after a page failure or a page-cap hit.
  Future<Result<List<RoleplayCharacter>>> _roster(
    String groupId,
    RoleplayGroupContext context,
    String query,
  ) async {
    final reserved = context.reservedKeys;
    final currentKey = context.currentCharacter?.key;
    final collected = <String, RoleplayCharacter>{};
    var hasNextPage = true;
    for (var page = 1; page <= maxPages && hasNextPage; page += 1) {
      final request = GroupCharacterRequest.search(
        animeId: context.type == GroupType.animeRoleplay
            ? context.animeId
            : null,
        query: query,
        groupId: groupId,
      );
      final result = await _catalog.browseCharacters(request, page: page);
      if (result case FailureResult<GroupCharacterPage> failed) {
        return FailureResult<List<RoleplayCharacter>>(failed.failure);
      }
      final pageData = result.valueOrNull!;
      if (pageData.page != page ||
          (pageData.hasNextPage && pageData.items.isEmpty)) {
        return const FailureResult<List<RoleplayCharacter>>(
          MalformedDataError(),
        );
      }
      for (final character in pageData.items) {
        if (reserved.contains(character.key) && character.key != currentKey) {
          continue;
        }
        if (character.key == currentKey) continue;
        collected.putIfAbsent(character.key, () => character);
      }
      hasNextPage = pageData.hasNextPage;
      if (page < maxPages && pageData.items.length > pageSize) {
        return const FailureResult<List<RoleplayCharacter>>(
          MalformedDataError(),
        );
      }
    }
    if (hasNextPage) {
      return const FailureResult<List<RoleplayCharacter>>(
        UnavailableError('The character catalog is incomplete. Refine your search and try again.'),
      );
    }
    return Success<List<RoleplayCharacter>>(
      collected.values.toList(growable: false),
    );
  }

  Future<Result<void>> reserve(
    String groupId,
    RoleplayCharacter character,
  ) async {
    if (_mutating) {
      return const FailureResult<void>(
        TransactionConflictError('A character change is already in progress.'),
      );
    }
    _mutating = true;
    notifyListeners();
    final result = await _repository.reserveCharacter(
      groupId: groupId,
      characterKey: character.key,
      character: character,
    );
    _mutating = false;
    if (result.isSuccess) {
      _groupId = groupId;
      await _refresh(showLoading: false);
    } else {
      final failure = result.failureOrNull!;
      _failure = failure;
      _state = failure is NetworkError
          ? LoadingState.offline
          : LoadingState.error;
      notifyListeners();
      // A conflict may mean another member won the reservation. Refresh the
      // authoritative roster before exposing another selection.
      await _refresh(showLoading: false);
    }
    return result;
  }

  Future<Result<void>> release(String groupId) async {
    final characterKey = _currentCharacter?.key;
    if (characterKey == null || characterKey.isEmpty) {
      return const FailureResult<void>(
        ValidationError('There is no character reservation to release.'),
      );
    }
    if (_mutating) {
      return const FailureResult<void>(
        TransactionConflictError('A character change is already in progress.'),
      );
    }
    _mutating = true;
    notifyListeners();
    final result = await _repository.releaseCharacter(
      groupId: groupId,
      characterKey: characterKey,
    );
    _mutating = false;
    if (result.isSuccess) {
      await _refresh(showLoading: false);
    } else {
      _failure = result.failureOrNull;
      notifyListeners();
      await _refresh(showLoading: false);
    }
    return result;
  }

  void _setFailure(Failure failure) {
    _failure = failure;
    _state = failure is NetworkError
        ? LoadingState.offline
        : LoadingState.error;
    notifyListeners();
  }

  @override
  void dispose() {
    _generation += 1;
    super.dispose();
  }
}
