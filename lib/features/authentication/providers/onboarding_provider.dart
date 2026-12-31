import 'package:flutter/foundation.dart';

import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/loading/loading_state.dart';
import '../models/auth_user.dart';
import '../../social/models/profile_section_privacy.dart';
import '../models/pubget_user.dart';
import '../models/username_status.dart';
import '../repositories/user_repository.dart';
import '../../anime/repositories/anime_library_repository.dart';

final class OnboardingProvider extends ChangeNotifier {
  OnboardingProvider({
    required UserRepository repository,
    AnimeLibraryRepository? animeLibraryRepository,
  }) : _repository = repository,
       _animeLibraryRepository = animeLibraryRepository;

  final UserRepository _repository;
  final AnimeLibraryRepository? _animeLibraryRepository;
  PubgetUser? _profile;
  LoadingState _state = LoadingState.initial;
  Failure? _failure;
  String? _boundUserId;
  int _sessionGeneration = 0;
  bool _disposed = false;

  void bindUser(String? userId) {
    if (_boundUserId == userId) return;
    _boundUserId = userId;
    _sessionGeneration += 1;
    _profile = null;
    _failure = null;
    _state = LoadingState.initial;
    if (!_disposed) notifyListeners();
  }

  PubgetUser? get profile => _profile;
  LoadingState get state => _state;
  Failure? get failure => _failure;
  bool get isProfileCompleted => _profile?.isProfileCompleted == true;
  bool get canEnterHome => _profile?.isProfileCompleted == true;

  Future<Result<PubgetUser?>> loadProfile(String userId) async {
    final generation = _sessionGeneration;
    _failure = null;
    _setState(LoadingState.loading);
    final result = await _repository.getUserProfile(userId);
    if (generation != _sessionGeneration ||
        (_boundUserId != null && _boundUserId != userId)) {
      return result;
    }
    result.fold(
      onSuccess: (profile) {
        _profile = profile;
        _setState(LoadingState.loaded);
      },
      onFailure: _setFailure,
    );
    return result;
  }

  Future<Result<PubgetUser>> saveProfile({
    required AuthUser authUser,
    String? username,
    String? displayName,
    String? avatarUrl,
    String? bio,
    int? age,
    bool clearAge = false,
    String? gender,
    bool clearGender = false,
    String? country,
    List<String> favoriteAnimes = const <String>[],
    List<String>? favoriteAnimeIds,
    required bool isProfileCompleted,
  }) async {
    final generation = _sessionGeneration;
    if (_boundUserId != null && _boundUserId != authUser.id) {
      const failure = ValidationError('The account changed. Please try again.');
      _setFailure(failure);
      return const FailureResult<PubgetUser>(failure);
    }
    final previousFavoriteIds = _profile?.favoriteAnimeIds ?? const <String>[];
    _failure = null;
    _setState(LoadingState.loading);
    final cleanUsername = _clean(username) ?? _profile?.username;
    final cleanDisplayName =
        _clean(displayName) ?? _clean(authUser.displayName) ?? _profile?.displayName;
    final cleanAvatarUrl =
        _clean(avatarUrl) ?? _profile?.avatarUrl ?? _clean(authUser.avatarUrl);
    if (isProfileCompleted &&
        (cleanUsername == null ||
            cleanDisplayName == null ||
            cleanAvatarUrl == null)) {
      const failure = ValidationError(
        'A username, display name, and profile photo are required.',
      );
      _setFailure(failure);
      return const FailureResult<PubgetUser>(failure);
    }
    final profile = PubgetUser(
      id: authUser.id,
      email: authUser.email,
      username: cleanUsername,
      displayName: cleanDisplayName,
      avatarUrl: cleanAvatarUrl,
      coverUrl: _profile?.coverUrl,
      bio: bio == null ? _profile?.bio : _clean(bio),
      age: clearAge ? null : (age ?? _profile?.age),
      gender: clearGender ? null : (gender == null ? _profile?.gender : _clean(gender)),
      country: country == null ? _profile?.country : _clean(country),
      favoriteQuote: _profile?.favoriteQuote,
      animeTwin: _profile?.animeTwin,
      socialLinks: _profile?.socialLinks ?? const [],
      favoriteAnimes: List<String>.unmodifiable(favoriteAnimes),
      favoriteAnimeIds: List<String>.unmodifiable(
        favoriteAnimeIds ?? _profile?.favoriteAnimeIds ?? const <String>[],
      ),
      profileVisibility: _profile?.profileVisibility ?? 'public',
      activityVisibility: _profile?.activityVisibility ?? 'public',
      whoCanMessageMe: _profile?.whoCanMessageMe ?? 'related',
      sectionPrivacy: _profile?.sectionPrivacy ?? ProfileSectionPrivacy.public,
      totalRespect: _profile?.totalRespect ?? 0,
      fansCount: _profile?.fansCount ?? 0,
      language: _profile?.language,
      createdAt: _profile?.createdAt ?? DateTime.now(),
      isProfileCompleted: isProfileCompleted,
      hasSkippedOnboarding: false,
    );
    final result = _profile == null
        ? await _repository.createUserProfile(profile)
        : await _repository.updateUserProfile(profile);
    if (generation != _sessionGeneration ||
        (_boundUserId != null && _boundUserId != authUser.id)) {
      return const FailureResult<PubgetUser>(
        ValidationError('The account changed. Please try again.'),
      );
    }
    result.fold(
      onSuccess: (saved) {
        // Keep the last synchronized projection until the library transaction
        // sequence completes. A retry must still know which old IDs to remove.
        _profile = favoriteAnimeIds == null
            ? saved
            : saved.copyWith(favoriteAnimeIds: previousFavoriteIds);
        _setState(LoadingState.loaded);
      },
      onFailure: _setFailure,
    );
    if (!result.isSuccess || favoriteAnimeIds == null) return result;
    if (generation != _sessionGeneration ||
        (_boundUserId != null && _boundUserId != authUser.id)) {
      return const FailureResult<PubgetUser>(
        ValidationError('The account changed. Please try again.'),
      );
    }
    _setState(LoadingState.loading);

    final requestedIds = List<String>.unmodifiable(
      favoriteAnimeIds.map((id) => id.trim()).where((id) => id.isNotEmpty).toSet(),
    );
    final titlesById = <String, String>{};
    for (var index = 0;
        index < favoriteAnimeIds.length && index < favoriteAnimes.length;
        index += 1) {
      final id = favoriteAnimeIds[index].trim();
      final title = favoriteAnimes[index].trim();
      if (id.isNotEmpty && title.isNotEmpty) titlesById[id] = title;
    }
    final favoriteFailure = await _syncAnimeFavorites(
      favoriteIds: requestedIds,
      titles: titlesById,
    );
    if (generation != _sessionGeneration ||
        (_boundUserId != null && _boundUserId != authUser.id)) {
      return const FailureResult<PubgetUser>(
        ValidationError('The account changed. Please try again.'),
      );
    }
    if (favoriteFailure != null) {
      _setFailure(favoriteFailure);
      return FailureResult<PubgetUser>(favoriteFailure);
    }
    _profile = _profile?.copyWith(favoriteAnimeIds: requestedIds);
    _setState(LoadingState.loaded);
    return result;
  }

