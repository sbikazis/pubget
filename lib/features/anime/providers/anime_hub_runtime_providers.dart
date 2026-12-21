import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:provider/provider.dart';
import 'package:provider/single_child_widget.dart';

import '../../../core/analytics/analytics.dart';
import '../../authentication/providers/auth_provider.dart';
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
      final recommendations = AnimeRecommendationProvider(
        social: context.read<AnimeHubSocialProvider>(),
        repository: context.read<AnimeRepository>(),
        userId: context.read<AuthProvider>().currentUser?.id ?? '',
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
