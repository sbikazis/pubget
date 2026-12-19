# Anime Hub runtime audit — 2026-12-19

## Scope boundary

This work is limited to Anime Hub and systems that directly provide or consume its anime identity/catalog surfaces:

- Anime Hub routes, destination catalogs, search, details, cast, character pages, and localization.
- The Jikan → AniList provider chain, request resilience, memory cache, Firestore cache, and canonical anime identity.
- Anime library, ratings, favorites, reports, social aggregates, callable contracts, Firestore rules, and indexes.
- Direct consumers of anime identity/catalog data: Profile's favorite-anime projection; the group anime/roleplay catalog and character picker; Kirari's anime/character tags and shared reel-viewer entry points.

Unrelated Home, general Groups, Chat, Roleplay, Events, and other product domains are not included unless a concrete Anime Hub integration path is demonstrated. The locked `PUBGET_MASTER_SPEC.md` and `PUBGET_OPERATING_PROMPT.md` remain unchanged authorities.

## Confirmed production defects repaired in this branch

### P0 — Anime Hub catalog provider absent from production dependency injection

`/anime` is registered to `AnimeHubPage`. The page reads `AnimeHubCatalogProvider` during both bootstrap and build. Production DI registered `AnimeHubProvider` and `AnimeListProvider`, but did not register `AnimeHubCatalogProvider`. Existing screen tests manually injected it, so they did not exercise production composition.

**Repair:** register `AnimeHubCatalogProvider` in `PubgetApp`, using the app's canonical `AnimeRepository` and `Analytics`.

### P0 — Anime Character page had no provider and rendered a blank screen

`AnimeCharacterPage` looked up `AnimeCharacterProvider` with an optional provider lookup. The production dependency tree did not register that provider, and the page did not create it locally. The null-provider fallback returned `SizedBox.expand()`, which is an entirely blank page for every character route.

**Repair:** create a page-scoped `AnimeCharacterProvider` from the registered `AnimeRepository` and optional social repository, subscribe the page to its notifications, load the requested character, and dispose the provider with the page. The provider also converts unexpected detail-load exceptions into typed error state. Added widget and provider regression tests that verify character content renders and thrown reads recover on retry.

### P1 — Jikan outage could stall queued catalog requests

The primary Jikan HTTP client left `ResilientAnimeHttpClient.circuitCooldown` at its zero default. A failed host could make queued catalog requests repeatedly wait through the connection timeout before the provider chain reached AniList.

**Repair:** configure both Jikan and AniList clients with a six-second request timeout, zero internal retries (the repository chain owns fallback), and a 20-second circuit cooldown. This bounds the first request to roughly one timeout per provider instead of up to four ten-second attempts per provider, while preserving Jikan-primary/AniList-fallback precedence. No cache or identity semantics change.

### P1 — Custom-list detail could spin forever after a failed read

`AnimeCustomListPage` used `detail == null` as its only loading signal. `AnimeLibraryProvider.loadCustomList` discarded failures, so a thrown or typed repository failure left the detail null and the page spinner permanent. The detail cache also had no per-account/per-request generation guard.

**Repair:** track per-list loading and failures, show a localized retry state, and ignore stale custom-list reads after account changes or newer requests. Added provider tests for thrown detail reads and successful retry.

### P1 — Profile-backed Anime Hub tabs hid failed reads as empty collections

The Anime My page treated failed favorite-character, list, rating, and custom-list reads as empty data. In particular, the custom-list fetch result was discarded by `AnimeLibraryProvider`, while the page displayed the same empty state for both “no items” and “could not load”.

**Repair:** track custom-list loading/failure independently from the main watchlist; treat partial user-panel failures as an error state; load the matching own/public profile when the Anime My page opens; verify the returned profile ID before displaying its favorites; distinguish failed own watchlist reads from empty tabs; and render localized retryable states for profile favorites, favorite characters, custom lists, and ratings. The provider still preserves successfully returned data internally and the UI can retry the relevant read.

