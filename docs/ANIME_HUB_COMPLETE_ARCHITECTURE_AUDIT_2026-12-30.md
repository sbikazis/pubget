# Anime Hub — Complete Architecture & Runtime Audit

**Audit date:** 2026-12-30  
**Baseline:** current `main` at the time this audit branch was created  
**Scope:** Anime Hub Flutter feature, catalog provider chain, durable/memory caches, Jikan/AniList adapters, Anime Hub social/list backend, route composition, and direct Group/Kirari integrations.  
**Status:** Source audit completed for the paths listed below. This is an evidence-based source audit, not a claim that deployed services or live devices were tested.

## 1. Executive result

Anime Hub is not a single feed. It is a set of independently owned catalog, detail, character, library, rating, discussion, and community surfaces. The active implementation is distributed across Flutter's `lib/features/anime`, app-level dependency injection/routing, Firebase Functions domains, Firestore rules/indexes, and a separate Worker-backed catalog used by Groups/Roleplay.

The source establishes a real two-provider catalog path (Jikan primary, AniList fallback), a memory TTL layer, a per-user Firestore durable cache, and separate server-authoritative social/list operations. The existence of these layers does **not** by itself prove that every screen is fresh or that deployed services match source.

### Confirmed architectural facts

- The Anime Hub landing route is actively implemented by `AnimeHubPage`; its tabs are defined by `AnimeHubDestination`: Latest, This Season, Popular, Community.
- The landing page bootstraps the latest catalog and loads independent community rails; catalog tabs are backed by `AnimeHubCatalogProvider` and `AnimeListProvider`.
- The repository contract includes search, details, latest, trending, popular, top, airing, upcoming, seasonal, genre/studio browse, characters, staff, summaries and metadata indexes.
- The provider chain delegates to ordered providers and can fall through on transient provider failures. AniList maps `idMal` to the canonical MAL ID where available, otherwise uses its native ID.
- Cache TTLs are intentionally different by resource: latest 1h; airing/current season 1h; popular/top/trending/upcoming 2h; search 20m; details/characters/staff 12h; summaries/genres/season index 24h. Firestore durable cache can serve stale data after remote failure.
- Firebase social/list data is separate from upstream catalog data. Anime ratings/reviews/discussions/community stats are handled by the Anime Hub domain; personal entries/custom lists/character favorites are handled by the Anime Lists domain.
- Group anime/character selection uses a separate Worker-backed `GroupCatalogRepository` and server catalog domain, not the main Flutter `AnimeRepository`.

## 2. Reviewed source inventory

### Flutter composition and navigation
- `lib/app/pubget_app.dart` — production provider/dependency composition.
- `lib/app/app_router.dart` — route parser/delegate and route guards.
- `lib/features/anime/screens/anime_hub_page.dart` — hub tabs, landing bootstrap, refresh and search navigation.
- `lib/features/anime/screens/anime_browse_page.dart`, `anime_search_page.dart`, `anime_ratings_page.dart` — browse/search/ranking surfaces.
- Details, character, cast, favorites, popular characters, library and custom-list screens are part of the feature and are referenced by the current route/provider integration paths and historical runtime audit.

### Models, providers and repositories
- `lib/features/anime/models/anime_models.dart` — catalog axes, destinations, canonical anime/character data and filters.
- `lib/features/anime/providers/anime_providers.dart` — catalog section and paginated list state.
- `lib/features/anime/providers/anime_hub_social_provider.dart` — community stats, ratings, personal collections and character discussions.
- `lib/features/anime/repositories/anime_repository.dart` — repository contract and cache TTL policy.
- `provider_chain_anime_repository.dart`, `jikan_anime_repository.dart`, `anilist_anime_repository.dart` — provider ordering and upstream adapters.
- `cached_anime_repository.dart`, `firestore_cached_anime_repository.dart`, `data/anime_cache_codec.dart` — memory and durable cache layers.
- `lib/features/groups/repositories/group_catalog_repository.dart` — separate Worker-backed catalog adapter for group pickers.

### Backend and security
- `functions/src/animeHubDomain.js` — community ratings/reviews, reports, discussions and aggregate-facing operations.
- `functions/src/animeListsDomain.js` — personal list entries, custom lists and character favorites.
- `functions/src/animeCatalogDomain.js` — server catalog used by Group/Roleplay catalog operations.
- `functions/index.js` — callable/trigger exports.
- `firestore.rules` — client authorization boundaries.
- `firestore.indexes.json` — declared composite indexes.

