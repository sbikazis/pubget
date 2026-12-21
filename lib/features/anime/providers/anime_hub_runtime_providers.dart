import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../../../core/analytics/analytics.dart';
import '../../../core/errors/result.dart';
import '../../authentication/providers/auth_provider.dart';
import '../../authentication/providers/onboarding_provider.dart';
import '../../events/models/event_models.dart';
import '../../events/repositories/event_repository.dart';
import '../../groups/models/group_models.dart';
import '../../groups/repositories/group_repository.dart';
import '../../kirari/data/kirari_repository.dart';
import '../repositories/anime_repository.dart';
import 'anime_hub_social_provider.dart';
import 'anime_providers.dart';

/// The runtime-only providers consumed by the Anime Hub landing surface.
///
/// Keeping these registrations together lets the production app and the hub
/// widget tests exercise the same dependency graph. In particular, the hub's
/// tabbed catalog owner must not be supplied only by test harnesses.
// Shared by the production MultiProvider and widget tests so a test cannot
// silently supply providers that the live /anime route is missing.
String recommendationsUserId(BuildContext context) =>
    context.read<AuthProvider>().currentUser?.id ?? '';

List<SingleChildWidget> animeHubRuntimeProviders() => <SingleChildWidget>[
  ChangeNotifierProvider<AnimeHubCatalogProvider>(
    create: (context) => AnimeHubCatalogProvider(
      repository: context.read<AnimeRepository>(),
      analytics: context.read<Analytics>(),
    ),
  ),
  ChangeNotifierProxyProvider<AuthProvider, AnimeRecommendationProvider>(
    create: (context) {
      final userId = context.read<AuthProvider>().currentUser?.id ?? '';
      final onboarding = context.read<OnboardingProvider>();
      final kirari = context.read<KirariRepository?>();
      final groups = context.read<GroupRepository?>();
      final events = context.read<EventRepository?>();
      final recommendations = AnimeRecommendationProvider(
        social: context.read<AnimeHubSocialProvider>(),
        repository: context.read<AnimeRepository>(),
        userId: userId,
        loadSignals: (id) => _loadRecommendationSignals(
          userId: id,
          onboarding: onboarding,
          kirari: kirari,
          groups: groups,
          events: events,
        ),
      );
      if (recommendationsUserId(context).isNotEmpty) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          unawaited(recommendations.load());
        });
      }
      return recommendations;
    },
    update: (_, auth, recommendations) {
      recommendations!.bindUser(auth.currentUser?.id ?? '');
      return recommendations;
    },
  ),
];

Future<AnimeRecommendationSignals> _loadRecommendationSignals({
  required String userId,
  required OnboardingProvider onboarding,
  required KirariRepository? kirari,
  required GroupRepository? groups,
  required EventRepository? events,
}) async {
  if (onboarding.profile?.id != userId) {
    try {
      await onboarding.loadProfile(userId);
    } on Object {
      // The profile signal is optional; other account-scoped signals may load.
    }
  }
  final profileFavorites =
      onboarding.profile?.id == userId
          ? onboarding.profile?.favoriteAnimeIds ?? const <String>[]
          : const <String>[];

  final results = await Future.wait<Object?>([
    _safeRecommendationRead<List<KirariReel>>(
      () async => kirari == null
          ? null
          : (await kirari.getSavedReels(limit: 30)).items,
    ),
    _safeRecommendationRead<List<KirariReel>>(
      () async => kirari == null
          ? null
          : (await kirari.getFeed(type: 'forYou', limit: 30)).items
              .where((reel) => reel.viewerLiked || reel.viewerSaved)
              .toList(growable: false),
    ),
    _safeRecommendationRead<List<Group>>(
      () async => groups == null
          ? null
          : (await groups.listJoinedGroups(userId)).valueOrNull,
    ),
    _safeRecommendationRead<List<PubgetEvent>>(
      () async => events == null
          ? null
          : (await events.getMyEvents(userId: userId, limit: 30)).valueOrNull,
    ),
  ]);

  final savedReels = results[0] as List<KirariReel>? ?? const <KirariReel>[];
  final interactedReels = results[1] as List<KirariReel>? ?? const <KirariReel>[];
  final reels = <KirariReel>{...savedReels, ...interactedReels}.toList();
  final joinedGroups = results[2] as List<Group>? ?? const <Group>[];
  final myEvents = results[3] as List<PubgetEvent>? ?? const <PubgetEvent>[];

  final groupAnimeIds = <String>{
    for (final group in joinedGroups)
      if (group.animeId != null && group.animeId!.trim().isNotEmpty)
        group.animeId!.trim(),
  };
  final groupAnimeById = <String, String>{
    for (final group in joinedGroups)
      if (group.animeId != null && group.animeId!.trim().isNotEmpty)
        group.id: group.animeId!.trim(),
  };

  final eventAnimeIds = <String>{};
  for (final event in myEvents) {
    final linkedAnimeId = event.configuration.anime?.animeId.trim() ?? '';
    if (linkedAnimeId.isNotEmpty) eventAnimeIds.add(linkedAnimeId);
    for (final option in event.configuration.options) {
      if (option.animeId.trim().isNotEmpty) {
        eventAnimeIds.add(option.animeId.trim());
      }
    }
    for (final question in event.configuration.questions) {
      for (final option in question.options) {
        if (option.animeId.trim().isNotEmpty) {
          eventAnimeIds.add(option.animeId.trim());
        }
      }
    }
    final eventGroupIds = <String>{
      ...event.groupIds,
      if (event.groupId != null && event.groupId!.isNotEmpty) event.groupId!,
    };
    for (final groupId in eventGroupIds) {
      final animeId = groupAnimeById[groupId];
      if (animeId != null) eventAnimeIds.add(animeId);
    }
  }

  final kirariAnimeIds = <String>{
    for (final reel in reels)
      ...reel.animeIds.where((id) => id.trim().isNotEmpty).map((id) => id.trim()),
  };

  return AnimeRecommendationSignals(
    profileFavoriteAnimeIds: profileFavorites,
    kirariAnimeIds: kirariAnimeIds.toList(growable: false),
    groupAnimeIds: groupAnimeIds.toList(growable: false),
    eventAnimeIds: eventAnimeIds.toList(growable: false),
  );
}

Future<T?> _safeRecommendationRead<T>(Future<T?> Function() read) async {
  try {
    return await read();
  } on Object {
    // A failed optional signal source must not erase other account signals.
    return null;
  }
}
