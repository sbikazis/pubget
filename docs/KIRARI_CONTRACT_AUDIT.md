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
| 15.7 | Comments, replies, likes, pinning, creator marker, moderation, rate limits | PASS | Transactional comment actions, bounded pagination, pinned-first projection, report queue and 2-second server rate limit; tests cover pin/report/pagination. Sticker comments are not implemented as a distinct comment type. |
| 15.8 | Three genuinely different feeds | PASS | For You re-ranks with behavioral/content/social signals; Following queries the followed-creator set in bounded chunks; Trending uses server-written decayed velocity. Tests cover cursor and feed differences. |
| 15.9 | Recommendation signals, 70–90/10–30 exploitation, diversity caps, seen ring, cold start, reset | PARTIAL | Ranker consumes watch, skip, replay, completion, negative, content, social, freshness and profile-visit signals. Exploration is clamped to 10–30% and diversity is capped across five dimensions. Bounded scan is 1000 documents and personalization is still heuristic, not a trained model. |
| 15.10 | Trending velocity, not absolute totals | PASS | `trendingScore()` half-life + quality/negative discount with timestamp regression test. |
| 15.11 | Hashtag pages, usage, related tags, anime/character context | PARTIAL | Hashtag feed and canonical page exist and respect block/mute filters. Related-tag counts and anime/character aggregates are not persisted. |
| 15.12 | Impression ≠ View ≠ Qualified View ≠ Completion ≠ Replay; server-safe counters | PASS | Separate server-credited fields, 3-second qualification, 95% completion/replay, unique event IDs and heartbeat-derived time; tests cover forged client counters and superseded sessions. |
| 15.13 | Upload/publish state machine, non-blocking upload, single active upload, 10/day, idempotency, recovery | BLOCKED | State transitions, quota/lock/key transaction and R2 multipart recovery are implemented and tested. However the deployed Worker uses `sourceFallback: true`, publishing one raw 540p object without FFmpeg renditions/cover/audio mixing. Full processing requires a paid/Cloud Run runtime. |
| 15.14 | Adaptive quality, bounded prefetch, controller disposal, cache | PASS(code) | Measured range request, five-minute estimate, one prefetched controller, lifecycle disposal and bounded signed-URL cache. Memory/thermal profiling remains device-bound. |
| 15.15 | Anime Hub, profile, groups/DM cards, Respect integration | PARTIAL | Profile rail, canonical routes, group/event metadata and Respect path exist. Dedicated Kirari rails on anime/character pages and rich group cards are not fully wired. |
| 15.16 | Smart, aggregated notifications with deep context | PASS(code) | Notification triggers use `groupKey` aggregation and canonical `/reel/:id` destinations; tests cover publish/comment/like triggers. |
| 15.17 | Creator analytics without fake numbers | PASS(code) | Server-derived dashboard; unavailable metrics are explicit zero/not-tracked keys rather than fabricated values. |
| 15.18 | Full state machine, takedown, privacy, guest access, drafts, rights | PARTIAL | Guest public access now works. Server-authoritative transitions, moderation queue, block/mute and takedown token revocation exist. The canonical state names `moderation_pending/ready/restricted/removed/archived` remain represented by `status` + `moderationStatus` rather than a single state field, and there is no creator appeal workflow. |
| 15.19 | Independent collections, pagination, indexes, security rules | PASS(code) | Collections, cursors and composite indexes exist; Firestore/Storage rules deny client writes. Deployed indexes/rules are outside this change. |
| 15.20 | Acceptance criteria | PARTIAL | Player-only, chronological-only, primitive comments, fake analytics, blocking upload and duplicate actions are avoided in source. The processing runtime, device acceptance, visual/audio moderation and several cross-surface links remain open, so this is not a production-ready declaration. |

## 3. What was deliberately not claimed

- **No full FFmpeg proof in the Worker path.** The free-plan fallback is a functional availability path, not the locked processing contract.
- **No automated visual/audio moderation or creator appeals.** Automated moderation is still text-only; the admin queue is manual.
- **No device evidence.** Weak-network playback, memory pressure, thermal behavior, long-session controller cleanup and real-device upload recovery remain manual acceptance gates.
- **No deployed configuration proof.** Firestore indexes, Storage/Firestore rules, App Check enforcement, Worker secrets and billing capacity must be verified after deployment.
- **No trained recommendation model.** Ranking is deterministic and server-owned, with explicit ratios and caps.

## 4. Verification log

Local gates executed on this branch:

- `functions`: `node --check src/kirariDomain.js`, `node --check src/kirariPipeline.js` — pass.
- `functions`: `node --test test/kirariDomain.test.js` — 39/39 pass.
- `functions`: `npm test` full unit suite — 694/694 pass.
- Flutter: `flutter test` across the Kirari repository, social state, video cache, analytics, pinned comments and R2 uploader suites — 22/22 pass.
- Flutter: targeted `flutter analyze lib/features/kirari test/kirari_repository_test.dart` — no errors or warnings; 7 pre-existing info-level lints only.
- Worker: `npx vitest@3.2.4 run worker/src/...` could not collect tests on this Windows workstation, including the untouched baseline `worker/src/index.test.ts`. CI remains authoritative for the Worker gate.
- Rules emulator: `npm run test:rules` is blocked locally because firebase-tools requires JDK 21 or newer. CI remains authoritative for Firestore/Storage rules.

Production acceptance remains gated on a runtime that can execute `kirariPipeline` and on device/deployment evidence listed above.
