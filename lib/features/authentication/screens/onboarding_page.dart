import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../../app/app_router.dart';
import '../../../core/errors/failure.dart';
import '../../../core/errors/result.dart';
import '../../../core/l10n/app_strings.dart';
import '../../../core/loading/loading_state.dart';
import '../../../core/network/network_service.dart';
import '../../../core/theme/app_colors.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/widgets/pubget_design_system.dart';
import '../../anime/models/anime_models.dart';
import '../../anime/providers/anime_library_provider.dart';
import '../../anime/repositories/anime_repository.dart';
import '../../anime/widgets/anime_widgets.dart';
import '../auth_validators.dart';
import '../models/username_status.dart';
import '../providers/auth_provider.dart';
import '../providers/onboarding_provider.dart';
import 'auth_page_shell.dart';

class OnboardingPage extends StatefulWidget {
  const OnboardingPage({super.key});

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage> {
  static const _usernameDebounce = Duration(milliseconds: 250);

  final _username = TextEditingController();
  final _displayName = TextEditingController();
  final _bio = TextEditingController();
  final _country = TextEditingController();
  final _age = TextEditingController();
  final _animeQuery = TextEditingController();
  final _favoriteAnimeIds = <String>{};
  final _favoriteAnimeTitles = <String, String>{};
  List<Anime> _animeResults = const <Anime>[];
  String? _animeSearchError;
  String? _gender;
  var _searchingAnime = false;
  Uint8List? _avatarBytes;
  String _avatarContentType = 'image/png';
  String? _usernameError;
  String? _displayNameError;
  String? _avatarError;
  UsernameStatus? _availability;
  Timer? _availabilityTimer;
  var _checking = false;
  var _step = 0;
  var _seededIdentity = false;

  static const _totalSteps = 3;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final onboarding = context.watch<OnboardingProvider>();
    final authUser = context.watch<AuthProvider>().currentUser;
    if (_seededIdentity ||
        onboarding.state != LoadingState.loaded ||
        authUser == null) {
      return;
    }
    final profile = onboarding.profile;
    _username.text = profile?.username ?? '';
    _displayName.text = profile?.displayName ?? authUser.displayName ?? '';
    _bio.text = profile?.bio ?? '';
    _country.text = profile?.country ?? '';
    _age.text = profile?.age?.toString() ?? '';
    _gender = profile?.gender;
    final favoriteIds = profile?.favoriteAnimeIds ?? const <String>[];
    final favoriteTitles = profile?.favoriteAnimes ?? const <String>[];
    _favoriteAnimeIds.addAll(favoriteIds);
    for (var index = 0; index < favoriteIds.length; index++) {
      _favoriteAnimeTitles[favoriteIds[index]] =
          index < favoriteTitles.length ? favoriteTitles[index] : favoriteIds[index];
    }
    _seededIdentity = true;
  }

