import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/group_catalog_models.dart';
import '../models/group_models.dart';
import '../repositories/group_catalog_repository.dart';
import '../repositories/roleplay_repository.dart';

/// The reserve tray on a roleplay group.
///
/// The roster comes from the server catalog, not from a device table: an anime
/// group gets the cast of the whole work — every season of it — and an open
/// group gets the character catalog itself. The previous version asked the
/// client-side anime repository for one season's cast and, for open groups, a
/// `character_stats` popularity table that is empty until the community has
/// rated characters, so a new product could not open a roleplay group at all.
final class RoleplayProvider extends ChangeNotifier {
  RoleplayProvider({
    required RoleplayRepository repository,
    required GroupCatalogRepository catalogRepository,
    this.pageSize = 25,
    this.maxPages = 12,
  }) : _repository = repository,
       _catalog = catalogRepository;

  final RoleplayRepository _repository;
  final GroupCatalogRepository _catalog;
  final int pageSize;

  /// A bound on how far the tray will page. The catalog caps a work's family,
  /// so this reads the whole roster rather than the first page while never
  /// turning one screen into an unbounded crawl.
  final int maxPages;
  List<RoleplayCharacter> _characters = const <RoleplayCharacter>[];
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  int _loadEpoch = 0;
  String? _groupId;
  RoleplayGroupContext? _context;
  String _query = '';
  bool _disposed = false;

  List<RoleplayCharacter> get characters => _characters;
  LoadingState get state => _state;
  Failure? get failure => _failure;

  Future<void> load(String groupId) async {
    if (_groupId != groupId) {
      _query = '';
      _context = null;
    }
    _groupId = groupId;
    final epoch = ++_loadEpoch;
    _characters = const <RoleplayCharacter>[];
    _failure = null;
    _state = LoadingState.loading;
    _safeNotify();
    try {
      final context = await _repository.roleplayContext(groupId);
      if (_disposed || epoch != _loadEpoch) return;
      if (context.isSuccess) {
        _context = context.valueOrNull!;
        await _loadCatalog(_context!, epoch);
      } else {
        _setFailure(context.failureOrNull!);
      }
    } on Object {
      if (_disposed || epoch != _loadEpoch) return;
      _setFailure(
        const UnknownError(
          'Roleplay characters could not be loaded. Please retry.',
        ),
      );
    }
  }

  /// Search within the current group's canonical character catalog. The query
  /// stays scoped to the linked anime for anime-roleplay groups.
  Future<void> searchCharacters(String query) async {
    final context = _context;
    final groupId = _groupId;
    if (_disposed || context == null || groupId == null) return;
    _query = query.trim();
    final epoch = ++_loadEpoch;
    _state = LoadingState.loading;
    _failure = null;
    _safeNotify();
    await _loadCatalog(context, epoch);
  }

  Future<void> _loadCatalog(
    RoleplayGroupContext context,
    int epoch,
  ) async {
    try {
      final reserved = context.reservedKeys;
      final catalog = await _roster(context, reserved, _query);
      if (_disposed || epoch != _loadEpoch) return;
      catalog.fold(
        onSuccess: (characters) {
          _characters = characters;
          _state = characters.isEmpty
              ? LoadingState.empty
              : LoadingState.loaded;
          _failure = null;
        },
        onFailure: _setFailure,
      );
      _safeNotify();
    } on Object {
      if (_disposed || epoch != _loadEpoch) return;
      _setFailure(
        const UnknownError(
          'The character catalog could not be loaded. Please retry.',
        ),
      );
    }
  }