### P1 — Anime favorites could leak across an account switch

`AnimeDetailsProvider` is app-scoped and owns the optimistic favorite state while writing through `ProfileRepository` into `OnboardingProvider`. Before this repair, it did not bind favorite IDs to the profile ID, and an in-flight update from the previous account could complete after an account switch and apply the old result to the newly bound onboarding profile.

**Repair:** bind the favorite cache to both auth user ID and loaded profile ID; clear it when either binding changes or the profile does not match the authenticated user. Ignore stale write completions by generation, and do not allow a favorite write until the matching profile is loaded. Regression coverage delays the old account's write, switches to a second account, then proves the old completion cannot overwrite the second account's favorite IDs.

### P1 — Cast provider could strand the view-all cast page after a thrown read

The cast page owns its provider, but `AnimeCastProvider.load` awaited `getCharacters` without catching unexpected exceptions. A thrown adapter error bypassed the provider's failure-state transition and left the cast page loading.

**Repair:** map thrown errors to typed failures and make retry awaitable. Regression coverage forces a thrown cast read, then verifies a retry reaches a successful empty state instead of remaining loading.

### P1 — Aggregated Anime Search could retain stale results or throw unhandled errors

The optional discovery strip in Anime Search kept its previous query's hits when the query became too short, and an unexpected `HomeRepository.search` exception escaped the widget's async loader. This could show results for the wrong query or produce an unhandled async error.

**Repair:** clear the strip for short queries, preserve current Anime Hub results if discovery is unavailable, and contain unexpected discovery exceptions without blocking the primary anime search.

### P1 — Anime detail related-content panels could remain loading forever

The Anime Details page loads anime-linked Groups, Events, and Edits/Reels independently. The Event and Reel panels set their loading flags before awaiting repository calls, but did not use `try/finally`; a thrown exception left the spinner active indefinitely. All three integrations also collapsed returned failures into empty lists, hiding the difference between “no related content” and “could not load.”

**Repair:** each related-content request now catches unexpected exceptions, preserves typed repository failures, clears loading in `finally`, and renders a localized retryable error state. Regression coverage injects throwing Group/Event/Edits adapters and verifies all three panels leave loading and expose retry.

### P1 — View-all cast route was not registered or parsed

The details page's `AnimeLinks.castPath` generates `/anime/cast?animeId=<id>`. The router had no cast case, so the generic `/anime/<segment>` fallback interpreted `cast` as an anime ID and routed to the details page. The app did not import or register `AnimeCastPage`, despite the Phase 3 completion report claiming that route had been added.

**Repair:** parse `/anime/cast` using the required `animeId`, register `AnimeCastPage`, and add route parser + production route-parity regression coverage.

### P1 — Group anime/character pickers could strand loading after thrown catalog errors

The create/join group anime and character pickers are direct consumers of the anime catalog. Their `GroupCatalogProvider` awaited `browseAnime` and `browseCharacters` without a provider-level exception boundary. The Firebase Worker repository normally converts errors to `Result`, but an unexpected adapter/runtime exception bypassed that contract and left the picker in loading; failed pagination could also leave its loading-more flag set.

**Repair:** guard both catalog calls with the repository's typed `catalogFailure` mapper. The existing state machine now receives a normal failure result, exits loading, preserves existing pages on pagination failure, and allows retry. Added tests for initial anime search, character search, and pagination recovery.

### P2 — Independent Anime Hub panels were loaded serially

The Hub, Anime Details, Anime Character, and Anime My pages awaited independent catalog/social/profile/library requests one after another. A slow optional panel could delay the start of unrelated data loads even when the primary screen had enough information to render.

**Repair:** start independent requests concurrently while preserving each provider's own loading/error state. The landing catalog and community panels, anime details and connected sections, character profile/discussion, and profile/library collections no longer wait on one another.

## Documentation reconciliation