  @override
  void dispose() {
    _availabilityTimer?.cancel();
    _username.dispose();
    _displayName.dispose();
    _bio.dispose();
    _country.dispose();
    _age.dispose();
    _animeQuery.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final copy = AppStrings.of(context);
    final auth = context.watch<AuthProvider>();
    final onboarding = context.watch<OnboardingProvider>();
    final network = context.watch<NetworkService>();
    final loading = onboarding.state == LoadingState.loading;
    final user = auth.currentUser;
    final offline = network.isOffline;
    final avatarUrl =
        _avatarBytes == null
        ? (onboarding.profile?.avatarUrl ?? user?.avatarUrl)
        : null;
    return AuthPageShell(
      title: switch (_step) {
        0 => copy.onboardingTitleIdentity,
        1 => copy.onboardingTitleAbout,
        _ => copy.onboardingTitleInterests,
      },
      subtitle: switch (_step) {
        0 => copy.onboardingSubtitleIdentity,
        1 => copy.onboardingSubtitleAbout,
        _ => copy.onboardingSubtitleInterests,
      },
      compactBrand: true,
      trailing: _step == 0
          ? null
          : PubgetTextButton(
              key: const Key('onboarding-skip-step'),
              onPressed: loading ? null : _skipStepOrFinish,
              semanticLabel: copy.onboardingSkipStep,
              child: Text(copy.onboardingSkipStep),
            ),
      primaryAction: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_step < _totalSteps - 1)
            PubgetPrimaryButton(
              key: const Key('onboarding-continue'),
              onPressed: loading ? null : _continue,
              semanticLabel: copy.onboardingContinueSemantic,
              child: Text(copy.onboardingContinue),
            )
          else
            PubgetPrimaryButton(
              key: const Key('onboarding-save'),
              onPressed: offline || loading ? null : () => _finish(completed: true),
              semanticLabel: copy.onboardingSaveAndEnter,
              loading: loading,
              child: Text(copy.onboardingEnterPubget),
            ),
          if (_step > 0)
            PubgetTextButton(
              onPressed: loading ? null : () => setState(() => _step -= 1),
              semanticLabel: copy.onboardingBackSemantic,
              child: Text(copy.onboardingBack),
            ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          _OnboardingProgress(
            step: _step,
            total: _totalSteps,
            label: '${copy.onboardingStepOfLabel} ${_step + 1} '
                '${copy.onboardingOfLabel} $_totalSteps',
          ),
          const SizedBox(height: AppSpacing.md),
          if (offline)
            PubgetInlineBanner(
              title: copy.onboardingOfflineTitle,
              message: copy.onboardingOfflineMessage,
              icon: Icons.cloud_off_outlined,
            )
          else if (onboarding.failure != null)
            PubgetInlineBanner.error(
              title: copy.onboardingSaveFailedTitle,
              message: onboarding.failure!.message,
            ),
          if (offline || onboarding.failure != null)
            const SizedBox(height: AppSpacing.md),
          if (_step == 0)
            _IdentityStep(
              copy: copy,
              username: _username,
              displayName: _displayName,
              usernameError: _usernameError,
              displayNameError: _displayNameError,
              avatarError: _avatarError,
              checking: _checking,
              availability: _availability,
              availabilityIcon: _availabilityIcon,
              loading: loading,
              avatarBytes: _avatarBytes,
              avatarUrl: avatarUrl,
              onPickAvatar: _pickAvatar,
              onUsernameChanged: _onUsernameChanged,
              onDisplayNameChanged: _onDisplayNameChanged,
            )
          else if (_step == 1)
            _AboutStep(
              copy: copy,
              bio: _bio,
              country: _country,
              age: _age,
              gender: _gender,
              loading: loading,
              onGenderChanged: (value) => setState(() => _gender = value),
              onSkipBio: () {
                _bio.clear();
                setState(() => _step = 2);
              },
              onSkipCountry: () {
                _country.clear();
                setState(() {});
              },
              onSkipAge: () {
                _age.clear();
                setState(() {});
              },
            )
          else
            _FavoriteAnimeStep(
              copy: copy,
              query: _animeQuery,
              results: _animeResults,
              selectedIds: _favoriteAnimeIds,
              selectedTitles: _favoriteAnimeTitles,
              loading: loading,
              searching: _searchingAnime,
              error: _animeSearchError,
              onSearch: _searchFavoriteAnime,
              onToggle: _toggleFavoriteAnime,
              onSkipInterests: () {
                setState(() {
                  _favoriteAnimeIds.clear();
                  _favoriteAnimeTitles.clear();
                });
              },
            ),
        ],
      ),
    );
  }

  Future<void> _searchFavoriteAnime() async {
    final query = _animeQuery.text.trim();
    if (query.isEmpty || _searchingAnime) {
      return;
    }
    setState(() {
      _searchingAnime = true;
      _animeSearchError = null;
      _animeResults = const <Anime>[];
    });
    final result = await context.read<AnimeRepository>().searchAnime(
      query,
      limit: 12,
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _searchingAnime = false;
      result.fold(
        onSuccess: (page) {
          _animeResults = page.items;
          _animeSearchError = null;
        },
        onFailure: (failure) {
          _animeSearchError = failure.message;
          _animeResults = const <Anime>[];
        },
      );
    });
  }

  void _toggleFavoriteAnime(Anime anime, bool selected) {
    setState(() {
      if (selected) {
        _favoriteAnimeIds.add(anime.id);
        _favoriteAnimeTitles[anime.id] = anime.title;
      } else {
        _favoriteAnimeIds.remove(anime.id);
        _favoriteAnimeTitles.remove(anime.id);
      }
    });
  }

  bool get _isOnline => !context.read<NetworkService>().isOffline;

  _OnboardingAvailabilityIcon _availabilityIcon(AppStrings copy) {
    if (_checking) {
      return const _OnboardingAvailabilityIcon.checking();
    }
    final status = _availability;
    if (status == null || status.available) {
      return const _OnboardingAvailabilityIcon.available();
    }
    return const _OnboardingAvailabilityIcon.taken();
  }

  void _onUsernameChanged(String value) {
    _availabilityTimer?.cancel();
    final trimmed = value.trim();
    setState(() {
      _usernameError = null;
      _availability = null;
      _checking = false;
    });
    if (trimmed.isEmpty) return;
    if (AuthValidators.username(trimmed) != null) return;
    if (!_isOnline) return;
    setState(() => _checking = true);
    _availabilityTimer = Timer(_usernameDebounce, () {
      if (mounted) _runAvailabilityCheck(trimmed);
    });
  }

  Future<void> _runAvailabilityCheck(String username) async {
    final result = await context
        .read<OnboardingProvider>()
        .checkUsernameAvailable(username);
    if (!mounted) return;
    if (result is FailureResult) {
      setState(() {
        _checking = false;
        _availability = null;
      });
      return;
    }
    if (_username.text.trim() != username) return;
    setState(() {
      _checking = false;
      _availability = result.valueOrNull;
    });
  }

  Future<UsernameStatus?> _checkNow(String username) async {
    final result = await context
        .read<OnboardingProvider>()
        .checkUsernameAvailable(username);
    return result is FailureResult ? null : result.valueOrNull;
  }

  void _onDisplayNameChanged() {
    if (_displayNameError != null) {
      setState(() => _displayNameError = null);
    }
  }

  Future<void> _continue() async {
    final copy = AppStrings.of(context);
    if (_step == 0) {
      final username = _username.text.trim();
      final usernameError = username.isEmpty
          ? copy.usernameRequired
          : AuthValidators.username(username);
      final avatarMissing = _avatarBytes == null &&
          (context.read<OnboardingProvider>().profile?.avatarUrl?.isEmpty ??
              true) &&
          (context.read<AuthProvider>().currentUser?.avatarUrl?.isEmpty ?? true);
      final displayNameMissing = _displayName.text.trim().isEmpty;
      setState(() {
        _usernameError = usernameError;
        _avatarError = avatarMissing ? copy.onboardingPhotoRequired : null;
        _displayNameError = displayNameMissing
            ? copy.onboardingDisplayNameRequired
            : null;
      });
      if (usernameError != null || avatarMissing || displayNameMissing) return;
      if (_isOnline) {
        final status = await _checkNow(username);
        if (!mounted) return;
        if (status == null) {
          setState(() => _usernameError = copy.usernameCheckFailed);
          return;
        }
        if (!status.available) {
          setState(() {
            _usernameError = status.cause == UsernameStatusCause.taken
                ? copy.usernameTaken
                : copy.usernameInvalidCharacters;
          });
          return;
        }
      }
      setState(() => _step = 1);
      return;
    }
    setState(() => _step += 1);
  }

  Future<void> _pickAvatar() async {
    final cropped = await pickAndCropImage(
      context,
      aspect: ImageCropAspect.avatar,
    );
    if (cropped == null || !mounted) return;
    setState(() {
      _avatarBytes = cropped.bytes;
      _avatarContentType = cropped.contentType;
      _avatarError = null;
    });
  }

  void _skipStepOrFinish() {
    if (_step < _totalSteps - 1) {
      setState(() => _step += 1);
      return;
    }
    setState(() {
      _favoriteAnimeIds.clear();
      _favoriteAnimeTitles.clear();
    });
  }

  Future<void> _finish({required bool completed}) async {
    final copy = AppStrings.of(context);
    final authUser = context.read<AuthProvider>().currentUser;
    if (authUser == null) {
      await AppNavigation.go(context, '/login');
      return;
    }
    final username = _username.text.trim();
    final error = username.isEmpty
        ? copy.usernameRequired
        : AuthValidators.username(username);
    if (completed && error != null) {
      setState(() {
        _usernameError = error;
        _step = 0;
      });
      return;
    }
    final provider = context.read<OnboardingProvider>();
    if (!_isOnline) {
      PubgetSnackbars.showError(context, copy.onboardingOfflineMessage);
      return;
    }
    final ageText = _age.text.trim();
    final age = int.tryParse(ageText);
    if (ageText.isNotEmpty && (age == null || age < 13 || age > 120)) {
      PubgetSnackbars.showError(context, copy.onboardingAgeInvalid);
      return;
    }
    var canonicalUsername = username;
    if (completed && username.isNotEmpty) {
      // Claim the username server-side before the profile write. Persist only
      // the canonical reserved form so Firestore and the registry stay aligned.
      final reserve = await provider.reserveUsername(username);
      if (!mounted) return;
      if (reserve is FailureResult) {
        final reserveFailure = reserve.failureOrNull;
        if (reserveFailure is NetworkError) {
          setState(() => _usernameError = copy.usernameCheckFailed);
          return;
        }
        setState(() {
          _usernameError = copy.usernameTaken;
          _step = 0;
        });
        return;
      }
      canonicalUsername = reserve.valueOrNull ?? username.toLowerCase();
    }
    final country = _country.text.trim();
    final Result<Object> result = _avatarBytes == null
        ? await provider.saveProfile(
            authUser: authUser,
            username: canonicalUsername,
            displayName: _displayName.text,
            bio: _bio.text,
            age: age,
            clearAge: ageText.isEmpty,
            gender: _gender,
            clearGender: _gender == null,
            country: country,
            favoriteAnimes: _favoriteAnimeIds
                .map((id) => _favoriteAnimeTitles[id] ?? id)
                .toList(growable: false),
            favoriteAnimeIds: _favoriteAnimeIds.toList(growable: false),
            isProfileCompleted: completed,
          )
        : await provider.saveProfileWithAvatar(
            authUser: authUser,
            avatarBytes: _avatarBytes!,
            contentType: _avatarContentType,
            username: canonicalUsername,
            displayName: _displayName.text,
            bio: _bio.text,
            age: age,
            clearAge: ageText.isEmpty,
            gender: _gender,
            clearGender: _gender == null,
            country: country,
            favoriteAnimes: _favoriteAnimeIds
                .map((id) => _favoriteAnimeTitles[id] ?? id)
                .toList(growable: false),
            favoriteAnimeIds: _favoriteAnimeIds.toList(growable: false),
            isProfileCompleted: completed,
          );
    if (!mounted) return;
    if (result is Success) {
      await context.read<AnimeLibraryProvider?>()?.load();
      if (!mounted) return;
      await AppNavigation.go(context, '/home');
    }
  }

}

