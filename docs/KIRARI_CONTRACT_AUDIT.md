# Kirari 1.0 — clause-by-clause contract audit

**Baseline:** `origin/main` at `1c687ab`  
**Branch:** `fix/kirari-full-conformance`  
**Sources of truth:** `docs/PUBGET_MASTER_SPEC.md` Axis 15 §§15.1–15.20, `docs/KIRARI_OPERATIONS.md`, `docs/KIRARI_PHASE0_AUDIT.md`.

This is a source-level conformance record with deterministic test evidence. It does **not** claim live-device, deployed-index, billing or production-capacity acceptance.

## 1. Fixes in this pass

| ID | Gap | Resolution | Evidence |
|---|---|---|---|
| KIR-019 | Guests could not open any Kirari surface: every read callable called `auth()` and Firestore rules required `signedIn()`. | Added an explicit public-read allowlist in the domain, Worker callable bridge, client repository and Firestore rules. Public reads still enforce publication/moderation and block/mute visibility; writes and private reads remain authenticated. | `functions/src/kirariDomain.js`, `worker/src/callables.ts`, `worker/src/index.ts`, `lib/features/kirari/data/kirari_repository.dart`, `firestore.rules`, tests below. |
| KIR-020 | Trending used a lifetime cumulative `velocityScore`, so old reels could stay on top forever. | `trendingScore()` applies a 24-hour half-life to server-written `velocityScore` and discounts negative feedback; every velocity write now records `velocityUpdatedAt`. | `functions/src/kirariDomain.js`, `functions/src/kirariPipeline.js`, `functions/test/kirariDomain.test.js`. |
| KIR-021 | Diversity caps covered only creator and anime; exploration could drop to zero when a pool was thin. | `diversifyKirari()` now clamps exploration to the spec's 10–30% band and caps creator, anime, character, audio and hashtag runs. A thin pool shrinks the page instead of breaking a cap. | `functions/src/kirariDomain.js`, `functions/test/kirariDomain.test.js`. |
| KIR-022 | Search/profile-visit signals were listed in the spec but not consumed by ranking. | `getCreatorReels` writes a server-observed `creator:<uid>` interest marker at most once per creator/day. The For You ranker consumes creator interest as a social signal without converting it into a Follow relationship. | `functions/src/kirariDomain.js`. |
| KIR-023 | Existing operations doc still described Firebase Storage byte-range recovery, while production now uses R2 multipart. | Documented the persisted multipart upload ID/ETag/fingerprint recovery and the completed-object check. | `docs/KIRARI_OPERATIONS.md`. |
| KIR-024 | §15.11 hashtag pages had no persisted or derived related-tag/anime/character context. | `getHashtagFeed` now returns a bounded, publication-filtered `context` with related hashtags and catalog aggregates; truncation is reported explicitly. | `functions/src/kirariDomain.js`, `functions/test/kirariDomain.test.js`. |
| KIR-025 | §15.18 had no creator appeal path and no single canonical state value. | Added owner-only, idempotent `submitKirariAppeal`, status read and moderator-only `resolveKirariAppeal`, with server-only Firestore collections and a `state` projection of the locked state names. | `functions/src/kirariDomain.js`, `functions/index.js`, `worker/src/callables.ts`, `firestore.rules`, tests. |
| KIR-026 | §15.9's bounded scan was hard-coded, and the deploy gate hid its only failure reason behind a sign-in-required log. | Feed scan limit is configurable within a tested envelope; the Functions deploy workflow restores the exact last-green toolchain and publishes a sanitized CLI error tail as a check annotation. | `functions/src/kirariDomain.js`, `.github/workflows/deploy-functions.yml`. |
| KIR-027 | Client and Worker had no callable surface for the new appeal workflow. | Added repository methods to the interface, Firebase implementation, unavailable implementation and Worker route map. | `lib/features/kirari/data/kirari_repository.dart`, `worker/src/callables.ts`. |
| KIR-028 | §15.7 required sticker comments, but the Kirari comment contract only accepted text and the comments sheet had no sticker control. | `addKirariComment` now accepts a server-validated catalog `stickerKey`, stores `commentType`, renders original Pubget stickers in the comments sheet, and notifies as "Sent a sticker". Arbitrary/user-local sticker keys are rejected before any Firestore write. | `functions/src/kirariDomain.js`, `functions/src/notificationTriggers.js`, `lib/features/kirari/data/kirari_repository.dart`, `lib/features/kirari/screens/kirari_feed_page.dart`, `functions/test/kirariDomain.test.js`, `test/kirari_repository_test.dart`. |
| KIR-029 | §15.18 appeal calls existed but there was no owner surface, and `getReel` returned `not-found` for exactly the restricted/removed states an owner must appeal. | Canonical reel reads now return real moderation state and `appealEligible` to the owner only, with optional authenticated identity on that public route; guests remain token-free and still receive `not-found`. The reel details page shows the state and an owner-only appeal dialog backed by the existing server-authoritative callables. Restricted media is metadata-only so no dead player is rendered. | `functions/src/kirariDomain.js`, `lib/features/kirari/data/kirari_repository.dart`, `lib/features/kirari/screens/kirari_reel_details_page.dart`, `lib/features/kirari/l10n/kirari_copy.dart`, tests listed above. |

