import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart' as firebase_auth;
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:provider/provider.dart' as provider;

import '../core/api/core_read_worker_client.dart';
import '../core/app/app_version_gate.dart';
import '../core/network/connectivity_events.dart';
import '../core/network/network_service.dart';
import '../core/theme/app_theme.dart';
import '../features/authentication/auth_route_guard.dart';
import '../features/authentication/providers/auth_draft_store.dart';
import '../features/authentication/providers/auth_provider.dart';
import '../features/authentication/providers/onboarding_provider.dart';
import '../features/authentication/repositories/auth_repository.dart';
import '../features/authentication/repositories/firebase_auth_repository.dart';
import '../features/authentication/repositories/firebase_user_repository.dart';
import '../features/authentication/repositories/unavailable_repositories.dart';
import '../features/authentication/repositories/user_repository.dart';
import '../features/authentication/screens/forgot_password_page.dart';
import '../features/authentication/screens/login_page.dart';
import '../features/authentication/screens/onboarding_page.dart';
import '../features/authentication/screens/register_page.dart';
import '../features/authentication/screens/splash_page.dart';
import '../features/authentication/screens/terms_page.dart';
import '../features/authentication/screens/verify_email_page.dart';
import '../features/groups/models/group_models.dart';
import '../features/groups/data/group_image_uploader.dart';
import '../features/groups/providers/group_members_provider.dart';
import '../features/groups/providers/chat_provider.dart';
import '../features/groups/services/conversation_realtime_state.dart';
import '../features/groups/providers/group_provider.dart';
import '../features/groups/providers/roleplay_provider.dart';
import '../features/groups/repositories/firebase_group_repositories.dart';
import '../features/groups/repositories/chat_repository.dart';
import '../features/groups/repositories/firebase_chat_repository.dart';
import '../features/groups/repositories/group_members_repository.dart';
import '../features/groups/repositories/group_repository.dart';
import '../features/groups/repositories/group_catalog_repository.dart';
import '../features/groups/repositories/roleplay_repository.dart';
import '../features/groups/repositories/unavailable_group_repositories.dart';
import '../features/groups/repositories/unavailable_chat_repository.dart';
import '../features/groups/presentation/pages/create_group_wizard/create_group_wizard_page.dart';
import '../features/groups/screens/group_chat_page.dart';
import '../features/groups/screens/group_details_page.dart';
import '../features/groups/screens/group_invite_page.dart';
import '../features/groups/screens/group_bans_page.dart';
import '../features/groups/screens/group_members_page.dart';
import '../features/groups/screens/group_media_page.dart';
import '../features/groups/screens/group_settings_page.dart';
import '../features/groups/screens/join_requests_page.dart';
import '../features/groups/screens/roleplay_character_page.dart';
import '../features/edits/providers/edits_provider.dart';
import '../features/edits/providers/edit_upload_manager.dart';
import '../features/edits/repositories/edits_repository.dart';
import '../features/edits/repositories/firebase_edits_repository.dart';
import '../features/edits/repositories/unavailable_edits_repository.dart';
import '../features/edits/screens/edit_feed_page.dart';
import '../features/kirari/data/kirari_repository.dart';
import '../features/kirari/screens/kirari_analytics_page.dart';
import '../features/kirari/screens/kirari_upload_page.dart';
import '../features/kirari/providers/kirari_upload_manager.dart';
import '../features/notifications/widgets/notification_deep_link_binder.dart';
import '../features/edits/l10n/edit_copy.dart';
import '../features/edits/widgets/global_edit_upload_bar.dart';
import '../features/anime/data/anime_http_client.dart';
import '../features/anime/models/anime_models.dart';
import '../features/anime/providers/anime_providers.dart';
import '../features/anime/providers/anime_hub_runtime_providers.dart';
import '../features/anime/repositories/anime_repository.dart';
import '../features/anime/repositories/anilist_anime_repository.dart';
import '../features/anime/repositories/cached_anime_repository.dart';
import '../features/anime/repositories/firestore_cached_anime_repository.dart';
import '../features/anime/repositories/jikan_anime_repository.dart';
import '../features/anime/repositories/provider_chain_anime_repository.dart';
import '../features/anime/screens/anime_browse_page.dart';
import '../features/anime/screens/anime_cast_page.dart';
import '../features/anime/screens/anime_character_page.dart';
import '../features/anime/screens/anime_details_page.dart';
import '../features/anime/screens/anime_favorite_characters_page.dart';
import '../features/anime/screens/anime_hub_page.dart';
import '../features/anime/screens/anime_search_page.dart';
import '../features/anime/screens/anime_library_page.dart';
import '../features/anime/screens/anime_my_page.dart';
import '../features/anime/screens/anime_popular_characters_page.dart';
import '../features/anime/screens/anime_ratings_page.dart';
import '../features/anime/providers/anime_hub_social_provider.dart';
import '../features/anime/providers/anime_library_provider.dart';
import '../features/anime/repositories/anime_hub_social_repository.dart';
import '../features/anime/repositories/anime_library_repository.dart';
import '../features/anime/repositories/firebase_anime_hub_social_repository.dart';
import '../features/anime/repositories/firebase_anime_library_repository.dart';
import '../features/anime/repositories/unavailable_anime_hub_social_repository.dart';
import '../features/anime/repositories/unavailable_anime_library_repository.dart';
import '../features/events/providers/event_providers.dart';
import '../features/events/repositories/event_repository.dart';
import '../features/events/repositories/firebase_event_repository.dart';
import '../features/events/repositories/unavailable_event_repository.dart';
import '../features/events/screens/event_builder_page.dart';
import '../features/events/screens/create_event_entry_page.dart';
import '../features/events/screens/event_details_screen.dart';
import '../features/events/screens/event_list_screen.dart';
import '../features/achievements/providers/achievement_provider.dart';
import '../features/achievements/repositories/achievement_repository.dart';
import '../features/achievements/repositories/firebase_achievement_repository.dart';
import '../features/achievements/repositories/unavailable_achievement_repository.dart';
import '../features/achievements/screens/achievements_page.dart';
import '../features/games/providers/game_providers.dart';
import '../features/games/repositories/firebase_game_repository.dart';
import '../features/games/repositories/game_repository.dart';
import '../features/games/repositories/unavailable_game_repository.dart';
import '../features/games/screens/game_create_page.dart';
import '../features/games/screens/game_details_screen.dart';
import '../features/games/screens/game_list_screen.dart';
import '../features/mafia/providers/mafia_provider.dart';
import '../features/mafia/repositories/firebase_mafia_repository.dart';
import '../features/mafia/repositories/mafia_repository.dart';
import '../features/mafia/repositories/unavailable_mafia_repository.dart';
import '../features/mafia/screens/mafia_game_screen.dart';
import '../features/fan_works/providers/fan_work_providers.dart';
import '../features/fan_works/repositories/fan_work_repository.dart';
import '../features/fan_works/repositories/firebase_fan_work_repository.dart';
import '../features/fan_works/repositories/unavailable_fan_work_repository.dart';
import '../features/fan_works/screens/fan_work_screens.dart';
import '../features/fan_works/screens/fan_work_reader_page.dart';
import '../features/economy/providers/economy_provider.dart';
import '../features/economy/repositories/economy_repository.dart';
import '../features/economy/repositories/firebase_economy_repository.dart';
import '../features/economy/repositories/unavailable_economy_repository.dart';
import '../features/economy/screens/economy_screens.dart';
import '../core/analytics/analytics.dart';
import '../core/analytics/logging_analytics.dart';
import '../core/links/pubget_links.dart';
import '../features/home/providers/home_provider.dart';
import '../features/home/repositories/firebase_home_repository.dart';
import '../features/home/repositories/home_repository.dart';
import '../features/home/repositories/unavailable_home_repository.dart';
import '../features/search/search_provider.dart';
import '../features/search/screens/search_page.dart';
import '../features/settings/settings_provider.dart';
import '../features/settings/settings_repository.dart';
import '../features/settings/shared_preferences_settings_store.dart';
import '../features/settings/screens/guide_page.dart';
import '../features/settings/screens/settings_page.dart';
import '../features/notifications/providers/notification_provider.dart';
import '../features/notifications/providers/unread_engine.dart';
import '../features/notifications/repositories/firebase_notification_repository.dart';
import '../features/notifications/repositories/notification_repository.dart';
import '../features/notifications/repositories/unavailable_notification_repository.dart';
import '../features/notifications/screens/notification_inbox_page.dart';
import '../features/private_chat/providers/private_chat_list_provider.dart';
import '../features/private_chat/providers/private_chat_provider.dart';
import '../features/private_chat/repositories/firebase_private_chat_repository.dart';
import '../features/private_chat/repositories/private_chat_repository.dart';
import '../features/private_chat/repositories/unavailable_private_chat_repository.dart';
import '../features/private_chat/screens/private_chat_screen.dart';
import '../features/social/providers/profile_provider.dart';
import '../features/social/providers/social_provider.dart';
import '../features/social/repositories/firebase_profile_repository.dart';
import '../features/social/repositories/firebase_social_repository.dart';
import '../features/social/repositories/profile_repository.dart';
import '../features/social/repositories/social_repository.dart';
import '../features/social/repositories/unavailable_profile_repository.dart';
import '../features/social/repositories/unavailable_social_repository.dart';
import '../features/social/screens/edit_profile_page.dart';
import '../features/social/screens/friend_requests_page.dart';
import '../features/social/screens/profile_page.dart';
import 'app_route.dart';
import 'app_router.dart';
import 'entity_routes.dart';
import 'app_shell.dart';
import 'app_shell_scope.dart';
import 'design_system_showcase_page.dart';
import 'firebase_bootstrap.dart';
import 'unknown_link_page.dart';

