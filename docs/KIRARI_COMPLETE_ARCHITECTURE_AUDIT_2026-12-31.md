# Kirari — Complete Architecture & Runtime Audit
Date: 2026-12-31
Baseline: `main` at `fe07948a37864d84ff35946c88fa806c317a3e04`
Scope: `docs/PUBGET_MASTER_SPEC.md`, Axis 15 §§15.1–15.20, plus current Flutter, Functions, Worker/R2, Firestore/Storage, routes, integrations, tests and merged Kirari history.

## 1. Audit decision

Kirari is an existing independent product domain. This is not a rebuild-from-zero task. Preserve working code and merged work; repair only verified gaps and regressions.

The audit is source- and CI-based. It does not claim live-device, deployed Firebase Functions, production FFmpeg, deployed-index, or visual acceptance.

## 2. Current architecture inventory

### Flutter
- Domain and repository: `lib/features/kirari/data/kirari_repository.dart`.
- R2 resumable source uploader: `lib/features/kirari/data/r2_kirari_source_uploader.dart`.
- Feed/viewer/comments/Respect/actions: `lib/features/kirari/screens/kirari_feed_page.dart`.
- Gallery editor, metadata, local drafts and pending-upload restore: `lib/features/kirari/screens/kirari_upload_page.dart`.
- Saved reels, creator analytics and moderation pages are under `lib/features/kirari/screens/`.
- Audio page: `lib/features/audio/screens/audio_page.dart`.
- Hashtag page: `lib/features/hashtags/screens/hashtag_page.dart`.
- Home discovery rail: `lib/features/home/screens/home_page.dart`.
- Anime and character rails: `lib/features/anime/screens/anime_details_page.dart` and `anime_character_page.dart`.
- Provider registration: `lib/app/pubget_app.dart`.

### Backend and media
- Domain: `functions/src/kirariDomain.js`.
- FFmpeg pipeline: `functions/src/kirariPipeline.js`.
- Firebase registration and processing trigger: `functions/index.js`.
- Worker callable bridge and route map: `worker/src/callables.ts`.
- Worker R2 multipart, signed playback and private service bridge: `worker/src/index.ts`.
- R2 bucket adapter: `functions/src/r2KirariStorage.js`.
- Kirari Firestore documents/subcollections, upload locks/quotas/keys, audio, moderation queue, appeals, seen ring and interests are separate from legacy Edits.

### Security and indexes
- Firestore rules: `firestore.rules`, Kirari rules around `kirari`, `kirariAudio`, upload locks/quotas/keys, appeals, moderation queue and user-scoped signals.
- Storage rules: `storage.rules`; legacy Firebase Storage Kirari paths are read-only and current source/processed media use private R2 routes.
- Composite query indexes: `firestore.indexes.json`, including creator, anime, character, hashtag, audio, published-state and moderation-state query families.

### Route and integration map
- Canonical `/reel/:id`, `/audio/:id`, `/hashtag/:tag` are parsed in `lib/app/app_router.dart`.
- Legacy scoped reel links redirect to their owning Anime/Character/Profile surface.
- Direct `/kirari/reel/:id` is also parsed.
- Home, Profile, Audio, Hashtag, Anime Details and Anime Character have current Kirari entry points.
- Worker and Functions expose Kirari feed, upload, playback, audio, comments, entity, creator, analytics and moderation callables.
- Existing Edits remains a separate domain; the canonical reel route must preserve its compatibility dispatch.

## 3. Requirement matrix (Axis 15)

Status meanings:
- **PASS (source + tests):** implementation and deterministic tests are present; production/device behavior is still a separate gate.
- **PARTIAL:** a material spec gap or UI/runtime limitation is confirmed.
- **BLOCKED:** the required production path cannot currently be proven or run under the current deployment constraint.
- **UNVERIFIED:** source or runtime evidence is insufficient; do not infer success.