- `ANIME_HUB_REBUILD_CONTRACT.md` remains the authoritative data-layer contract.
- The 2026-12-06 contract audit is an evidence snapshot, not a guarantee that all current production wiring remains correct.
- `ANIME_HUB_FINAL_COMPLETION_REPORT.md` says `anime_hub_page.dart` is dead code. That statement is stale: current production routing actively maps `/anime` to `AnimeHubPage`.
- Historical completion reports explicitly leave the full Flutter corpus and live-device behavior unverified. Those limits are not re-labelled as passes.

## Direct integration surfaces to keep in scope

1. Profile favorites: Anime Details reads/writes the profile's canonical `favoriteAnimeIds`; the documented dual-source limitation with Anime Library must remain visible, not silently "fixed" by a schema change.
2. Group anime/roleplay selection: the group wizard/picker uses `GroupCatalogRepository` and Worker catalog callables for anime and character search. This is a separate adapter from the main AnimeRepository and needs its own route → provider → Worker → backend verification where it affects selecting an anime or its cast.
3. Kirari: Anime/character tagging and the shared reel viewer are integration points. The Anime Hub must not introduce a second video player or violate the no-streaming contract.
4. Group creation/join: the anime picker and roleplay-character picker use the Worker-backed catalog adapter; this branch hardens their loading/retry state without changing general group creation or membership behavior.

## Known cross-system identity gaps requiring a deliberate follow-up

These were found while tracing the Profile, Group Catalog, and Kirari integrations. They are not silently rewritten in this runtime PR because doing so without a canonical-ID migration would risk breaking existing group data.

- **Group catalog IDs / related groups:** the server catalog returns provider-namespaced IDs such as `jikan:<id>` / `anilist:<id>`, and `CatalogAnime.toAnime()` preserves that server ID for group storage and character lookup. The Anime Hub rebuild contract instead uses canonical MAL IDs when available (or the AniList native ID fallback). Confirmed consequence: `AnimeDetailsPage` calls `listGroupsByAnime(canonicalId)`, while `FirebaseGroupRepository.listGroupsByAnime` performs an exact `groups.animeId == id` query; groups created through the picker store namespaced IDs, so the related-groups panel can be empty even when matching groups exist. A future bridge must preserve the server key and add an explicit Anime Hub canonical ID (or resolve the provider ID server-side); do not strip prefixes or rewrite existing group records.
- **Kirari tag verification:** the Flutter upload picker uses the canonical `AnimeRepository`, but the Functions upload boundary currently validates anime/character ID syntax and metadata consistency rather than resolving each ID against the canonical catalog. This can permit a syntactically valid but nonexistent tag. Close this with an explicit server-side canonical-ID resolver and tests once the Group/Kirari ID contract is agreed; do not invent a mapping inside this runtime repair.
- **Profile favorites vs Anime Library:** the documented dual-source behavior remains as-is. The runtime repair fixes stale account binding and failed reads but does not merge the two persistence models or alter profile schema.

## Verification policy

- Run focused Flutter analysis and tests for every changed route/DI path, then the Anime Hub-related suites and CI.
- Verify Functions/Worker/rules/index contracts only when their files are changed or a direct defect is demonstrated.
- No live-device test is required as a hand-off; deterministic tests and CI are the preferred gates.
- Do not claim visual acceptance, production deployment, or a fully repaired app from a successful compile.
- No changes to Firebase billing tier, production data, or security rules are authorized by this task.

## Current branch

Branch: `feature/16-anime-hub-runtime-repair`.

The branch contains only Anime Hub production wiring, upstream fail-fast resilience, cast-route registration/parsing, Anime Hub community/library exception recovery, directly linked Groups/Events/Reels panel recovery, group anime/character picker recovery, profile favorite account-switch isolation, Anime My page profile collection error states, custom-list detail recovery, character page provider/route recovery, cast provider recovery, search fallback safety, concurrent page loading, focused regression tests, and this audit note. It does not include general Home, Groups, Roleplay, or Search repairs.