class _OnboardingAvailabilityIcon extends StatelessWidget {
  const _OnboardingAvailabilityIcon.available() : icon = null, checking = false;
  const _OnboardingAvailabilityIcon.taken() : icon = true, checking = false;
  const _OnboardingAvailabilityIcon.checking()
    : icon = null,
      checking = true;

  final bool? icon;
  final bool checking;

  @override
  Widget build(BuildContext context) {
    if (checking) {
      return const SizedBox(
        width: 16,
        height: 16,
        child: CircularProgressIndicator(strokeWidth: 2),
      );
    }
    final theme = Theme.of(context);
    return Icon(
      icon == true ? Icons.error_outline : Icons.check_circle_outline,
      size: 18,
      color: icon == true ? theme.colorScheme.error : theme.colorScheme.secondary,
    );
  }
}

class _OnboardingProgress extends StatelessWidget {
  const _OnboardingProgress({
    required this.step,
    required this.total,
    required this.label,
  });

  final int step;
  final int total;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          label,
          style: theme.textTheme.labelMedium?.copyWith(
            color: AppColors.royalPurpleDark,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        ClipRRect(
          borderRadius: BorderRadius.circular(AppRadius.pill),
          child: LinearProgressIndicator(
            value: (step + 1) / total,
            minHeight: 4,
            color: theme.colorScheme.secondary,
            backgroundColor: AppColors.royalPurple.withValues(alpha: 0.12),
          ),
        ),
      ],
    );
  }
}