| Spec | Status | Current evidence and confirmed gap |
|---|---|---|
| 15.1 Identity and content | PARTIAL | Independent Kirari domain, gallery-only entry, 3–60s and 500MB constants exist. The live Worker callable constructs the domain with `sourceFallback: true`; fallback trusts the client-provided duration and does not run FFmpeg's actual duration/orientation probe. Production validation is therefore weaker than the full pipeline contract. |
| 15.2 Creation/editor | PARTIAL | Gallery selection, trim, crop/cover, speed, five looks, timed text, volume and metadata are present in `kirari_upload_page.dart`. The fallback rejects non-original edits; full editor output is not available on the current live Worker path. No full device/editor visual acceptance evidence exists. |
| 15.3 Metadata | PARTIAL | Caption, hashtags, anime/character tags, mentions, category, group/event references and audio fields flow through the upload contract. The server currently validates anime/character identifier syntax and metadata consistency but does not resolve every ID against the canonical Anime catalog; syntactically valid nonexistent IDs can be accepted. |
| 15.4 Audio | PARTIAL | Approved reusable audio, original-audio extraction, attribution metadata, signed URLs and audio page exist. The full FFmpeg runtime is unavailable in the current Worker fallback, so selected-track mixing and original-audio extraction are not proven in production. Audio page resolves metadata by loading only the first 50 catalog tracks, rather than fetching the requested audio ID directly; read failures are converted to empty results. |
| 15.5 Unified viewer | PASS (source + tests) | Canonical reel dispatch and a shared Kirari viewer/repository exist; legacy Edits compatibility is retained. Device gesture, long-session memory and route lifecycle evidence is still absent. |
| 15.6 Pubget UI and interactions | PARTIAL | Feed, creator, reactions, save, comments and Respect actions exist. Some visible copy remains hard-coded in English in the feed/comments surfaces despite the Arabic/English copy layer. Visual and RTL/LTR acceptance is not established. |
| 15.7 Comments | PASS (source + tests) | Server-mediated create/reply/like/report/pin, creator marker, pagination and rate limiting are implemented. Sticker keys are validated against the shared catalog. Device-level realtime and failure-state acceptance remains unverified. |
| 15.8 Three feeds | PASS (source + tests) | For You, Following and Trending have separate server paths and ranking/query semantics; tests cover feed differences and cursor behavior. Production data-scale behavior remains unverified. |
| 15.9 Recommendation engine | PARTIAL | Behavioral, content, social, negative-feedback, exploration and diversity signals exist. Ranking is deterministic heuristic, not a trained model. The required user-facing recommendation-profile reset in Settings is absent: no `resetKirari` callable/repository/settings path was found. Bounded scans also fail closed when account relationship sources exceed configured caps. |
| 15.10 Trending | PASS (source + tests) | Server-side velocity score uses time decay and negative-feedback discount rather than lifetime likes alone. Tests cover time decay. |
| 15.11 Hashtags | PARTIAL | Server returns a bounded context containing related hashtags and anime/character aggregates. Current HashtagPage does not render that context or paginate the Kirari feed. Kirari read errors are converted to an empty page, making failure indistinguishable from no content. |
| 15.12 Views and analytics definitions | PASS (source + tests) | Server-owned counters, playback sessions, ≥3-second qualified-view threshold, 95% completion/replay and event/session guards exist. Real-device playback-credit and abuse behavior remain unverified. |
| 15.13 Upload and processing | BLOCKED | R2 multipart path supports the 500MB source contract, persists upload/session metadata and resumes from confirmed parts. However Worker callable wiring sets `sourceFallback: true`; fallback publishes one original/540p object and rejects edits needing rendering. The FFmpeg 360/540/720 renditions, cover generation and audio mix are registered in Firebase Functions, but the Functions deploy workflow is documented to fail open on `BILLING_DISABLED`; a green deploy job is not evidence the function is deployed. This blocks production acceptance. |
| 15.14 Performance | PARTIAL | One next-item prefetch, controller disposal, range-based quality estimate and video cache exist. Current fallback exposes only one rendition; no production rendition ladder, device memory/thermal profile, or long-session profiling evidence exists. |
| 15.15 Cross-system integration | PARTIAL | Profile/Home and Anime/Character rails are present in current main (the old contract audit's claim that Anime/Character rails were missing is stale after PR #252). Canonical routes and Respect integration exist. Rich group/DM reel-card integration is not demonstrated by current source/test evidence and must be traced before implementation. Anime tag canonical resolution remains a known cross-system gap. |
| 15.16 Notifications | PARTIAL | Publish/comment/like/comment-like triggers and canonical reel destinations exist. The inspected Kirari trigger set does not demonstrate all spec event types (for example, mentions and Respect/fan milestones), and full aggregation/deep-context contract coverage is not established. |
| 15.17 Creator analytics | PASS (source + tests) | Dashboard is backed by server-derived aggregates and explicitly marks unavailable metrics rather than fabricating them. Runtime data quality and deployed callable behavior remain unverified. |
| 15.18 State, moderation and rights | PARTIAL | Server transitions, moderation queue, block/mute/not-interested, guest reads, owner appeals and takedown visibility exist. Automated moderation is text-based plus manual review; visual/audio classification is absent. Rights/attribution workflows and deployed moderator operation require further proof. |
| 15.19 Data model and security | PASS (source + CI tests) | Separate collections/subcollections, server-authoritative writes, Firestore/Storage rules and composite indexes exist. Current main CI runs Firestore/Storage emulator tests successfully. Actual deployed indexes/rules and production service identities are not verified by source CI. |
| 15.20 Final acceptance | BLOCKED | The production FFmpeg path is unavailable/unproven, recommendation reset is missing, some UI errors are hidden as empty states, cross-system coverage is incomplete, and device/deployment acceptance has not been established. |

## 4. Confirmed defects and root causes to carry into implementation

1. **Production processing is degraded:** `worker/src/callables.ts` passes `sourceFallback: true` to `createKirariDomain`. `functions/src/kirariDomain.js` fallback publishes source-only/540p and rejects edit/audio processing. The full `kirariPipeline` is registered in `functions/index.js`, but the Functions deploy gate is documented as fail-open on billing-disabled infrastructure. Root cause is runtime/deployment capability, not missing FFmpeg source code.
2. **Anime/character tag validation is incomplete:** upload validation checks identifier syntax and metadata shape but does not resolve each ID against the canonical Anime catalog. Root cause is no server-side catalog resolver at the Kirari upload boundary.
3. **Recommendation reset is missing:** no reset callable or repository/settings action exists despite §15.9.
4. **Hashtag failure is masked:** `lib/features/hashtags/screens/hashtag_page.dart` catches Kirari feed errors and substitutes an empty page; the screen has no independent error/retry state and does not render server-provided hashtag context or paginate Kirari items.
5. **Audio failure/lookup is masked or bounded incorrectly:** `lib/features/audio/screens/audio_page.dart` catches audio/reel lookup failures as empty lists and loads only the first 50 audio tracks to find a requested ID. A valid older track can be absent from that local subset; failures appear as no content.
6. **Localization is inconsistent:** visible strings remain hard-coded in English in some Kirari feed/comment actions while other text uses `KirariCopy`.
7. **Integration gaps need focused tracing:** Anime/Character rails exist now, unlike the older December 9 contract matrix; rich Group/DM reel cards and the complete set of Kirari notification events are not proven.
8. **Production/device proof is missing:** no verified production FFmpeg publish, deployed Firebase index/rules proof, device weak-network/memory/thermal session, or complete editor-to-published media acceptance evidence.

## 5. Existing CI evidence on the audited base

GitHub Actions for the audited main commit `fe07948a37864d84ff35946c88fa806c317a3e04`:
- CI run `52808241879`: completed successfully. Jobs include Flutter analyze/tests, Android debug APK compile, Functions syntax/unit tests, Worker authorization/callables/media tests, Firestore/Storage emulator rules and e2e tests, and Web release build.
- Worker validation run `52808241918`: completed successfully.
- Verify Client run `52808241772`: completed successfully.
- Pubget APK run `52808241815`: completed successfully.
- Firebase Functions deploy run `52808241781`: job is green, but this is not accepted as deployment evidence because the repository's documented deploy workflow treats `BILLING_DISABLED` as a warning/success. Production Functions deployment remains unverified.
- Dedicated `.github/workflows/kirari-ci.yml` exists and includes targeted Flutter analyze, integration, social state, video cache, R2 uploader, analytics, pinned comment, Android build, Functions and Firestore/Storage emulator checks. It is configured for relevant PRs; it was not among the main-push runs listed above.

## 6. Historical PR reconciliation

Previous Kirari work already merged includes PRs #173, #194, #197, #199, #208, #209, #232 and #233. PR #179 is closed without merge and is not treated as merged evidence. The R2 media migration and the December Anime Hub integration work are represented in current main. No open Kirari-specific PR was found before this audit PR was opened. PR #272 is the separate Anime Hub workstream and is not part of this Kirari audit branch.

Do not reimplement merged functionality. Reuse and extend existing contracts.

## 7. Audit conclusion and next implementation order

The architecture audit is complete. Kirari has a substantial existing implementation, but it is **not production-accepted**.

Implementation must address the confirmed gaps in this order:
1. Resolve the production processing runtime and prove real FFmpeg processing, or provide a genuinely equivalent deployed renderer; do not treat the fallback as acceptance.
2. Close server-side canonical Anime/Character metadata resolution.
3. Add recommendation-profile reset end-to-end.
4. Repair Audio/Hashtag lookup, pagination, context and real error/retry states.
5. Complete missing cross-system reel cards and notification event coverage after tracing current consumers.
6. Finish localization and device/performance acceptance.
7. Run the full Kirari CI and production/deployment acceptance matrix on the final PR head.

No feature implementation was performed during this audit. This report is the baseline for the single Kirari implementation PR.

## Session 2 — Backend Architecture, Data & Security Repair

Implementation is recorded on the same branch and PR #273.

### Changes made

- Injected the shared canonical Anime/Character catalog into both Firebase Functions and the Cloudflare Worker Kirari domain. Upload metadata now resolves every Anime and Character ID server-side, persists canonical names rather than client-supplied labels, and rejects a Character that is demonstrably unrelated to the selected Anime.
- Replaced client-supplied mention labels with values resolved from `public_profiles`; nonexistent or unusable public profiles are rejected.
- Added transactional authorization for optional Group and Event references: active account, real group membership, ban/deletion checks, active Event state, and creator/participant access.
- Bound each idempotency key to a SHA-256 fingerprint of its normalized upload payload, preventing a key from silently returning a different upload.
- Made finalize/retry processing claims transactional and idempotent. Source size/type is revalidated on retry; source-byte metadata is committed with the claim.
- Hardened the FFmpeg pipeline with a unique per-invocation lease, lease-checked state transitions, conditional upload-lock release, and guarded publication. A deleted or superseded reel can no longer be resurrected by a late pipeline completion. Audio reuse rights and usage-count updates are revalidated/committed with publication.
- Revalidated reel visibility and block relationships inside interaction/playback transactions, and revalidated the parent reel inside comment creation.
- Aligned moderation authorization with Pubget's staff claims: moderators and admins can review content, read the Kirari queue, and resolve appeals; audio-track publishing remains admin-only.
- Made moderator rejection and approved-appeal restoration explicit legal state-machine transitions; appeal resolution now commits the reel, appeal, and moderation-queue state in one transaction.
- Made invalid-source failure transitions transactional.

### Tests added or expanded

- Canonical metadata forgery, unknown IDs, catalog outage, and mismatched Anime/Character relationship.
- Group membership, Event participation, and restricted-account denial.
- Idempotency payload mismatch.
- Concurrent processing retry claim.
- Pipeline invalid-source lease transition and lock cleanup.
- Moderator permission boundaries and appeal restoration.
- Unknown/illegal state transitions.

### Verification status

The existing Firestore/Storage rules and index model were not weakened or replaced: client writes to Kirari server-owned records remain denied, and sensitive operations continue through authenticated server callables. The full Functions, Worker, Flutter, and emulator CI matrix is required before Session 2 can be marked accepted. At the time of this update, GitHub Actions had created the PR checks but the jobs were still queued; no test pass is claimed here.
