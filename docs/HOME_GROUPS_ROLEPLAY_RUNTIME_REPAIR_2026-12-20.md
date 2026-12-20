# Home, Groups, and Roleplay runtime recovery — 2026-12-20

Status: implementation expanded; PR #253 remains draft while CI is pending.
Branch: `fix/home-groups-roleplay-runtime-recovery`.
Authority: `docs/PUBGET_MASTER_SPEC.md` axes 02, 05, 07, 08, 09, 11, 18, 23, 24, 25, 26; the Master Spec wins over historical audit snapshots.

## Confirmed defects

### Home and connected feeds
- Home account changes could retain another account's discovery state; thrown section/ranked reads could strand loading.
- Events and Fan Works provider exceptions could leave loading states unresolved, and failed reads could appear as empty success.
- The second pinned Home surface requested global Trending instead of authenticated Kirari `forYou`; retry was not exposed.
- The public recent-events query included `ARCHIVED` although Firestore rules hide archived events from non-creators.
- The current-season anime surface existed in the provider inventory but was not wired into the rendered Home section list.

### Groups, membership, and creation
- Group detail loads used unguarded `Future.wait`; thrown reads/actions and stream setup/termination failures could leave the route loading.
- Group and member-provider responses could overwrite a newer group route. Group-member roster, request, role, ban, history and moderation operations did not consistently contain thrown exceptions.
- A shared member-provider request generation allowed unrelated council tabs to cancel each other's loads; group-scoped member data could survive a group switch.
- Reserved-character lookup failures were flattened to an empty list, allowing the join UI to present an incomplete roster as available.
- The create wizard hard-coded `isSearchable: true`, so users could not create a private/unlisted group even though the settings screen supported hiding a group from search.
- Create/join/approval mutations had retry edges: a committed action followed by a lost response could be reported as failure or replay non-critical side effects.
- Character reservations trusted client-supplied name/image data and did not prove that the selected ID existed in the canonical catalog or belonged to the linked anime family.
- Replacing/leaving a character could delete a reservation document without verifying that the document belonged to that member.

### Roleplay identity
- Group messages persisted the roleplay name/avatar and rank, but not the original account identity in a separately visible field.

## Changes in this branch

- Home resets account-scoped state on account changes, ignores stale responses, maps thrown section/ranked reads to recoverable errors, and contains non-critical feed-prefetch failures.
- Home Events and Fan Works contain thrown reads, preserve visible content after failed pagination, and expose retryable error/offline states.
- Home's pinned Kirari surface now requests authenticated `forYou`; it has a retry path. Current-season anime is now rendered through the Anime Hub provider as a lazy Home section. Other ranked Home surfaces remain connected to their existing providers.
- The public recent-events query now requests only `ENDED`. Firestore rules tests cover Home event/Fan Work list filters and archived-event denial. No Firestore or Storage rule was weakened or changed.
- Group details, create/join/settings/promotion/leave, and joined-group streams contain thrown failures and ignore stale route responses. Member kick/ban/ownership-transfer and join-request decisions now refresh the active GroupProvider snapshot so counts and founder permissions do not remain stale behind the Council route.
- Group member/request/role/ban/history reads and invite/moderation actions return typed failures, reset group-scoped state, and use independent request generations. Deferred route loads stop if their screen is disposed.
- Group Catalog contains thrown anime/character reads and pagination errors while retaining existing rows. The join flow refuses to continue when reserved-character data could not be loaded.
- The create wizard now persists and exposes the existing `isSearchable` setting, allowing a group to be hidden from Search/Discover at creation as well as later in settings.
- Roleplay character IDs are resolved server-side through the canonical Anime Catalog. Anime-bound groups additionally verify that the selected character belongs to the linked anime family; client-supplied display names and image URLs are not trusted.
- Reservation switching, member removal and leave now delete a character reservation only when its `reservedByUid` matches the member being changed/removed.
- Group create idempotency is checked before expensive catalog work; a committed creation is returned on retry, and a dangling lock fails safely rather than creating a second group. Direct join, acceptance and rejection retries are no-op successes when their corresponding mutation already committed. Achievement evaluation is best-effort and cannot turn a committed group mutation into an apparent failure.
- Join-request acceptance/rejection triggers persist notifications; resubmitting a rejected request produces a new pending transition and notification.
- Newly sent group messages store the original account display name/avatar alongside the roleplay identity. The bubble shows the account name beneath a different character name; tapping the message avatar opens the sender's account profile.
- Regression tests cover Home account switching and thrown reads; Events/Fan Works feed failures; group loads/actions/streams; member roster/request/action failures; catalog and reservation failures; canonical character scope; create/join/decision idempotency; and Roleplay stale loads/context/catalog/reservation failures.

## Remaining verified gaps / decisions

- **Roleplay duplicate policy (§7.3/§11):** reservations remain exclusive. The Master Spec allows the founder to permit duplicate character use according to group policy; no such setting or multi-holder reservation schema exists yet.
- **Historical chat messages (§9/§11/§18):** messages written before `senderAccountName` was added do not have the original account identity backfilled. New messages are covered; legacy-message migration/fallback remains.
- **Group schema (§24):** the Master Spec names top-level `group_members`, `group_requests`, and `group_messages`; live client, Worker/Functions and rules use `groups/{groupId}/members|requests|messages`. This is a schema-level divergence. No destructive migration or rules rewrite is included.
- **Disband recovery:** `groupDisband` marks `deletionPending`, deletes R2, writes stable-ID notifications, then recursively deletes Firestore. A persistent failure can leave a blocked group; structured cleanup-stage logs and an orphan/retry detector from `SECURITY_AUDIT_REPORT.md` remain outstanding.
- **Privacy scope:** the new `isSearchable` control hides groups from Search/Discover; it does not create a separate encrypted/private-data model. Access still follows join policy and membership rules.
- Historical audit/state documents contain stale claims about Home ordering and mock Roleplay data. They were not treated as current source evidence.

## Verification and limits

- PR #253 remains draft. At the latest checked head, GitHub Actions had created CI, Verify Client, Kirari CI, Android/Flutter build and hosting jobs, but the jobs were queued; no green result is claimed.
- Local test execution was unavailable in this session because the execution environment could not reach GitHub. The repository CI is the verification gate.
- The latest disband recovery implementation and its new Vitest regression test have been committed to the PR branch; CI has not yet returned a result for these commits, so the test is not claimed as passed.
- No device run, screenshot-based visual acceptance, live Firebase/Worker deployment, production-data test, or release APK is claimed.
- Do not merge until Functions syntax/unit tests, Firestore/Storage rules tests, Flutter analyze/tests, Android build, Worker tests, and web build pass. No package was added and no `lib_legacy/` file was changed.