class _IdentityStep extends StatelessWidget {
  const _IdentityStep({
    required this.copy,
    required this.username,
    required this.displayName,
    required this.usernameError,
    required this.displayNameError,
    required this.avatarError,
    required this.checking,
    required this.availability,
    required this.availabilityIcon,
    required this.loading,
    required this.avatarBytes,
    required this.avatarUrl,
    required this.onPickAvatar,
    required this.onUsernameChanged,
    required this.onDisplayNameChanged,
  });

  final AppStrings copy;
  final TextEditingController username;
  final TextEditingController displayName;
  final String? usernameError;
  final String? displayNameError;
  final String? avatarError;
  final bool checking;
  final UsernameStatus? availability;
  final Widget Function(AppStrings copy) availabilityIcon;
  final bool loading;
  final Uint8List? avatarBytes;
  final String? avatarUrl;
  final VoidCallback onPickAvatar;
  final ValueChanged<String> onUsernameChanged;
  final VoidCallback onDisplayNameChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      children: <Widget>[
        PubgetAvatar(
          image: avatarBytes == null ? null : MemoryImage(avatarBytes!),
          imageUrl: avatarBytes == null ? avatarUrl : null,
          name: displayName.text.isEmpty ? null : displayName.text,
          size: PubgetAvatarSize.large,
          onTap: loading ? null : onPickAvatar,
        ),
        const SizedBox(height: AppSpacing.sm),
        if (avatarBytes != null)
          PubgetBadge(
            label: copy.onboardingPhotoReady,
            icon: Icons.check_circle_outline,
            compact: true,
          ),
        if (avatarError != null) ...[
          const SizedBox(height: AppSpacing.sm),
          Text(
            avatarError!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ],
        const SizedBox(height: AppSpacing.sm),
        PubgetSecondaryButton(
          onPressed: loading ? null : onPickAvatar,
          semanticLabel: copy.onboardingChoosePhotoSemantic,
          leadingIcon: Icons.photo_library_outlined,
          child: Text(copy.onboardingChoosePhoto),
        ),
        const SizedBox(height: AppSpacing.lg),
        PubgetTextField(
          key: const Key('onboarding-username'),
          controller: username,
          label: copy.username,
          hint: copy.usernameHint,
          helperText: _helperText(),
          errorText: usernameError,
          suffixIcon: availabilityIcon(copy),
          enabled: !loading,
          textInputAction: TextInputAction.next,
          autocorrect: false,
          enableSuggestions: false,
          onChanged: onUsernameChanged,
        ),
        const SizedBox(height: AppSpacing.md),
        PubgetTextField(
          controller: displayName,
          key: const Key('onboarding-displayName'),
          label: copy.onboardingDisplayName,
          helperText: copy.onboardingDisplayNameHint,
          errorText: displayNameError,
          enabled: !loading,
          textInputAction: TextInputAction.next,
          onChanged: (_) => onDisplayNameChanged(),
        ),
      ],
    );
  }

  String? _helperText() {
    if (checking) return copy.usernameChecking;
    final status = availability;
    if (status != null && status.available) return copy.usernameAvailable;
    if (usernameError != null) return null;
    return copy.usernameHelp;
  }
}