class PubgetApp extends StatelessWidget {
  const PubgetApp({required this.firebaseState, super.key});

  final FirebaseInitializationState firebaseState;

  @override
  Widget build(BuildContext context) {
    final repositories = _createRepositories();
    // Contract §6: one notifier shared by the provider chain and the UI so a
    // fallback to AniList is visible instead of silently changing catalogs.
    final animeProviderStatus = ValueNotifier(AnimeProviderStatus.unavailable);

    return provider.MultiProvider(
      providers: [
        provider.ChangeNotifierProvider<NetworkService>(
          create: (_) => NetworkService(
            linkChanges: linkStateChanges(),
            initialLinkState: currentLinkState,
          )..start(),
        ),
        provider.Provider<AuthRepository>.value(value: repositories.$1),
        provider.Provider<UserRepository>.value(value: repositories.$2),
        provider.Provider<ProfileRepository>.value(value: repositories.$3),
        provider.Provider<SocialRepository>.value(value: repositories.$4),
        provider.Provider<GroupRepository>.value(value: repositories.$5),
        provider.Provider<GroupImageUploader>(
          create: (_) => firebaseState.isReady
              ? FirebaseGroupImageUploader()
              : UnavailableGroupImageUploader(
                  firebaseState.message ??
                      'Firebase is unavailable in this build.',
                ),
        ),
        provider.Provider<GroupMembersRepository>.value(value: repositories.$6),
        provider.Provider<RoleplayRepository>.value(value: repositories.$7),
        provider.Provider<ChatRepository>.value(value: repositories.$8),
        provider.Provider<NotificationRepository>.value(value: repositories.$9),
        provider.Provider<HomeRepository>.value(value: repositories.$10),
        provider.Provider<EditsRepository>.value(value: repositories.$11),
        provider.Provider<KirariRepository>(
          create: (_) => firebaseState.isReady
              ? FirebaseKirariRepository()
              : UnavailableKirariRepository(
                  firebaseState.message ??
                      'Firebase is unavailable in this build.',
                ),
        ),
        provider.ChangeNotifierProvider<KirariUploadManager>(
          create: (context) {
            final manager = KirariUploadManager(
              repository: context.read<KirariRepository>(),
              uidProvider: () => firebaseState.isReady
                  ? firebase_auth.FirebaseAuth.instance.currentUser?.uid ?? ''
                  : '',
              authChanges: firebaseState.isReady
                  ? () => firebase_auth.FirebaseAuth.instance
                      .authStateChanges().map((user) => user?.uid)
                  : null,
            );
            unawaited(manager.attachLifecycle());
            return manager;
          },
        ),
        provider.Provider<PrivateChatRepository>.value(value: repositories.$12),
        provider.Provider<EventRepository>.value(value: repositories.$13),
        provider.ChangeNotifierProvider<
          ValueNotifier<AnimeProviderStatus>
        >.value(value: animeProviderStatus),
        provider.Provider<AnimeRepository>(
          create: (context) {
            final network = context.read<NetworkService>();
            // Contract §3: Jikan primary, AniList fallback, in-memory TTL,
            // durable Firestore cache as the outermost tier.
            final chain = ProviderChainAnimeRepository(
              status: animeProviderStatus,
              providers: <AnimeRepository>[
                JikanAnimeRepository(
                  http: ResilientAnimeHttpClient(
                    inner: PackageAnimeHttpClient(),
                    // Jikan is primary. A short circuit cooldown prevents a
                    // burst of catalog requests from serially paying the full
                    // timeout during an outage before AniList fallback runs.
                    maxRetries: 0,
                    requestTimeout: const Duration(seconds: 6),
                    circuitCooldown: const Duration(seconds: 20),
                  ),
                ),
                AniListAnimeRepository(
                  http: ResilientAnimeHttpClient(
                    inner: PackageAnimeHttpClient(),
                    // The fallback also fails fast when both providers are
                    // unavailable, instead of serially retrying every request.
                    maxRetries: 0,
                    requestTimeout: const Duration(seconds: 6),
                    circuitCooldown: const Duration(seconds: 20),
                  ),
                ),
              ],
            );
            final base = CachedAnimeRepository(
              inner: chain,
              isOnline: () => network.isLikelyOnline,
            );
            if (!firebaseState.isReady) return base;
            return FirestoreCachedAnimeRepository(inner: base);
          },
        ),
        provider.Provider<GameRepository>.value(value: repositories.$14),
        provider.Provider<FanWorkRepository>.value(value: repositories.$15),
        provider.Provider<AnimeLibraryRepository>(
          create: (_) => firebaseState.isReady
              ? FirebaseAnimeLibraryRepository()
              : UnavailableAnimeLibraryRepository(
                  firebaseState.message ??
                      'Firebase is unavailable in this build.',
                ),
        ),
        provider.Provider<AnimeHubSocialRepository>(
          create: (_) => firebaseState.isReady
              ? FirebaseAnimeHubSocialRepository(
                  firestore: FirebaseFirestore.instance,
                )
              : UnavailableAnimeHubSocialRepository(
                  firebaseState.message ??
                      'Firebase is unavailable in this build.',
                ),
        ),
        provider.Provider<EconomyRepository>.value(value: repositories.$16),
        provider.Provider<MafiaRepository>.value(value: repositories.$17),
        provider.Provider<AchievementRepository>.value(value: repositories.$18),
        provider.Provider<Analytics>.value(value: const LoggingAnalytics()),
        provider.ChangeNotifierProvider<AuthDraftStore>(
          create: (_) => AuthDraftStore(),
        ),
        provider.ChangeNotifierProvider<AuthProvider>(
          create: (context) => AuthProvider(
            repository: context.read<AuthRepository>(),
            beforeSignOut: () async {
              final result = await context
                  .read<NotificationRepository>()
                  .unregisterDeviceToken();
              if (!result.isSuccess) {
                debugPrint(
                  'FCM token cleanup before sign-out failed: '
                  '${result.failureOrNull?.message ?? 'unknown error'}',
                );
              }
            },
          ),
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, OnboardingProvider>(
          create: (context) => OnboardingProvider(
            repository: context.read<UserRepository>(),
            animeLibraryRepository: context.read<AnimeLibraryRepository>(),
          ),
          update: (_, auth, onboarding) {
            onboarding!.bindUser(auth.currentUser?.id);
            return onboarding;
          },
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, ProfileProvider>(
          create: (context) =>
              ProfileProvider(repository: context.read<ProfileRepository>()),
          update: (_, auth, profile) {
            profile!.bindUser(auth.currentUser?.id);
            return profile;
          },
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, SocialProvider>(
          create: (context) =>
              SocialProvider(repository: context.read<SocialRepository>()),
          update: (_, auth, social) {
            social!.bindUser(auth.currentUser?.id);
            return social;
          },
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, GroupProvider>(
          create: (context) =>
              GroupProvider(repository: context.read<GroupRepository>()),
          update: (_, auth, groups) {
            final uid = auth.currentUser?.id;
            if (uid != null) {
              groups!.openJoined(uid);
            } else {
              groups!.closeJoined();
            }
            return groups;
          },
        ),
        provider.ChangeNotifierProvider<GroupMembersProvider>(
          create: (context) => GroupMembersProvider(
            repository: context.read<GroupMembersRepository>(),
          ),
        ),
        provider.Provider<GroupCatalogRepository>(
          create: (_) => FirebaseGroupCatalogRepository(),
        ),
        provider.ChangeNotifierProvider<RoleplayProvider>(
          create: (context) => RoleplayProvider(
            repository: context.read<RoleplayRepository>(),
            catalogRepository: context.read<GroupCatalogRepository>(),
          ),
        ),
        provider.ChangeNotifierProvider<ChatProvider>(
          create: (context) => ChatProvider(
            repository: context.read<ChatRepository>(),
            network: context.read<NetworkService>(),
          ),
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, HomeProvider>(
          create: (context) => HomeProvider(
            repository: context.read<HomeRepository>(),
            analytics: context.read<Analytics>(),
          ),
          update: (_, auth, home) {
            home!.bindUser(auth.currentUser?.id);
            return home;
          },
        ),
        provider.ChangeNotifierProxyProvider2<
          AuthProvider,
          SocialProvider,
          SearchProvider
        >(
          create: (context) => SearchProvider(
            homeRepository: context.read<HomeRepository>(),
            animeRepository: context.read<AnimeRepository>(),
            analytics: context.read<Analytics>(),
          ),
          update: (_, auth, social, search) {
            search!.bindUser(auth.currentUser?.id);
            search.bindHiddenUsers(social.blockedUserIds);
            return search;
          },
        ),
        provider.ChangeNotifierProvider<SettingsProvider>(
          create: (context) {
            final settings = SettingsProvider(
              repository: SettingsRepository(
                store: SharedPreferencesSettingsStore(),
              ),
            );
            unawaited(settings.load());
            return settings;
          },
        ),
        provider.ChangeNotifierProvider<EditsProvider>(
          create: (context) =>
              EditsProvider(repository: context.read<EditsRepository>()),
        ),
        provider.ChangeNotifierProvider<EditUploadManager>(
          create: (context) {
            final manager = EditUploadManager(
              repository: context.read<EditsRepository>(),
            );
            unawaited(manager.attachLifecycle());
            return manager;
          },
        ),
        provider.ChangeNotifierProxyProvider<
          AuthProvider,
          PrivateChatListProvider
        >(
          create: (context) => PrivateChatListProvider(
            repository: context.read<PrivateChatRepository>(),
            realtimeState: ConversationRealtimeState(),
          ),
          update: (_, auth, list) {
            final uid = auth.currentUser?.id;
            if (uid != null) {
              list!.open(uid);
            } else {
              list!.close();
            }
            return list;
          },
        ),
        provider.ChangeNotifierProvider<PrivateChatProvider>(
          create: (context) => PrivateChatProvider(
            repository: context.read<PrivateChatRepository>(),
            network: context.read<NetworkService>(),
          ),
        ),
        provider.ChangeNotifierProvider<EventListProvider>(
          create: (context) =>
              EventListProvider(repository: context.read<EventRepository>()),
        ),
        provider.ChangeNotifierProvider<EventProvider>(
          create: (context) => EventProvider(
            repository: context.read<EventRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProvider<EventBuilderProvider>(
          create: (context) => EventBuilderProvider(
            repository: context.read<EventRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProvider<AnimeHubProvider>(
          create: (context) => AnimeHubProvider(
            repository: context.read<AnimeRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProvider<AnimeListProvider>(
          create: (context) => AnimeListProvider(
            repository: context.read<AnimeRepository>(),
            analytics: context.read<Analytics>(),
            debounce: const Duration(milliseconds: 400),
          ),
        ),
        provider.ChangeNotifierProvider<AnimeDetailsProvider>(
          create: (context) => AnimeDetailsProvider(
            repository: context.read<AnimeRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProxyProvider<
          AuthProvider,
          AnimeLibraryProvider
        >(
          create: (context) {
            final library = AnimeLibraryProvider(
              repository: context.read<AnimeLibraryRepository>(),
              analytics: context.read<Analytics>(),
            );
            library.bindUser(context.read<AuthProvider>().currentUser?.id);
            return library;
          },
          update: (_, auth, library) {
            library!.bindUser(auth.currentUser?.id);
            return library;
          },
        ),
        provider.ChangeNotifierProxyProvider<
          AuthProvider,
          AnimeHubSocialProvider
        >(
          create: (context) {
            final social = AnimeHubSocialProvider(
              repository: context.read<AnimeHubSocialRepository>(),
            );
            social.bindUser(context.read<AuthProvider>().currentUser?.id);
            return social;
          },
          update: (_, auth, social) {
            social!.bindUser(auth.currentUser?.id);
            return social;
          },
        ),
        ...animeHubRuntimeProviders(),
        provider.ChangeNotifierProvider<GameListProvider>(
          create: (context) =>
              GameListProvider(repository: context.read<GameRepository>()),
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, GameProvider>(
          create: (context) {
            final games = GameProvider(
              repository: context.read<GameRepository>(),
              analytics: context.read<Analytics>(),
            );
            games.bindUser(context.read<AuthProvider>().currentUser?.id);
            return games;
          },
          update: (_, auth, games) {
            games!.bindUser(auth.currentUser?.id);
            return games;
          },
        ),
        provider.ChangeNotifierProvider<GameCreateProvider>(
          create: (context) => GameCreateProvider(
            repository: context.read<GameRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, MafiaProvider>(
          create: (context) {
            final mafia = MafiaProvider(
              repository: context.read<MafiaRepository>(),
            );
            mafia.bindUser(context.read<AuthProvider>().currentUser?.id);
            return mafia;
          },
          update: (_, auth, mafia) {
            mafia!.bindUser(auth.currentUser?.id);
            return mafia;
          },
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, AchievementProvider>(
          create: (context) {
            final achievements = AchievementProvider(
              repository: context.read<AchievementRepository>(),
            );
            achievements.bindUser(context.read<AuthProvider>().currentUser?.id);
            return achievements;
          },
          update: (_, auth, achievements) {
            achievements!.bindUser(auth.currentUser?.id);
            return achievements;
          },
        ),
        provider.ChangeNotifierProvider<FanWorkFeedProvider>(
          create: (context) => FanWorkFeedProvider(
            repository: context.read<FanWorkRepository>(),
          ),
        ),
        provider.ChangeNotifierProvider<FanWorkDetailsProvider>(
          create: (context) => FanWorkDetailsProvider(
            repository: context.read<FanWorkRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProvider<FanWorkEditorProvider>(
          create: (context) => FanWorkEditorProvider(
            repository: context.read<FanWorkRepository>(),
            analytics: context.read<Analytics>(),
          ),
        ),
        provider.ChangeNotifierProxyProvider<AuthProvider, EconomyProvider>(
          create: (context) => EconomyProvider(
            repository: context.read<EconomyRepository>(),
            network: context.read<NetworkService>(),
            analytics: context.read<Analytics>(),
          ),
          update: (_, auth, economy) {
            economy!.bindUser(auth.currentUser?.id);
            return economy;
          },
        ),
        provider.ChangeNotifierProxyProvider<
          AuthProvider,
          NotificationProvider
        >(
          create: (context) => NotificationProvider(
            repository: context.read<NotificationRepository>(),
          ),
          update: (_, auth, notifications) {
            final uid = auth.currentUser?.id;
            if (uid != null) {
              notifications!.open(uid);
            } else {
              notifications!.close();
            }
            return notifications;
          },
        ),
        provider.ChangeNotifierProxyProvider4<
          AuthProvider,
          NotificationProvider,
          PrivateChatListProvider,
          GroupProvider,
          UnreadEngine
        >(
          create: (_) => UnreadEngine(),
          update: (_, auth, notifications, list, groups, unread) {
            final uid = auth.currentUser?.id;
            unread!.sync(
              notifications: notifications.unreadCount,
              groups: groups.unreadCount,
              myGroups: uid == null ? 0 : groups.foundedUnreadCount(uid),
              joinedGroups: uid == null ? 0 : groups.memberUnreadCount(uid),
              privateChats: list.unreadCount,
              mentions: notifications.mentionsUnreadCount,
            );
            return unread;
          },
        ),
      ],
      child: _PubgetRouterHost(firebaseState: firebaseState),
    );
  }

  (
    AuthRepository,
    UserRepository,
    ProfileRepository,
    SocialRepository,
    GroupRepository,
    GroupMembersRepository,
    RoleplayRepository,
    ChatRepository,
    NotificationRepository,
    HomeRepository,
    EditsRepository,
    PrivateChatRepository,
    EventRepository,
    GameRepository,
    FanWorkRepository,
    EconomyRepository,
    MafiaRepository,
    AchievementRepository,
  )
  _createRepositories() {
    if (!firebaseState.isReady) {
      final message =
          firebaseState.message ?? 'Firebase is unavailable in this build.';
      return (
        UnavailableAuthRepository(message),
        UnavailableUserRepository(message),
        UnavailableProfileRepository(message),
        UnavailableSocialRepository(message),
        UnavailableGroupRepository(message),
        UnavailableGroupMembersRepository(message),
        UnavailableRoleplayRepository(message),
        UnavailableChatRepository(message),
        UnavailableNotificationRepository(message),
        UnavailableHomeRepository(message),
        UnavailableEditsRepository(message),
        UnavailablePrivateChatRepository(message),
        UnavailableEventRepository(message),
        UnavailableGameRepository(message),
        UnavailableFanWorkRepository(message),
        UnavailableEconomyRepository(message),
        UnavailableMafiaRepository(message),
        UnavailableAchievementRepository(message),
      );
    }
    final workerClient = HttpCoreReadWorkerClient.forFirebase();
    return (
      FirebaseAuthRepository(
        auth: firebase_auth.FirebaseAuth.instance,
        googleSignIn: GoogleSignIn.instance,
      ),
      FirebaseUserRepository(firestore: FirebaseFirestore.instance),
      FirebaseProfileRepository(firestore: FirebaseFirestore.instance),
      FirebaseSocialRepository(firestore: FirebaseFirestore.instance),
      FirebaseGroupRepository(firestore: FirebaseFirestore.instance),
      FirebaseGroupMembersRepository(firestore: FirebaseFirestore.instance),
      FirebaseRoleplayRepository(firestore: FirebaseFirestore.instance),
      FirebaseChatRepository(firestore: FirebaseFirestore.instance),
      FirebaseNotificationRepository(
        firestore: FirebaseFirestore.instance,
        workerClient: workerClient,
        messaging: FirebaseMessaging.instance,
      ),
      FirebaseHomeRepository(firestore: FirebaseFirestore.instance),
      FirebaseEditsRepository(firestore: FirebaseFirestore.instance),
      FirebasePrivateChatRepository(firestore: FirebaseFirestore.instance),
      FirebaseEventRepository(firestore: FirebaseFirestore.instance),
      FirebaseGameRepository(
        firestore: FirebaseFirestore.instance,
        workerClient: workerClient,
      ),
      FirebaseFanWorkRepository(firestore: FirebaseFirestore.instance),
      FirebaseEconomyRepository(),
      FirebaseMafiaRepository(
        firestore: FirebaseFirestore.instance,
        workerClient: workerClient,
      ),
      FirebaseAchievementRepository(firestore: FirebaseFirestore.instance),
    );
  }
}

class _PubgetRouterHost extends StatefulWidget {
  const _PubgetRouterHost({required this.firebaseState});

  final FirebaseInitializationState firebaseState;

  @override
  State<_PubgetRouterHost> createState() => _PubgetRouterHostState();
}

class _PubgetRouterHostState extends State<_PubgetRouterHost> {
  RouterConfig<AppRoute>? _router;
  var _uploadCallbacksBound = false;

  void _bindUploadCallbacks(BuildContext context) {
    if (_uploadCallbacksBound) return;
    _uploadCallbacksBound = true;
    final manager = context.read<EditUploadManager>();

    manager.shouldForceNavigateToPublished = (editId) {
      final shell = AppShellScope.maybeOf(context);
      if (shell == null || !shell.isEditsVisible) return true;
      final edits = context.read<EditsProvider>();
      final items = edits.items;
      if (items.isEmpty) return true;
      final index = edits.activeIndex.clamp(0, items.length - 1);
      final watching = items[index].id;
      // Soft offer when already watching a different clip.
      return watching == editId;
    };

    manager.onNavigateToPublished = (editId) {
      if (!mounted) return;
      final soft = manager.softPublishedOfferId == editId;
      if (soft) {
        final copy = EditCopy.of(context);
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(
            content: Text(copy.videoReadyOffer),
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 6),
            action: SnackBarAction(
              label: copy.watchNow,
              onPressed: () {
                manager.acceptSoftPublishedOffer(editId);
                unawaited(
                  AppNavigation.go(context, PubgetLinks.reelPath(editId)),
                );
              },
            ),
          ),
        );
        return;
      }
      unawaited(AppNavigation.go(context, PubgetLinks.reelPath(editId)));
    };

    manager.onPublishedWhileBackgrounded = (editId) {
      // Server push is the primary signal while backgrounded; local snackbar
      // only helps when the process is still alive.
      if (!mounted) return;
      final copy = EditCopy.of(context);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(
            '${copy.publishedNotificationTitle} — ${copy.publishedNotificationBody}',
          ),
          action: SnackBarAction(
            label: copy.openEdit,
            onPressed: () =>
                AppNavigation.go(context, PubgetLinks.reelPath(editId)),
          ),
        ),
      );
    };

    manager.onFailedWhileBackgrounded = (editId, message) {
      if (!mounted) return;
      final copy = EditCopy.of(context);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(message ?? copy.failedNotificationBody),
          backgroundColor: Theme.of(context).colorScheme.errorContainer,
          behavior: SnackBarBehavior.floating,
          action: SnackBarAction(
            label: copy.openEdit,
            onPressed: () =>
                AppNavigation.go(context, PubgetLinks.reelPath(editId)),
          ),
        ),
      );
    };
  }

  @override
  Widget build(BuildContext context) {
    PubgetLinks.analytics = context.read<Analytics>();
    _router ??= _createRouter(context);
    _bindUploadCallbacks(context);
    final settings = context.watch<SettingsProvider>();
    return MaterialApp.router(
      title: 'Pubget',
      theme: AppTheme.light,
      darkTheme: AppTheme.dark,
      themeMode: settings.themeMode,
      locale: settings.locale,
      supportedLocales: const <Locale>[Locale('en'), Locale('ar')],
      localeListResolutionCallback: (locales, supported) {
        final chosen = settings.locale;
        if (chosen != null) return chosen;
        for (final locale in locales ?? const <Locale>[]) {
          for (final option in supported) {
            if (option.languageCode == locale.languageCode) return option;
          }
        }
        return const Locale('ar');
      },
      localizationsDelegates: const <LocalizationsDelegate<dynamic>>[
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      builder: (context, child) {
        return NotificationDeepLinkBinder(
          messaging: widget.firebaseState.isReady
              ? FirebaseMessaging.instance
              : null,
          child: EditUploadOverlayHost(child: child ?? const SizedBox.shrink()),
        );
      },
      routerConfig: _router!,
    );
  }

  RouterConfig<AppRoute> _createRouter(BuildContext context) {
    final auth = context.read<AuthProvider>();
    final onboarding = context.read<OnboardingProvider>();
    final requestedRoute = AppRouter.routeFromUri(Uri.base);
    final developmentInitialRoute = kDebugMode
        ? requestedRoute
        : requestedRoute is ParameterizedRoute &&
              (requestedRoute.path == '/design-system' ||
                  requestedRoute.path == '/design-system/')
        ? const ParameterizedRoute(path: '/splash')
        : requestedRoute;
    final firebaseState = widget.firebaseState;
    return AppRouter.createConfig(
      homePage: SplashPage(firebaseState: firebaseState),
      designSystemPage: kDebugMode ? const DesignSystemShowcasePage() : null,
      domainPages: <String, Widget>{
        '/splash': SplashPage(firebaseState: firebaseState),
        '/login': const LoginPage(),
        '/register': const RegisterPage(),
        '/forgot-password': const ForgotPasswordPage(),
        '/verify-email': const VerifyEmailPage(),
        '/terms': const TermsPage(),
        '/onboarding': const OnboardingPage(),
        '/home': const AppShell(),
        '/search': const SearchPage(),
        '/settings': const SettingsPage(),
        '/guide': const GuidePage(),
        '/unknown': const UnknownLinkPage(),
        '/profile/edit': const EditProfilePage(),
        '/friend-requests': const FriendRequestsPage(),
        '/notifications': const NotificationInboxPage(),
        '/edits': const AppShell(),
        '/reels': const AppShell(),
        '/edits/upload': const EditFeedPage(),
        '/groups': const AppShell(),
        '/joined': const AppShell(),
        '/private': const AppShell(),
        '/anime': const AnimeHubPage(),
        '/anime/library': const AnimeLibraryPage(),
        '/anime/ratings': const AnimeRatingsPage(),
        '/anime/characters': const AnimePopularCharactersPage(),
        '/fan-works': const FanWorkFeedPage(),
        '/store': const StorePage(),
        '/inventory': const InventoryPage(),
        '/premium': const PremiumPage(),
        '/economy/history': const EconomyHistoryPage(),
        '/kirari/analytics': const KirariAnalyticsPage(),
      },
      parameterizedPages: <String, ParameterizedPageBuilder>{
        '/reels/upload': (parameters) =>
            KirariUploadPage(initialAudioId: parameters['audioId']),
        ...EntityRoutes.pages(),
        '/profile': (parameters) => ProfilePage(userId: parameters['uid']),
        '/groups/create': (parameters) {
          final raw = parameters['type'];
          final type = GroupType.values.cast<GroupType?>().firstWhere(
            (value) => value?.name == raw,
            orElse: () => null,
          );
          return CreateGroupWizardPage(type: type);
        },
        '/group': (parameters) =>
            GroupDetailsPage(groupId: parameters['groupId'] ?? ''),
        '/group-invite': (parameters) => GroupInvitePage(
          groupId: parameters['groupId'] ?? '',
          inviteId: parameters['inviteId'] ?? '',
        ),
        '/group-chat': (parameters) =>
            GroupChatPage(
              groupId: parameters['groupId'] ?? '',
              realtimeState: ConversationRealtimeState(),
            ),
        '/group-media': (parameters) =>
            GroupMediaPage(groupId: parameters['groupId'] ?? ''),
        '/group-members': (parameters) =>
            GroupMembersPage(groupId: parameters['groupId'] ?? ''),
        '/group-settings': (parameters) =>
            GroupSettingsPage(groupId: parameters['groupId'] ?? ''),
        '/group-bans': (parameters) =>
            GroupBansPage(groupId: parameters['groupId'] ?? ''),
        '/group-requests': (parameters) =>
            JoinRequestsPage(groupId: parameters['groupId'] ?? ''),
        '/group-roleplay': (parameters) =>
            RoleplayCharacterPage(groupId: parameters['groupId'] ?? ''),
        '/private-chat': (parameters) => PrivateChatScreen(
          chatId: parameters['chatId'] ?? '',
          otherUserId: parameters['uid'],
          realtimeState: ConversationRealtimeState(),
        ),
        '/event': (parameters) =>
            EventDetailsScreen(eventId: parameters['eventId'] ?? ''),
        '/events': (parameters) {
          final groupId = parameters['groupId'];
          return EventListScreen(
            groupId: (groupId == null || groupId.isEmpty) ? null : groupId,
          );
        },
        '/events/create': (parameters) {
          final groupId = parameters['groupId'];
          if (groupId == null || groupId.isEmpty) {
            return CreateEventEntryPage(templateId: parameters['templateId']);
          }
          return EventBuilderPage(
            groupId: groupId,
            templateId: parameters['templateId'],
          );
        },
        '/anime/search': (_) => const AnimeSearchPage(),
        '/anime/details': (parameters) =>
            AnimeDetailsPage(animeId: parameters['animeId'] ?? ''),
        '/anime/cast': (parameters) =>
            AnimeCastPage(animeId: parameters['animeId'] ?? ''),
        '/anime/browse': (parameters) {
          final match = AnimeCatalogKind.values.where(
            (kind) => kind.routeValue == parameters['kind'],
          );
          return AnimeBrowsePage(
            kind: match.isEmpty ? AnimeCatalogKind.trending : match.first,
          );
        },
        '/anime/genre': (parameters) => AnimeBrowsePage(
          genreId: parameters['genreId'],
          genreName: parameters['name'],
        ),
        '/anime/season': (parameters) => AnimeBrowsePage(
          year: int.tryParse(parameters['year'] ?? ''),
          season: AnimeSeason.tryParse(parameters['season']),
        ),
        '/anime/library': (parameters) => const AnimeLibraryPage(),
        '/anime/ratings': (parameters) => const AnimeRatingsPage(),
        '/anime/ratings/pubget': (_) =>
            const AnimeRatingsPage(source: AnimeRankingSource.pubget),
        '/anime/characters': (parameters) => const AnimePopularCharactersPage(),
        '/anime/characters/favorites': (parameters) =>
            AnimeFavoriteCharactersPage(userId: parameters['uid']),
        '/anime/character': (parameters) =>
            AnimeCharacterPage(characterId: parameters['characterId'] ?? ''),
        '/anime/studio': (parameters) => AnimeBrowsePage(
          studioId: parameters['studioId'] ?? parameters['id'],
          studioName: parameters['name'],
        ),
        '/anime/updated': (_) => const AnimeBrowsePage(latest: true),
        '/anime/me': (parameters) => AnimeMyPage(userId: parameters['uid']),
        '/game': (parameters) =>
            GameDetailsScreen(gameId: parameters['gameId'] ?? ''),
        '/mafia': (parameters) =>
            MafiaGameScreen(gameId: parameters['gameId'] ?? ''),
        '/achievements': (parameters) {
          final uid = parameters['userId'];
          final name = parameters['name'];
          final ownerFlag = parameters['owner'];
          final isOwner = ownerFlag != '0';
          return AchievementsPage(
            highlightId: parameters['id'],
            userId: (uid == null || uid.isEmpty) ? null : uid,
            displayName: name == null || name.isEmpty
                ? null
                : Uri.decodeComponent(name),
            isOwner: isOwner,
          );
        },
        '/games': (parameters) {
          final groupId = parameters['groupId'];
          return GameListScreen(
            groupId: (groupId == null || groupId.isEmpty) ? null : groupId,
            creationSource: parameters['source'] ?? 'unknown',
          );
        },
        '/games/create': (parameters) => GameCreatePage(
          groupId: parameters['groupId'],
          creationSource: parameters['source'] ?? 'unknown',
        ),
        '/fan-work': (parameters) {
          final workId = parameters['workId'] ?? '';
          final view = parameters['view'];
          if (view == 'manga' || view == 'story') {
            return FanWorkReaderPage(workId: workId);
          }
          return FanWorkDetailsPage(workId: workId);
        },
        '/fan-works/create': (parameters) =>
            FanWorkEditorPage(workId: parameters['workId']),
        '/store/item': (parameters) =>
            StoreItemDetailsPage(itemId: parameters['itemId'] ?? ''),
      },
      initialRoute: developmentInitialRoute,
      refreshListenable: Listenable.merge(<Listenable>[auth, onboarding]),
      routeGuard: (path) => AuthRouteGuard.resolve(
        path: path,
        isInitialized: auth.isInitialized,
        authState: auth.state,
        isAuthenticated: auth.isAuthenticated,
        isEmailVerified: auth.currentUser?.emailVerified ?? false,
        isVersionGatePassed: AppVersionGate.hasPassed,
        onboardingState: onboarding.state,
        canEnterHome: onboarding.canEnterHome,
      ),
    );
  }
}