  Future<Failure?> _syncAnimeFavorites({
    required List<String> favoriteIds,
    required Map<String, String> titles,
  }) async {
    final library = _animeLibraryRepository;
    if (library == null) return null;
    final result = await library.syncFavorites(
      favoriteAnimeIds: favoriteIds,
      titles: titles,
    );
    return result.failureOrNull;
  }

  Future<Result<PubgetUser>> saveProfileWithAvatar({
    required AuthUser authUser,
    required Uint8List avatarBytes,
    required String contentType,
    String? username,
    String? displayName,
    String? bio,
    int? age,
    bool clearAge = false,
    String? gender,
    bool clearGender = false,
    String? country,
    List<String> favoriteAnimes = const <String>[],
    List<String>? favoriteAnimeIds,
    required bool isProfileCompleted,
  }) async {
    _failure = null;
    _setState(LoadingState.loading);
    final avatarResult = await _repository.uploadAvatar(
      userId: authUser.id,
      bytes: avatarBytes,
      contentType: contentType,
    );
    return avatarResult.fold(
      onSuccess: (avatarUrl) => saveProfile(
        authUser: authUser,
        username: username,
        displayName: displayName,
        avatarUrl: avatarUrl,
        bio: bio,
        age: age,
        clearAge: clearAge,
        gender: gender,
        clearGender: clearGender,
        country: country,
        favoriteAnimes: favoriteAnimes,
        favoriteAnimeIds: favoriteAnimeIds,
        isProfileCompleted: isProfileCompleted,
      ),
      onFailure: (failure) {
        _setFailure(failure);
        return FailureResult<PubgetUser>(failure);
      },
    );
  }


  void clearFailure() {
    if (_failure == null) return;
    _failure = null;
    notifyListeners();
  }

  /// Instant server-side availability check (spec §3.2). Read-only, so it does
  /// not flip the onboarding loading state.
  Future<Result<UsernameStatus>> checkUsernameAvailable(String username) =>
      _repository.checkUsernameAvailable(username);

  /// Server-side claim before the direct profile write. Idempotent for the
  /// same owner. Failure means the username was taken between check and save.
  Future<Result<String>> reserveUsername(String username) =>
      _repository.reserveUsername(username);

  /// Mirrors the chosen language to the server (spec §1.4).
  Future<Result<void>> updateLanguage(String language) =>
      _repository.updateLanguage(language);

  void clearSession() {
    _sessionGeneration += 1;
    _boundUserId = null;
    _profile = null;
    _failure = null;
    _state = LoadingState.initial;
    if (!_disposed) notifyListeners();
  }

  void bindUser(String? userId) {
    if (_boundUserId == userId) return;
    final previous = _boundUserId;
    _boundUserId = userId;
    if (userId == null || (previous != null && previous != userId)) {
      clearSession();
    }
  }

  void _setFailure(Failure failure) {
    if (_disposed) return;
    _failure = failure;
    _state = failure is NetworkError
        ? LoadingState.offline
        : LoadingState.error;
    notifyListeners();
  }

  void _setState(LoadingState state) {
    if (_disposed) return;
    _state = state;
    notifyListeners();
  }

  static String? _clean(String? value) {
    final clean = value?.trim();
    return clean == null || clean.isEmpty ? null : clean;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
