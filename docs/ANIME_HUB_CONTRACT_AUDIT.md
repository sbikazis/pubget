# Anime Hub contract audit — 2026-12-06

Scope: `docs/ANIME_HUB_REBUILD_CONTRACT.md`, audited on branch
`feat/anime-hub-full-conformance` (from `origin/main` after PR #222).
Verdict labels: **PASS** (code + evidence), **PASS (code)** (code path verified,
no dedicated test), **PARTIAL** (behaviour present with a documented limit),
**N/A** (contract explicitly excludes it).

## Summary

Every prescriptive clause has an implementation and an evidence path after this
change. No new dependency was introduced. Three remaining limitations are
intentional and documented below: cross-provider character identity, the dual
anime-favorite source of truth, and live-device proof.

## Clause matrix

| Clause | Verdict | Evidence |
| --- | --- | --- |
| §1–2 scope/definitions | PASS | Contract-only clauses. |
| §3 repository chain | PASS | `lib/app/pubget_app.dart`: `FirestoreCachedAnimeRepository → CachedAnimeRepository → ProviderChainAnimeRepository → Jikan + AniList`; `test/provider_chain_anime_repository_test.dart`. |
| §4 canonical identity | PASS for new records; legacy migration boundary documented | Jikan keeps `mal_id`; AniList maps `idMal` first and now namespaces native-only IDs as `anilist:<id>` to prevent numeric collisions. Detail/character/staff and summary lookups honor the namespace. Legacy unprefixed native IDs remain MAL-first because their original provider provenance is not stored. `test/anilist_contract_test.dart` covers both paths. |
| §5 provider precedence | PASS (source + regression coverage added) | Transient failures fall through; permanent MAL not-found does not; explicitly namespaced AniList-native IDs may fall through on Jikan not-found. All-provider failure now reports `unavailable`, and the last failure is preserved. `test/provider_chain_anime_repository_test.dart`. |
| §6 provider status | PASS (source + regression coverage added) | A shared notifier is retained. `primary`/`secondary` are only set after successful data; `unavailable` is used when no provider returned data. The UI still renders the backup hint only for a successful secondary response. |
| §7 freshness / Rule 12 | PASS | Codec forces `fromCache` on durable decode (`data/anime_cache_codec.dart`); memory tier marks cached and expired serves (`repositories/cached_anime_repository.dart`); `test/anime_cache_test.dart`. |
| §8 durable layout | PASS | `users/{uid}/anime_cache/{base64Url(key)}` with `payload/savedAt/expiresAt`; best-effort unawaited write; durable read only after inner failure (`repositories/firestore_cached_anime_repository.dart`). |
| §9 memory cache | PASS | TTL + in-flight dedupe; `test/anime_cache_test.dart`. |
| §10 Jikan mapping | PASS; malformed collection envelope guarded | Jikan page/list adapters now reject non-list data and non-empty pages where every record is invalid instead of returning empty success. `test/anime_repository_test.dart`. |
| §11 AniList mapping | PASS; malformed page envelope guarded | AniList pages require a valid Page/pageInfo/media shape and reject non-empty pages where every record is invalid. Native-only IDs are namespaced. `test/anilist_contract_test.dart`. |
| §12 field manifest | PASS | `AniListAnimeRepository.mediaFields` includes `id`, `idMal`, `productionCompanies` and relation `idMal`; summaries and character queries now use the same manifest / request animeography. `test/anilist_contract_test.dart` asserts the query text. |
| §13 rating / age rating | PASS (code) | `isAdult` → `R+` → adult filter bucket (`anilist_mapper.dart`, `models/anime_models.dart`). |
| §14 localization | PASS | All new copy goes through `anime_mapping.dart` → `AnimeCopy`; unknown keys pass through (`test/anime_l10n_test.dart`). |
| §15 error taxonomy | PASS | `animeHttpFailure` / `animeFailureFromError` map 404/429/5xx/timeout/offline/malformed; mapper throws now classified as `MalformedDataError` in AniList summaries. `test/anime_repository_test.dart`, `test/anilist_contract_test.dart`. |
| §16 pagination | PASS | 1-based pages, `hasNextPage` drives load-more, mappers dedupe; `AnimePaginatedList` auto-fills short pages and guards in-flight loads; `test/anime_pagination_test.dart`. |
| §17 batch summaries | PASS | Chunked, deduped, partial results retained, first failure only when nothing collected; both id spaces requested. `test/anilist_contract_test.dart`. |
| §18 characters/favorites | PARTIAL | Character fields map id/name/role/favorites/image/voice actors/animeography; `setCharacterFavorite` is idempotent via callable. Cross-provider character identity remains a documented limitation (AniList exposes no MAL character id). |
| §19 community/library keys | PASS | Canonical id used by library, ratings, lists and community stores (`functions/src/animeListsDomain.js`, `animeHubDomain.js`). |
| §20 backend callables | PASS | `onCall` in `us-central1`, `uid()` auth guard, validation before writes, cooldown in both domains. New `LIST_WRITE_COOLDOWN_MS` + `animeListRate` covers all eight list write callables; `functions/test/animeListsDomain.test.js`, `functions/test/animeHubDomain.test.js`. |
| §21 aggregate writers | PASS | `anime_stats` recompute + writers in list/hub domains; `character_stats.favoritesCount`; `character_stats.discussionCount` now incremented/decremented by `postCharacterDiscussion`/delete. Tests: `animeStats.test.js`, `animeListsDomain.test.js`, `animeHubDomain.test.js`. |
| §22 Firestore rules | PASS | Client bypass of review reports closed (`allow write: if false`), `animeListRate` server-only, aggregate paths closed; `functions/test/firestore.rules.test.js`. |
| §23 indexes | PASS (code) | `firestore.indexes.json:791-816` backs the anime compound queries; single-field `in` batch needs no composite index. |
| §24 offline | PARTIAL | Offline+cache → `fromCache` banners; offline without cache → typed failure. Durable reads are capped at 8 s and only run after a full inner miss; writes are never awaited. Live-device proof still outstanding. |
| §25 non-goals | PASS | No new dependency, seed data, schema migration or unrelated redesign in this change. |
| §26 invariants | PASS | Covered by the clauses above and their tests. |
| §27 verification | PASS | `flutter analyze` clean on all changed Dart scopes; focused Dart suite and backend suites executed locally; unrun checks are listed below. |
| §28 governance | PASS | The contract already specifies the restored chain, status exposure, full cache keys and canonical identity; no semantic rewrite was needed. |
| §29 search/filter | PASS | `AnimeSearchFilter.cacheKey` shared by both cache tiers; all constraints forwarded; `test/anime_filter_cache_key_test.dart`, `test/anime_providers_test.dart`. |
| §30 Prompt 02 non-goals | PASS | Batched stats via `getAnimeCommunityStats`; no per-card live scoring. |
| §31 details/characters | PARTIAL | Real provider data only; no player/streaming surface; independent section loading; report reasons shared and payload `{animeId, category, detail}`; scrollable tab content. Dual anime-favorite source intentionally unchanged. |
| §32 Prompt 03 non-goals | PASS | No new dependencies, fabricated data or broadcasting surface. |
| §33 final integration | PASS | Batch limit 10/chunk and 30 ids, absent-not-zero, deduped in-flight cache; `AnimePaginatedList` fills stats after frame; `test/animeHubDomain.test.js`, `functions/test/firestore.rules.test.js`. |

## Fixes made in this audit

1. AniList summary/staff/character/detail requests now resolve both canonical id spaces; full `mediaFields` manifest used everywhere.
2. AniList mapper/decode failures classified through `animeFailureFromError`.
3. AniList character queries request animeography media nodes.
4. Provider fallback state shared with the UI and shown through localized copy.
5. Server-side cooldown added to all anime list write callables, with a closed Firestore rate path.
6. `character_stats.discussionCount` now has a server writer.
7. Direct client writes to review reports blocked in Firestore rules.

## Not run in this environment

- Firestore emulator-backed rules suite in CI (local full-suite command was run; CI remains authoritative).
- Real-device journey smoke tests from `docs/ISSUE_200_SMOKE_CHECKLIST.md`; they still require two test accounts and a release build.
- Production deploy / live provider calls with authenticated accounts.
