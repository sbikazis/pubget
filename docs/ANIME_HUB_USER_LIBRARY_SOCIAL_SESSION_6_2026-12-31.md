# Anime Hub — User Library & Social Integration (Session 6)

**Date:** 2026-12-31  
**Branch:** `audit/anime-hub-complete-architecture`  
**PR:** #272  
**Status:** Implementation committed; final CI acceptance pending.

## Integration audit

| System | Existing integration | Session 6 action |
|---|---|---|
| Authentication | AuthProvider scopes AnimeLibraryProvider to the authenticated UID. | Added account-generation guards so late list, favorite, character, rating and custom-list responses cannot repopulate another account's in-memory state. |
| User Profile | Private user profile is projected to public_profiles by the existing profile sync trigger. | Anime favorite projection is now updated by the same server transaction as the canonical anime-list favorite flag. |
| Favorites / My Anime List | Anime list entries are stored under users/{uid}/anime_lists/{animeId}. | Removed the Anime Details profile repository as a second favorite writer. The detail heart now writes through AnimeLibraryProvider and the authenticated Worker callable. |
| Watch Status | Server-owned list entry status and stats. | Favorite-only writes preserve status/title/rating; status-only edits preserve the favorite flag. |
| Ratings / Reviews | AnimeHubSocialRepository and authenticated callables own writes. | Guarded late rating completions so navigating to another anime cannot switch the social panel back to the old title. |
| Discussions | Character discussions use authenticated post/delete callables. | Preserved existing moderation/ownership boundary; no direct client writes introduced. |
| Groups / Roleplay | Group catalog stores provider-scoped IDs; Anime Hub details use canonical IDs. | Anime models retain provider IDs alongside canonical IDs; related-group lookup queries all known identities and bridges numeric MAL IDs to legacy jikan:<id> records without rewriting stored group data. |
| Home / Discovery | Existing recommendation provider consumes profile/list/social/group signals. | Kept existing signal contracts; favorite projection remains synchronized for the existing profile-based recommendation consumer. |
| Notifications | Existing notification system supports other domains; no anime-specific notification event producer was found for ratings, favorites or character discussions. | No synthetic Anime notifications or unsupported event types were added. |
| Search / Kirari | Anime search and exact anime/character Kirari entity rails already exist. | Retained canonical IDs and provider identities; no second video player or artificial Kirari integration was introduced. |

## Favorite and list consistency contract

- The canonical mutable record is the authenticated user's anime-list entry.
- Anime Details no longer writes favorite IDs directly through ProfileRepository. Onboarding syncs its selected set through the same Anime Library domain, and the general profile editor no longer exposes a raw ID field.
- The favorite heart calls the authenticated `setAnimeListEntry` operation without sending a status. The server preserves an existing status, title and rating, or creates a new `want_to_watch` entry when none exists. Clearing a legacy profile-only favorite removes the projection without creating a watchlist entry.
- Onboarding favorite selection uses the new authenticated `syncAnimeFavorites` batch callable, so up to 50 selections reconcile in one transaction rather than hitting per-write cooldowns.
- In the same Firestore transaction, the server updates `users/{uid}.favoriteAnimeIds` as the existing public-profile/recommendation projection.
- A status/rating update preserves the existing favorite flag when the optional favorite field is omitted.
- Removing a list entry removes its ID from the profile favorite projection in the same transaction.
- The existing 50-favorite limit is enforced server-side. Direct profile edits and identity Worker requests can no longer write `favoriteAnimeIds`; Firestore rules reserve it for Admin-backed anime callables.
- The server derives the owner from authenticated `request.auth.uid`; a supplied `userId` cannot redirect a write to another account.
- Direct client writes to protected list/rating/notification documents remain denied by Firestore rules; writes continue through authenticated callables.

## Cross-system identity contract

- Canonical Anime IDs remain numeric MAL IDs when available, otherwise `anilist:<native-id>`.
- Anime model instances now retain provider-scoped aliases (`jikan:<mal-id>`, `anilist:<native-id>`) separately from the canonical ID.
- Anime Details loads related groups and Kirari reels against the requested ID, canonical ID and known provider IDs; duplicate groups/reels are collapsed by their document IDs.
- The group repository maps numeric MAL IDs to the legacy `jikan:<id>` key and maps `jikan:<id>` back to the numeric key. Jikan detail, cast, staff and summary lookups normalize that legacy prefix before calling MAL routes; AniList-native IDs remain namespaced.
- Existing group records are not rewritten, and group roleplay character keys are not stripped or guessed.

## Regression coverage added

- Favorite flag and profile projection stay synchronized.
- Status-only writes preserve favorites.
- Favorite-only writes preserve existing status, title and rating, including entries not loaded in the current client page.
- Legacy profile favorite IDs are retained when the corresponding list entry is first materialized.
- Favorite limit remains 50 and is enforced server-side.
- Caller-supplied user IDs cannot move writes across accounts.
- Account-switch completion cannot repopulate a new user's library.
- Rating completion after anime navigation cannot replace the current anime's social state.
- Partial user-profile reads expose errors on the affected My Anime tab rather than presenting missing data as an empty successful result.
- Provider-scoped anime identities are retained for cross-system lookup; group lookup alias rules are covered.

## Notification and runtime boundaries

- No anime-specific notification producer was found for favorites, list status changes, ratings, reviews or character discussions. No notification type is fabricated; the existing Notifications system remains authoritative for its implemented events.
- Kirari anime reel lookup now queries the requested, canonical and provider-scoped anime IDs and deduplicates reels; character rails continue using exact provider-scoped character IDs. This does not rewrite uploaded tags or claim new server-side catalog resolution.
- No live API, production Firebase deployment, device test or manual visual acceptance is claimed.

## Acceptance

Session 6 is not accepted until the final PR head passes the relevant Flutter, Functions, Firestore/Storage, Worker, Android and Web CI checks. Fix all failures on this same branch and PR. Keep PR #272 draft/open until Session 8 final acceptance.
