# Anime Hub runtime and connected-systems audit — 2026-12-19

Status: active repair; this report records confirmed findings and the scope of PR #252.
Authority: `docs/PUBGET_MASTER_SPEC.md`, Anime Hub axis 16, plus the Anime Hub data-foundation contract. This report does not replace or amend either authority.

## Scope boundary

Only Anime Hub and systems it directly consumes are in scope: catalog providers, anime/character routes, canonical anime and character IDs, Anime Hub social/recommendation providers, and the contextual Kirari, Groups, Events, and Fan Works rails on anime/character pages. Unrelated product domains are not being repaired by this work.

## Documentation reconciliation

- The master specification's Anime Hub axis is the active product contract.
- `docs/ANIME_HUB_FINAL_COMPLETION_REPORT.md` describes `anime_hub_page.dart` as dead/unreferenced code. Current `main` contradicts that historical statement: `/anime` is registered to `AnimeHubPage` in the production route table. The route and current code are authoritative for present behavior.
- `docs/ANIME_HUB_REBUILD_CONTRACT.md` governs provider precedence, canonical IDs, cache freshness, pagination, error taxonomy, offline behavior, and verification. Its §27 requires changed-scope analysis/tests and says unrun checks must not be reported as passing.
- `docs/KIRARI_CONTRACT_AUDIT.md` records anime/character Kirari rails as partial. The current client used the legacy `AnimeEditsRepository` / `CharacterEditsRepository` capability for those rails, while the Kirari schema stores `animeIds` and `characterIds` on `kirari/{reelId}` documents.

## Confirmed runtime defects

### 1. Production provider graph omitted the Anime Hub catalog owner

`AnimeHubPage` reads `AnimeHubCatalogProvider` to build and page its independent destinations. The production `MultiProvider` registered `AnimeHubProvider` and `AnimeListProvider`, but did not register `AnimeHubCatalogProvider`. Existing widget tests manually inserted the missing provider, so they could pass while the production route failed at runtime.

PR #252 introduces `animeHubRuntimeProviders()` as the shared registration graph for the production app and Anime Hub widget tests. It registers the catalog provider and the community recommendation provider, with the latter following the authenticated user.

### 2. The character route omitted its route-scoped provider

`AnimeCharacterPage` used an optional provider lookup and rendered an empty content state when `AnimeCharacterProvider` was absent. The production route did not register that provider. PR #252 makes the page own a route-scoped `AnimeCharacterProvider`, using the existing Anime repository and social repository; the provider now guards thrown reads, stale route completions, and disposal.

### 3. The cast route was generated but not resolved as a subroute

The Anime Hub generated `/anime/cast?animeId=...`, and `AnimeCastPage` plus its route builder existed. The route parser's reserved Anime subroute list omitted `cast`, causing the second path segment to be interpreted as an anime ID. PR #252 adds `cast` to the recognized Anime subroutes and a parser regression test.

### 4. Jikan outage could serialize long waits across queued catalog requests

The primary Jikan HTTP client had no circuit cooldown in production DI. During reachability failures, queued catalog requests could repeat the same timeout/retry path instead of quickly falling through to AniList. PR #252 configures a 20-second circuit cooldown and adds a focused regression test for queued requests after the circuit opens.

### 5. Anime/character context rails were not querying Kirari

The old details and character pages queried the optional legacy Edits extensions. They did not query the current Kirari collection even though Kirari uploads persist canonical `animeIds` and `characterIds` metadata. PR #252 adds:
- `getReelsByEntity` to the Kirari domain, with a strict `anime|character` discriminator and bounded catalog ID validation.
- Worker and Functions callable routing through an authenticated read path, so the backend can apply the viewer's block/mute exclusions.
- A client repository method used by both Anime Details and Anime Character pages.
- Firestore composite indexes for published/approved reels filtered by `animeIds` or `characterIds`.
- A shared compact Kirari reel card and canonical navigation to the unified Reel/Kirari viewer.
- Tests for the server query, guest callable, repository request, and index contract.

The server query filters to `status=published` and `moderationStatus=approved`, then applies the existing block/mute exclusion logic before returning viewer state.

### 6. Related rails could remain loading after thrown repository exceptions