## 3. Runtime data flows

### A. Public catalog and search
`Screen → AnimeHubCatalogProvider / AnimeListProvider → AnimeRepository → FirestoreCachedAnimeRepository → CachedAnimeRepository → ProviderChainAnimeRepository → Jikan → AniList fallback`.

The repository exposes distinct catalog operations. Latest is not an empty-string search: it has a dedicated `getLatest` operation. Search and filter constraints are normalized through `AnimeSearchFilter`; cache keys include the filter key. Pagination is page-based and the list provider owns request/loading state.

### B. Details, characters and credits
`Details/character/cast screen → feature provider → AnimeRepository → provider/cache chain → Jikan/AniList`.

The upstream adapters normalize provider payloads into shared models. Canonical anime identity is MAL ID when AniList exposes `idMal`; AniList-only records use the explicit `anilist:<id>` namespace so a native numeric ID cannot collide with an unrelated MAL ID. Older unprefixed numeric native IDs remain ambiguous because their provider provenance was not persisted; they are resolved MAL-first for backward compatibility and require a safe, evidence-backed migration before rewriting. Character identity is not fully cross-provider canonical because AniList does not expose a MAL character ID; this is a documented limitation, not a safe candidate for silent ID rewriting.

### C. Community ratings, reviews and discussions
`Anime screen → AnimeHubSocialProvider → AnimeHubSocialRepository → authenticated Firebase callable → functions/src/animeHubDomain.js → Firestore`.

The server domain validates authentication and payloads, applies cooldowns, moderation checks and aggregate updates. These records are not sourced from Jikan/AniList.

### D. Personal library and character favorites
`Library/profile UI → social provider/repository → authenticated callable → functions/src/animeListsDomain.js → users/{uid}/anime_lists, anime_custom_lists, character_favorites and anime_stats`.

Five personal states are server-defined: want_to_watch, watching, completed, watch_later, not_interested. Favorite is a separate flag. Historical profile favorite IDs and library favorite flags have been documented as dual sources of truth; do not merge/migrate them without an explicit canonical data migration.

### E. Group/Roleplay catalog integration
`Group picker → GroupCatalogRepository → Worker callable → animeCatalogDomain.js → Jikan/AniList + server cache`.

This path deliberately uses provider-namespaced IDs (for example `jikan:<id>` / `anilist:<id>`) so one provider's ID is not silently resolved as another provider's. It is distinct from the Anime Hub canonical ID scheme.

### F. Kirari tagging integration
Anime/character tags are consumed by Kirari upload and reel surfaces. The source audit previously identified that the upload boundary validates ID syntax/metadata but does not fully resolve every tag against the canonical catalog. This is a confirmed validation gap to address only after the Group/Kirari identity contract is explicitly aligned.

## 4. Cache, freshness and refresh

| Resource | Memory TTL policy |
|---|---:|
| Latest | 1 hour |
| Airing / this season | 1 hour |
| Popular / top / trending / upcoming | 2 hours |
| Search | 20 minutes |
| Details / characters / character details / staff | 12 hours |
| Summaries / genres / seasons index / studios index | 24 hours |
| Season list / genre list / studio list | 6 hours / 2 hours / 2 hours |

The durable Firestore cache is per-user under `users/{uid}/anime_cache`. Its read path is a fallback after inner repository failure; stale data may therefore be shown when the upstream path is unavailable. The cache codec marks durable decoded data as cached. Cache TTL is not a guarantee of freshness when fallback data is intentionally served stale.

**Runtime limitation:** source inspection cannot establish that Jikan/AniList are currently returning new seasonal records, that Firestore indexes are deployed, or that the production Functions/Worker revisions match this repository. Those require live service/deployment evidence and are not represented as source-level passes.

## 5. Routes and screen ownership

- `/anime` is the Anime Hub entry point.
- The Hub owns its tab navigation and opens Anime Search as an in-app route.
- Browse destinations and ranking destinations use paginated catalog providers; community destinations use social/community provider state.
- Detail, character, cast, library, favorites and custom-list surfaces are separate screens with their own provider/repository calls.
- Anime selection inside Group/Roleplay is not an Anime Hub route; it is owned by the Groups catalog adapter.
- Route correctness must be checked against the production route map and the route parser, not inferred from the existence of a screen class. The prior runtime audit found and repaired a missing cast route; the present baseline must preserve that route-parity regression coverage.

