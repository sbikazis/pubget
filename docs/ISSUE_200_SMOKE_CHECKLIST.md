# Issue #200 — Production journey smoke checklist

Scope: restore and prove the core Pubget user journeys before any production-readiness claim.
This checklist complements the automated suite; it does not replace it.

## Safety constraints (non-negotiable)

- Do not upgrade Firebase Storage billing.
- Do not delete, move, or rewrite legacy Firebase Storage objects. Legacy reads must keep working.
- Do not weaken Firestore/Storage rules or expose service-account credentials.
- Do not claim a journey verified until evidence (screenshot / request id / timestamp) is attached.

## Test environment

- Worker: `https://pubget-media.pubget.workers.dev`
- Two short-lived Firebase test accounts: `owner` and `participant`.
- Builds to exercise: Android release (Play Integrity), Web release with the registered reCAPTCHA key,
  and iOS release only if distribution is supported (App Attest / DeviceCheck).
- Keep App Check enforcement off while collecting baseline metrics.

## Coverage matrix

Status values: `pending` until real-device evidence exists; `automated` only means a deterministic unit/widget test exists.

### 1. Group creation

| Item | Existing automated coverage | Manual smoke step | Expected result | Evidence |
| --- | --- | --- | --- | --- |
| Draft submission | `test/features/groups/group_creation_worker_test.dart` — posts to `/groups/create` with Firebase ID token | Create a group as `owner` with name, description and categories | HTTP 200 and a group id is returned | request id + group id |
| Founder state | same suite asserts the returned group model | Open the new group; confirm `owner` is a member with founder role | founder membership visible immediately | screenshot |
| Entitlements | same suite reads entitlements through the Worker | Confirm group entitlements appear in the UI | entitlement records match the response model | screenshot |
| Roleplay reservation | `worker_callables_client_test.dart` covers `reserveRoleplayCharacter` route | Reserve a character during/after creation | reservation is stored and reflected in `reservedGroupCharacters` | group id + character key |
| Failure copy | `group_creation_worker_test.dart` asserts token and outage mapping | Temporarily revoke the test account token and retry | 401 maps to sign-in required, never a false offline banner | screenshot |

**Covered by deterministic test:** `worker/src/groups.test.ts` now asserts that a roleplay creation commits the entitled ceiling, character reservation, idempotency lock, seven roles and achievement event in one Firestore transaction. A Firestore snapshot for the first real creation is still useful evidence.

### 2. Profile editing and identity

| Item | Existing automated coverage | Manual smoke step | Expected result | Evidence |
| --- | --- | --- | --- | --- |
| Editable fields | `test/profile_provider_test.dart` — only `ProfileUpdate` fields are patched | Edit every editable field as `owner` | each field persists after full app restart | before/after screenshots |
| Avatar upload | `test/image_upload_filename_test.dart`, `test/profile_recovery_test.dart` — key survives readback | Upload a `.jpg` whose bytes are actually PNG | accepted; stored key uses the sniffed extension | stored key + image URL |
| Cover upload | **gap** — no dedicated cover test found | Upload/remove a cover image | cover key persists and renders after restart | stored key + screenshot |
| Privacy settings | `profile_provider_test.dart` — public projection only | Flip privacy switches; view profile as `participant` | viewer sees only the public projection | two screenshots |
| Outage mapping | `test/profile_recovery_test.dart` — Worker 5xx is unavailable, not offline | (test suite only, do not force prod outage) | honest "service unavailable" copy | test run link |

### 3. Media upload and display

| Item | Existing automated coverage | Manual smoke step | Expected result | Evidence |
| --- | --- | --- | --- | --- |
| R2 upload scope | `test/r2_media_storage_provider_test.dart` — scope identifiers on proxied uploads | Upload an image in group chat | signed PUT succeeds; key is R2, not Firebase Storage | key + URL |
| Signed read/expiry | same suite | Open the image after expiry window | URL is refreshed and image displays | screenshot |
| Group chat media | `test/chat_media_retry_widget_test.dart` | Send image and short video in a group | upload, thumbnail and playback all work | screenshot |
| Private chat media | `test/private_chat_provider_test.dart` | Repeat in a private chat | same result | screenshot |
| Group cover | gap — see profile cover row | Set group cover | cover renders after restart | screenshot |
| Fan Works media | `test/features/kirari/r2_kirari_source_uploader_test.dart` | Upload a Fan Work image/video | private R2 key persisted; no public bucket | key |
| Stickers / background / audio | `docs/MEDIA_STORAGE_AUDIT_2026-11-17.md` | Exercise one of each | new writes go to R2; legacy objects still read | screenshot |
| Legacy read | `test/legacy_media_resolver_test.dart`, `test/media_reference_legacy_bridge_test.dart` | Open an old Storage-backed image | renders without migration or deletion | screenshot |

**Covered by deterministic test:** `test/r2_media_storage_provider_test.dart` now exercises presign → PUT → resolveUrl with a mock transport. A live-account round-trip is still required as production evidence.

### 4. Chat

| Item | Existing automated coverage | Manual smoke step | Expected result | Evidence |
| --- | --- | --- | --- | --- |
| Group chat write | `test/worker_callables_client_test.dart` — `sendGroupMessage` via Worker | Send/edit/delete/pin/react as `owner`; read as `participant` | all actions succeed and receipts update | message ids |
| Private chat write | same suite | Start a private chat and repeat the actions | same result | chat id |
| Outage classification | `test/chat_failure_classification_test.dart` | (test suite only) | `chat_unavailable`, never `chat_network`, for 5xx | test run link |
| Retry / idempotency | `test/chat_media_retry_widget_test.dart` | Retry a failed media send once | no duplicate message | screenshot |
| Authorization | `group_authority_test.dart`, membership tests | Try a message in a group `participant` was removed from | 403 permission denied | request id |

## Sign-off criteria

Issue #200 may be closed only when:

1. Every `pending` row above has attached evidence from a real device/build.
2. Both known gaps (create-group side effects, live R2 PUT/readback) are either covered by evidence or explicitly reported as unverified.
3. No row produced a false offline diagnosis, a public bucket, a billing upgrade, or a legacy-object deletion.
4. The final report names the exact builds, accounts (test only), timestamps, and any remaining unverified path.

## Verification log

| Date | Build | Account | Journey | Result | Evidence link |
| --- | --- | --- | --- | --- | --- |
| _pending_ | | | | | |
