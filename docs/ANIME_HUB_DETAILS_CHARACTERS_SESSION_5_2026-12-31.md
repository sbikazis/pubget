# Anime Hub — Details, Characters & Content Integrity (Session 5)

**Date:** 2026-12-31  
**Branch:** `audit/anime-hub-complete-architecture`  
**PR:** #272 (single long-lived Anime Hub PR)  
**Status:** Implementation committed; CI acceptance pending.

## Scope and changes

### Character identity and anime association
- AniList character IDs are now represented as `anilist:<native-id>`, separate from Jikan/MAL character IDs.
- The existing AniList ID resolver accepts this namespace and queries the native Character ID field directly.
- Character detail consumers reject a returned profile whose canonical/provider-scoped ID does not match the requested ID. A mismatched fallback is not merged into a cast preview and is not shown as another character's profile.
- AniList character IDs are validated as positive IDs before mapping.
- AniList animeography continues to use canonical anime IDs (MAL ID when available, otherwise `anilist:<id>`); only anime media nodes are retained. Jikan animeography and mangaography remain separate.

### Duplicate and incomplete content
- Deduplicate Jikan and AniList cast entries by provider-scoped character identity.
- Deduplicate character appearances and related-work entries.
- Deduplicate Jikan voice credits by person + language and AniList voice credits by person + language.
- Deduplicate staff cards by person ID and merge distinct credit roles instead of silently discarding a person's additional roles.
- Character profile surfaces now explicitly state when additional profile information is unavailable; a name/image preview is not presented as a complete biography.

### Anime details, relations, cast and staff
- AniList relation nodes expose anime formats such as TV/Movie, whereas Jikan exposes the media kind as Anime/Manga. The relation model now recognizes the AniList anime formats so sequel/prequel cards open the correct anime detail route. Manga relations remain non-navigable from the anime detail route.
- Character and staff loading/error states are independent. A failed cast request no longer disappears as an empty section, and a staff failure does not hide successfully loaded characters (and vice versa). Each failed section has its own retry action.
- Cast search now matches canonical/native names, nicknames, role and voice-actor names.
- Popular Characters has an in-page search; Favorite Characters retains its existing search and removal interaction.
- Existing report/share/copy actions were reviewed and retained; this session did not change their backend contracts.

## Regression coverage added/updated
- Jikan cast deduplication.
- Jikan staff deduplication with role aggregation.
- AniList character namespacing, invalid ID rejection, cast deduplication and voice-actor deduplication.
- AniList staff deduplication with merged roles.
- AniList anime relation formats (TV/Movie) versus Manga.
- AniList namespaced character detail lookup and returned identity.
- Provider rejection of mismatched character profiles and protection of cast previews from cross-provider ID collisions.
- Cast search by native title, nickname and voice actor.
- Details screen error visibility for failed character loading and explicit incomplete-profile messaging.

## Compatibility boundary
Historical character favorites created before this change may contain unprefixed numeric AniList-native IDs. Those IDs are ambiguous with Jikan/MAL character IDs because the old persisted records did not store provider provenance. They are not automatically rewritten. New AniList cast/profile records use the `anilist:` namespace; old numeric records retain legacy MAL-first lookup semantics until an evidence-backed migration can identify their original provider. This avoids silently attaching a favorite to an unrelated character.

## Verification boundaries
- No live Jikan/AniList API request, production Firebase deployment, or real-device visual test is claimed.
- Full CI is required before Session 5 acceptance. The added tests and all relevant workflows must pass on the final PR head; any failures must be fixed on this same branch and PR.
- PR #272 remains draft/open and must not be merged before Session 8 final acceptance.