## 6. Confirmed issues and integration risks

Severity is based on user-visible correctness and data integrity. Items marked **known gap** are evidenced in the current architecture or the repository's recorded runtime audit; items marked **runtime verification** are not claimed as source defects.

| ID | Priority | Finding | Evidence / affected path | Required repair |
|---|---|---|---|---|
| AN-01 | P1 | Anime Hub canonical IDs and Group catalog provider-namespaced IDs do not match. Related-groups lookup can query canonical ID while group records store namespaced ID, yielding false-empty related groups. | Anime Hub detail related-groups lookup + `GroupCatalogRepository` / `animeCatalogDomain.js`; documented in runtime audit. | Define explicit dual identity contract and resolve server-side; preserve existing stored IDs; add cross-system tests. |
| AN-02 | P1 | Kirari tag validation does not fully resolve syntactically valid anime/character IDs against the canonical catalog at upload boundary. | Kirari upload boundary + catalog domain; documented in runtime audit. | Add trusted canonical resolver and reject unknown IDs; tests for valid, unknown, mismatched and provider-specific IDs. |
| AN-03 | P1 | Profile favorite IDs and Anime Library favorite flags remain two persistence representations. | Profile `favoriteAnimeIds` vs `users/{uid}/anime_lists` entries. | Choose authoritative model and perform backward-compatible migration/reconciliation; no client-only mirroring. |
| AN-04 | P1 | Group/Roleplay catalog and Anime Hub catalog are separate repository/provider/cache stacks with different ID semantics. | Flutter AnimeRepository chain vs GroupCatalogRepository → Worker → animeCatalogDomain. | Publish shared identity and normalized data contract; avoid duplicating provider-specific mapping in clients. |
| AN-05 | P2 | Durable stale-cache fallback can display old catalog content during upstream outage; a one-hour TTL does not bound age of fallback content. | FirestoreCachedAnimeRepository stale fallback behavior. | Expose savedAt/age and stale state consistently; show refresh timestamp and retry affordance; define maximum acceptable stale age by surface. |
| AN-06 | P2 | Anime Hub social/list data is server-authoritative and independent from upstream catalog data; a successful catalog load does not prove social panels succeeded. | AnimeHubSocialProvider and two separate Functions domains. | Keep per-panel loading/error/empty/retry states and test partial failure independently. |
| AN-07 | P2 | Community character identity across providers is not fully canonical. | AniList character IDs vs Jikan/MAL character IDs; existing contract audit marks this partial. | Preserve source namespace and implement explicit crosswalk only where evidence exists; never assume numeric equality. |

### Runtime verification items (not asserted as defects)
1. Live Jikan and AniList freshness, rate-limit behaviour, and seasonal completeness.
2. Production deployment parity for Firebase Functions, Firestore indexes/rules, and Cloudflare Worker.
3. Real-device refresh, pagination and stale-cache presentation across online/offline transitions.
4. Whether every current route and every screen's loading/error/retry branch is exercised by current CI. Source-level tests must be enumerated and run in the implementation/acceptance phase.

## 7. Repair backlog for subsequent sessions

1. Lock a canonical anime/character identity contract shared by Anime Hub, Groups/Roleplay and Kirari; provide explicit mapping rather than stripping prefixes.
2. Close server-side Kirari catalog-reference validation.
3. Resolve profile/library favorite dual-source-of-truth with a migration and regression tests.
4. Make stale-cache age observable and define freshness policy per destination; keep stale content distinguishable from fresh success.
5. Audit all active screens for independent loading/error/retry state and route parity, including deep-link and auth-guard behavior.
6. Validate pagination end-to-end for every catalog destination, filter combination, and provider fallback transition.
7. Run full relevant Flutter, Functions, Worker and Firestore Rules suites on the final PR head; verify deployed-service state separately where credentials/permissions permit.

## 8. Evidence and limitations

This audit is based on current `main` source reads for the files listed in §2 and the existing repository audit/contract records, including `ANIME_HUB_CONTRACT_AUDIT.md`, `ANIME_HUB_RUNTIME_AUDIT_2026-12-19.md`, and `ANIME_HUB_DISCOVERY_COMPLETION_REPORT.md`. Historical test counts are not presented as tests run for this audit. No source code was changed in this session; this commit adds the audit document only.

The audit does not claim live API checks, deployed Firebase/Worker parity, real-device acceptance, or full-corpus CI. Those are explicit verification gates rather than assumptions.