  /// Reads the roster page by page and drops the characters the group has
  /// already taken, so the tray shows what is actually left to pick.
  Future<Result<List<RoleplayCharacter>>> _roster(
    RoleplayGroupContext context,
    Set<String> reserved,
    String query,
  ) async {
    final type = context.type;
    if (type == null || type == GroupType.public) {
      return const Success(<RoleplayCharacter>[]);
    }
    final animeId = context.animeId?.trim() ?? '';
    final bound = type == GroupType.animeRoleplay;
    if (bound && animeId.isEmpty) {
      return const Success(<RoleplayCharacter>[]);
    }
    final collected = <String, RoleplayCharacter>{};
    var hasNextPage = true;
    for (var page = 1; page <= maxPages && hasNextPage; page += 1) {
      final request = bound
          ? GroupCharacterRequest.forAnime(animeId, query: query)
          : GroupCharacterRequest.open(query: query);
      final result = await _catalog.browseCharacters(request, page: page);
      if (result case FailureResult<GroupCharacterPage> failure) {
        // Never publish a partial roster as complete. Doing so can hide
        // available characters and make a failed page look like a valid end.
        return FailureResult<List<RoleplayCharacter>>(failure.failure);
      }
      final pageData = result.valueOrNull!;
      if (pageData.page != page || (pageData.hasNextPage && pageData.items.isEmpty)) {
        return const FailureResult<List<RoleplayCharacter>>(
          UnknownError('The character catalog returned an incomplete page. Please retry.'),
        );
      }
      for (final character in pageData.items) {
        if (reserved.contains(character.key)) continue;
        collected.putIfAbsent(character.key, () => character);
      }
      hasNextPage = pageData.hasNextPage;
    }
    if (hasNextPage) {
      return const FailureResult<List<RoleplayCharacter>>(
        UnknownError('The character catalog is larger than the supported page limit. Please narrow your search.'),
      );
    }
    return Success<List<RoleplayCharacter>>(collected.values.toList(growable: false));
  }

  Future<Result<void>> reserve(
    String groupId,
    RoleplayCharacter character,
  ) async {
    if (_groupId != groupId) {
      return const FailureResult<void>(
        UnknownError('The active group changed before reserving the character.'),
      );
    }
    final epoch = _loadEpoch;
    _state = LoadingState.refreshing;
    _safeNotify();
    late final Result<void> result;
    try {
      result = await _repository.reserveCharacter(
        groupId: groupId,
        characterKey: character.key,
        character: character,
      );
    } on Object {
      const failure = UnknownError(
        'The character could not be reserved. Please try again.',
      );
      if (!_disposed && epoch == _loadEpoch && _groupId == groupId) {
        _setFailure(failure);
      }
      return const FailureResult<void>(failure);
    }
    if (_disposed || epoch != _loadEpoch || _groupId != groupId) {
      return result;
    }
    result.fold(
      onSuccess: (_) {
        _characters = _characters
            .where((item) => item.key != character.key)
            .toList(growable: false);
        _state = _characters.isEmpty
            ? LoadingState.empty
            : LoadingState.loaded;
        _failure = null;
        _safeNotify();
      },
      onFailure: _setFailure,
    );
    return result;
  }

  Future<Result<void>> release(
    String groupId,
    String characterKey,
  ) async {
    if (_groupId != groupId || characterKey.trim().isEmpty) {
      return const FailureResult<void>(
        UnknownError('The active roleplay character could not be identified.'),
      );
    }
    final epoch = _loadEpoch;
    _state = LoadingState.refreshing;
    _failure = null;
    _safeNotify();
    late final Result<void> result;
    try {
      result = await _repository.releaseCharacter(
        groupId: groupId,
        characterKey: characterKey,
      );
    } on Object {
      const failure = UnknownError(
        'The character could not be released. Please try again.',
      );
      if (!_disposed && epoch == _loadEpoch && _groupId == groupId) {
        _setFailure(failure);
      }
      return const FailureResult<void>(failure);
    }
    if (_disposed || epoch != _loadEpoch || _groupId != groupId) {
      return result;
    }
    if (!result.isSuccess) {
      _setFailure(result.failureOrNull!);
      return result;
    }
    await load(groupId);
    return result;
  }

  void _setFailure(Failure failure) {
    _failure = failure;
    _state = failure is NetworkError
        ? LoadingState.offline
        : LoadingState.error;
    _safeNotify();
  }

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _loadEpoch += 1;
    super.dispose();
  }
}