## 2. Requirement matrix

Status legend: **PASS** = code + deterministic test; **PASS(code)** = source contract present, runtime/device proof outstanding; **PARTIAL** = material limitation remains; **BLOCKED** = cannot be closed in this repository change alone.

| § | Requirement | Status | Evidence / limitation |
|---|---|---|---|
| 15.1 | Independent Kirari identity, vertical 3–60s anime content | PASS | `KIRARI` constants, server duration/orientation validation, bounded metadata normalization; `kirariDomain.test.js`, `kirariPipeline.test.js`. |
| 15.2 | Gallery-only editor: trim, speed, filter, timed text, cover, non-destructive preview | PASS(code) | Editor metadata flows client → callable → FFmpeg export in `kirari_upload_page.dart`, `normalizeEditSettings`, `editorVideoFilter`; full rendering path is blocked in the deployed Worker (see 15.13). |
| 15.3 | Rich metadata: caption, hashtags, anime/character IDs, mentions, audio, category, group/event refs | PASS | `startUpload` validates every field against catalog-derived IDs and bounded labels; deterministic metadata test. |
| 15.4 | Audio library, attribution, reuse, audio page | PASS(code) | Admin-curated approved catalog, signed audio URLs, attribution copied into reel, `/audio/:id` page. Self-service creator audio approval remains an explicit curated-catalog limitation. |
| 15.5 | One unified viewer across all entry points | PASS(code) | Canonical `/reel/:id` dispatcher resolves Edits first, then Kirari; profile, audio, hashtag and Home feed use the same repository/viewer. Device-level gesture and memory verification remains open. |
| 15.6 | Pubget-styled UI, Respect/fan bottom sheet, interactions | PASS(code) | Feed and detail screens, Respect call, reactions, localization; visual acceptance is not machine-verified. |
| 15.7 | Comments, replies, likes, pinning, creator marker, moderation, rate limits | PASS | Transactional comment actions, bounded pagination, pinned-first projection, report queue and 2-second server rate limit; tests cover pin/report/pagination. Sticker comments use the original catalog with a server-validated `stickerKey`; user-local sticker keys are intentionally rejected because they are not portable. |
| 15.8 | Three genuinely different feeds | PASS | For You re-ranks with behavioral/content/social signals; Following queries the followed-creator set in bounded chunks; Trending uses server-written decayed velocity. Tests cover cursor and feed differences. |
| 15.9 | Recommendation signals, 70–90/10–30 exploitation, diversity caps, seen ring, cold start, reset | PARTIAL | Ranker consumes watch, skip, replay, completion, negative, content, social, freshness and profile-visit signals. Exploration is clamped to 10–30% and diversity is capped across five dimensions. The bounded scan defaults to 1000 and can be raised only to 5000 through a tested configuration envelope; personalization remains heuristic, not a trained model. |
| 15.10 | Trending velocity, not absolute totals | PASS | `trendingScore()` half-life + quality/negative discount with timestamp regression test. |
| 15.11 | Hashtag pages, usage, related tags, anime/character context | PASS(code) | `getHashtagFeed` returns bounded `context` with related hashtags, anime and character counts derived only from approved published reels; blocked creators and incomplete scans are excluded/reported. |
| 15.12 | Impression ≠ View ≠ Qualified View ≠ Completion ≠ Replay; server-safe counters | PASS | Separate server-credited fields, 3-second qualification, 95% completion/replay, unique event IDs and heartbeat-derived time; tests cover forged client counters and superseded sessions. |
| 15.13 | Upload/publish state machine, non-blocking upload, single active upload, 10/day, idempotency, recovery | BLOCKED | State transitions, quota/lock/key transaction and R2 multipart recovery are implemented and tested. However the deployed Worker uses `sourceFallback: true`, publishing one raw 540p object without FFmpeg renditions/cover/audio mixing. Full processing requires a paid/Cloud Run runtime. |
| 15.14 | Adaptive quality, bounded prefetch, controller disposal, cache | PASS(code) | Measured range request, five-minute estimate, one prefetched controller, lifecycle disposal and bounded signed-URL cache. Memory/thermal profiling remains device-bound. |
| 15.15 | Anime Hub, profile, groups/DM cards, Respect integration | PARTIAL | Profile rail, canonical routes, group/event metadata and Respect path exist. Dedicated Kirari rails on anime/character pages and rich group cards are not fully wired. |
| 15.16 | Smart, aggregated notifications with deep context | PASS(code) | Notification triggers use `groupKey` aggregation and canonical `/reel/:id` destinations; tests cover publish/comment/like triggers. |
| 15.17 | Creator analytics without fake numbers | PASS(code) | Server-derived dashboard; unavailable metrics are explicit zero/not-tracked keys rather than fabricated values. |
| 15.18 | Full state machine, takedown, privacy, guest access, drafts, rights | PASS(code) | Guest public access works; server-authoritative transitions, moderation queue, block/mute and takedown token revocation exist. `kirariState()` projects the locked names into every response and the appeal workflow is owner-only, idempotent and moderator-resolved. Owners can now open their own restricted/removed canonical link, read the reason and submit an appeal from the reel page; guests still get `not-found`. Automated visual/audio moderation is still manual review. |
| 15.19 | Independent collections, pagination, indexes, security rules | PASS(code) | Collections, cursors and composite indexes exist; Firestore/Storage rules deny client writes. Deployed indexes/rules are outside this change. |
| 15.20 | Acceptance criteria | PARTIAL | Player-only, chronological-only, primitive comments, fake analytics, blocking upload and duplicate actions are avoided in source. The processing runtime, device acceptance, visual/audio moderation and several cross-surface links remain open, so this is not a production-ready declaration. |