class _AboutStep extends StatelessWidget {
  const _AboutStep({
    required this.copy,
    required this.bio,
    required this.country,
    required this.age,
    required this.gender,
    required this.loading,
    required this.onGenderChanged,
    required this.onSkipBio,
    required this.onSkipCountry,
    required this.onSkipAge,
  });

  final AppStrings copy;
  final TextEditingController bio;
  final TextEditingController country;
  final TextEditingController age;
  final String? gender;
  final bool loading;
  final ValueChanged<String?> onGenderChanged;
  final VoidCallback onSkipBio;
  final VoidCallback onSkipCountry;
  final VoidCallback onSkipAge;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        PubgetTextArea(
          controller: bio,
          label: copy.onboardingBio,
          hint: copy.onboardingBioHint,
          enabled: !loading,
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: PubgetTextButton(
            onPressed: loading ? null : onSkipBio,
            semanticLabel: copy.onboardingSkipBioSemantic,
            child: Text(copy.onboardingSkipBio),
          ),
        ),
        PubgetTextField(
          controller: country,
          label: copy.onboardingCountry,
          enabled: !loading,
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: PubgetTextButton(
            onPressed: loading ? null : onSkipCountry,
            semanticLabel: copy.onboardingSkipCountrySemantic,
            child: Text(copy.onboardingSkipCountry),
          ),
        ),
        PubgetTextField(
          controller: age,
          label: copy.onboardingAge,
          enabled: !loading,
          keyboardType: TextInputType.number,
        ),
        const SizedBox(height: AppSpacing.md),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: Text(
            copy.onboardingGender,
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
        const SizedBox(height: AppSpacing.sm),
        Wrap(
          spacing: AppSpacing.sm,
          runSpacing: AppSpacing.sm,
          children: <Widget>[
            PubgetSelectionChip(
              label: copy.genderFemale,
              selected: gender == 'female',
              onSelected: loading
                  ? null
                  : (selected) => onGenderChanged(selected ? 'female' : null),
            ),
            PubgetSelectionChip(
              label: copy.genderMale,
              selected: gender == 'male',
              onSelected: loading
                  ? null
                  : (selected) => onGenderChanged(selected ? 'male' : null),
            ),
            PubgetSelectionChip(
              label: copy.genderOther,
              selected: gender == 'other',
              onSelected: loading
                  ? null
                  : (selected) => onGenderChanged(selected ? 'other' : null),
            ),
            PubgetSelectionChip(
              label: copy.genderPreferNotToSay,
              selected: gender == 'prefer_not_to_say',
              onSelected: loading
                  ? null
                  : (selected) => onGenderChanged(
                      selected ? 'prefer_not_to_say' : null,
                    ),
            ),
          ],
        ),
        Align(
          alignment: AlignmentDirectional.centerEnd,
          child: PubgetTextButton(
            onPressed: loading ? null : onSkipAge,
            semanticLabel: copy.onboardingSkipAgeSemantic,
            child: Text(copy.onboardingSkipAge),
          ),
        ),
      ],
    );
  }
}

