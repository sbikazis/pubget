# Session 5 — Acceptance Matrix

PR: #272  
Branch: `audit/anime-hub-complete-architecture`

## Automated regression targets

- `test/anime_mapper_test.dart`: Jikan/AniList anime, relation, character, voice-actor and staff mapping; deduplication and positive provider IDs.
- `test/anilist_contract_test.dart`: AniList native anime/character ID lookup and provider variable selection.
- `test/anime_providers_test.dart`: character identity mismatch protection, cast alias search, retryable failures and independent provider state.
- `test/anime_screens_test.dart`: details/cast rendering, character profile availability messaging, report/share-adjacent details UI and layout behavior.
- Repository-wide `flutter analyze` and full Flutter tests.
- Functions, Firestore/Storage rules, Worker, Android and Web CI workflows remain part of the PR's integration matrix.

## Manual/runtime boundaries

Live Jikan/AniList requests and device-specific layout checks are not claimed by source-level tests. Historical unprefixed AniList character favorite IDs remain ambiguous and are intentionally not rewritten without provenance.

## Acceptance status

Implementation is committed. Session 5 is not accepted until the final PR head has a green CI matrix and failures (if any) are fixed on this same branch.