Anime details and character context reads previously assumed repositories always returned typed `Result` values. Unexpected thrown exceptions could bypass cleanup and leave the related-reel or event loading indicator active. PR #252 adds guarded loading/failure/retry handling for Kirari reels, anime-linked groups, anime-linked events, and Fan Works. The Fan Work feed provider now contains thrown reads, prevents stale feed results from overwriting a changed query, and exposes retryable states to the Anime Details and Character rails. The Anime Hub social provider now contains thrown catalog/community reads, and clears prior-account list/rating/custom-list/character data before loading another account. Anime Library, My List metadata hydration, and Cast reads also map unexpected exceptions to recoverable failure states. The Anime recommendation provider clears old-account recommendations on sign-out/account change, ignores stale completions, maps thrown failures, excludes already-rated titles, and bounds per-user detail enrichment to at most 16 recent list/rating entries.

## Connected surfaces reviewed

- **Profile / Identity:** Anime detail favorite binding reads the profile's `favoriteAnimeIds`; the Anime Library and social provider are separate existing sources. The dual favorite source-of-truth is already documented in the Anime Hub completion reports and is not silently rewritten in this repair.
- **Kirari:** Reel metadata supports anime and character IDs; the contextual rails are now being connected to that schema. Kirari as a standalone feed, upload, moderation, analytics, and creator system remains outside this PR.
- **Groups:** Anime-linked groups are loaded by the existing `GroupRepository.listGroupsByAnime` capability. This PR only hardens the Anime Details context rail and retry state.
- **Events:** Anime-linked events are loaded by the existing `EventRepository.getEventsByAnime` capability. This PR only hardens the Anime Details context rail and retry state.
- **Fan Works:** Anime/character contextual feed providers already exist on the details/character surfaces; their repository lifecycle and loading behavior remain part of the next focused audit.
- **Recommendations (§16.9):** PR #252 collects account-scoped Profile favorites, explicit My List favorites (not only high ratings), authenticated saved Kirari reel tags, joined-group anime IDs, and anime links from the user's own events (including event-linked joined groups). Optional runtime sources fail independently; canonical IDs are bounded before metadata enrichment; already-favorited/listed/rated titles are excluded from candidates; genre scoring weights favorites, ratings, and social signals separately. Failed/offline recommendation reads now expose retry UI rather than silently disappearing. Focused tests cover Profile favorite exclusion, My List favorite genre preference, and stale account-switch completion. Latest-head CI is pending.

## Session 3 — route and deep-link audit

- Traced the Anime Hub route parser against the production route registry in `lib/app/pubget_app.dart`: hub, browse, genre, season, studio, updated, details, character, cast, library, ratings, Pubget ratings, popular/favorite characters, and personal My Anime destinations all have matching route builders.
- Verified the canonical `/anime/{id}` and `/anime/character/{id}` forms, legacy scoped `/reels/anime/{id}` and `/reels/character/{id}` redirects, and the direct `/kirari/reel/{id}` viewer route.
- Hardened malformed route handling: empty cast IDs and overlong character/favorites/ratings paths now resolve to `/unknown`; canonical entity IDs are trimmed before use. Added route-matrix and malformed-link regression tests.
- Added Android intent-filter path coverage for the canonical Hosting domain `pubget-aaf27.web.app` at `/anime` and `/kirari/reel`, alongside the existing invite paths. Firebase Hosting already rewrites these paths to the Flutter entry point.
- **External App Links verification remains unproven:** no `/.well-known/assetlinks.json` file is present in the repository. Android domain verification requires the Play App Signing SHA-256 certificate fingerprint and a Digital Asset Links statement served from the canonical host. The fingerprint is not available in repository source, so verified auto-open cannot honestly be claimed yet.

## Remaining Anime Hub audit work

1. Audit each visible Anime Hub section for typed loading/empty/error/offline/retry behavior and thrown-exception containment, including independent staff, character, trailer, statistics, review, discussion, list, group, event, Fan Work, and Kirari sections.
2. Verify the §16.9 cross-signal recommendation graph with focused tests, especially account switching, optional-source failures, and authenticated Kirari saved-reel reads.
3. Verify the complete catalog chain and every cache tier against canonical IDs, freshness, timeout/fallback behavior, and provider status.
4. Audit Firestore indexes, Worker/Functions callable parity, and security boundaries for every Anime Hub integration.
5. Execute CI and changed-scope tests. Device/visual verification is still a separate acceptance step; no device result is claimed here.

## Verification state

PR #252 contains focused regression tests. At the time this report was written, CI had not yet reported a completed result. No APK/device visual acceptance, production Worker deployment, Firebase Functions deployment, or merge is claimed.