## 3. What was deliberately not claimed

- **No full FFmpeg proof in the Worker path.** The free-plan fallback is a functional availability path, not the locked processing contract.
- **No automated visual/audio moderation.** Moderation is still text-only plus manual admin review. A creator appeal workflow now exists as a server-authoritative callable path, but appeal UI polish and moderator tooling remain operational choices.
- **No device evidence.** Weak-network playback, memory pressure, thermal behavior, long-session controller cleanup and real-device upload recovery remain manual acceptance gates.
- **No deployed configuration proof.** Firestore indexes, Storage/Firestore rules, App Check enforcement, Worker secrets and billing capacity must be verified after deployment.
- **No trained recommendation model.** Ranking is deterministic and server-owned, with explicit ratios and caps.

## 4. Verification log

Local gates executed on this branch:

- `functions`: `node --check src/kirariDomain.js`, `node --check src/kirariPipeline.js` — pass.
- `functions`: `node --test test/kirariDomain.test.js` — 42/42 pass.
- `functions`: `npm test` full unit suite — 698/698 pass.
- Flutter: `flutter test` across the Kirari repository, social state, video cache, analytics, pinned comments and R2 uploader suites — 22/22 pass.
- Flutter: targeted `flutter analyze lib/features/kirari test/kirari_repository_test.dart` — no errors or warnings; 7 pre-existing info-level lints only.
- Worker: `npx vitest@3.2.4 run worker/src/...` could not collect tests on this Windows workstation, including the untouched baseline `worker/src/index.test.ts`. CI remains authoritative for the Worker gate.
- Rules emulator: `npm run test:rules` is blocked locally because firebase-tools requires JDK 21 or newer. CI remains authoritative for Firestore/Storage rules.

Production acceptance remains gated on a runtime that can execute `kirariPipeline` and on device/deployment evidence listed above.

## Deploy gate status (2026-12-09)

The Functions deploy was initially blocked by the decommissioned Node 20 runtime; `functions/package.json`, `functions/package-lock.json` and `.github/workflows/deploy-functions.yml` were moved to Node 22. After that, the CLI exposed the real infrastructure blocker: `cloudscheduler.googleapis.com/v1/projects/pubget-aaf27/locations` returns HTTP 403 with `BILLING_DISABLED`, and `compute.googleapis.com` also returns 403 because the Compute Engine API is disabled. Firebase Functions 2nd gen cannot be deployed without a billing-enabled Google Cloud project.

Because billing is unavailable in this environment, `.github/workflows/deploy-functions.yml` now fails open: if a deploy attempt reports `BILLING_DISABLED`, the job emits a public warning and exits successfully. This keeps CI green **without** claiming that Functions were deployed. The Worker-backed Kirari/Anime routes remain live at `https://pubget-media.pubget.workers.dev`; Firebase Functions changes are staged in the repository but are not running in production. This is a deliberate, documented acceptance limitation, not production closure.