class _FavoriteAnimeStep extends StatelessWidget {
  const _FavoriteAnimeStep({
    required this.copy,
    required this.query,
    required this.results,
    required this.selectedIds,
    required this.selectedTitles,
    required this.loading,
    required this.searching,
    required this.error,
    required this.onSearch,
    required this.onToggle,
    required this.onSkipInterests,
  });

  final AppStrings copy;
  final TextEditingController query;
  final List<Anime> results;
  final Set<String> selectedIds;
  final Map<String, String> selectedTitles;
  final bool loading;
  final bool searching;
  final String? error;
  final VoidCallback onSearch;
  final void Function(Anime anime, bool selected) onToggle;
  final VoidCallback onSkipInterests;

  @override
  Widget build(BuildContext context) {
    final busy = loading || searching;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: <Widget>[
        Text(
          copy.onboardingInterestsTitle,
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: AppSpacing.xs),
        Text(
          copy.onboardingFavoriteAnimeHint,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: AppSpacing.md),
        PubgetTextField(
          controller: query,
          label: copy.onboardingSearchAnime,
          enabled: !busy,
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => onSearch(),
        ),
        const SizedBox(height: AppSpacing.sm),
        PubgetPrimaryButton(
          onPressed: busy ? null : onSearch,
          loading: searching,
          semanticLabel: copy.onboardingSearchAnime,
          child: Text(copy.onboardingSearchAnime),
        ),
        if (selectedIds.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          Text(
            copy.onboardingSelectedAnime,
            style: Theme.of(context).textTheme.labelLarge,
          ),
          const SizedBox(height: AppSpacing.xs),
          Wrap(
            spacing: AppSpacing.xs,
            runSpacing: AppSpacing.xs,
            children: selectedIds
                .map(
                  (id) => InputChip(
                    label: Text(selectedTitles[id] ?? id),
                    onDeleted: busy ? null : () => onToggle(
                      Anime(id: id, title: selectedTitles[id] ?? id),
                      false,
                    ),
                  ),
                )
                .toList(growable: false),
          ),
        ],
        if (error != null) ...[
          const SizedBox(height: AppSpacing.md),
          PubgetInlineBanner.error(
            title: copy.pubgetCouldNotStart,
            message: error!,
          ),
        ],
        if (searching) ...[
          const SizedBox(height: AppSpacing.md),
          const PubgetPageLoading(),
        ] else if (query.text.trim().isNotEmpty && results.isEmpty && error == null) ...[
          const SizedBox(height: AppSpacing.md),
          Text(copy.onboardingNoAnimeFound),
        ] else if (results.isNotEmpty) ...[
          const SizedBox(height: AppSpacing.md),
          ...results.map((anime) {
            final selected = selectedIds.contains(anime.id);
            return ListTile(
              key: ValueKey<String>('onboarding-anime-${anime.id}'),
              contentPadding: EdgeInsets.zero,
              leading: SizedBox(
                width: 44,
                height: 60,
                child: AnimePoster(images: anime.images, memCacheWidth: 88),
              ),
              title: Text(anime.title, maxLines: 2, overflow: TextOverflow.ellipsis),
              subtitle: anime.subtitle.isEmpty ? null : Text(anime.subtitle),
              trailing: IconButton(
                tooltip: selected ? copy.close : copy.onboardingSearchAnime,
                onPressed: busy ? null : () => onToggle(anime, !selected),
                icon: Icon(
                  selected ? Icons.check_circle : Icons.add_circle_outline,
                  color: selected ? Theme.of(context).colorScheme.primary : null,
                ),
              ),
            );
          }),
        ],
        const SizedBox(height: AppSpacing.md),
        PubgetTextButton(
          onPressed: busy ? null : onSkipInterests,
          semanticLabel: copy.onboardingSkipInterestsSemantic,
          child: Text(copy.onboardingSkipInterests),
        ),
      ],
    );
  }
}
