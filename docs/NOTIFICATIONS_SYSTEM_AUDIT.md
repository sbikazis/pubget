# Notifications System — Session 1 Architecture & Full Audit

Audit baseline: `main` immediately after PR #268 was merged (2026-12-28).
Implementation branch: `fix/notifications-system`.
Scope: active Flutter app, Firebase Functions, Worker callable bridge, Firestore rules, FCM token lifecycle, notification producers, and tests.
This is a source audit. It does not claim that deployed Firebase/FCM runtime behavior was exercised.

## 1. Existing architecture

### 1.1 Event-to-inbox flow

1. Domain event occurs in a producer:
   - Firestore triggers in `functions/index.js` call `functions/src/notificationTriggers.js`.
   - Domain services can call `notificationBuilder.build` directly (for example Economy, Fan Works, Mafia, Events/Achievements and related domains).
   - Group role/warning operations write notification documents directly in `functions/src/groupsDomain.js`.
   - Group disband recovery writes notification documents directly in `worker/src/groupDisband.ts` (and a legacy inline path remains in `functions/index.js`).
2. Standard builder writes to `users/{uid}/notifications/{notificationId}` in a Firestore transaction and increments `users/{uid}.unreadNotificationsCount`, plus selected domain counters.
3. If the event is push-worthy, builder queries the `fcmTokens` collection group and sends FCM multicast messages.
4. Flutter `FirebaseNotificationRepository` streams the newest 30 inbox documents and the user unread-counter document; older pages use cursor pagination.
5. `NotificationProvider` merges live first-page updates with loaded older pages, exposes unread counts and actions.
6. `NotificationInboxPage` renders tiles; tap marks read and navigates using the stored destination.
7. `NotificationDeepLinkBinder` handles FCM foreground-open and terminated-launch messages, then routes through `PubgetDeepLink` and `AppNavigation`.

### 1.2 Main files and services

| Layer | Files / services |
|---|---|
| Flutter model | `lib/features/notifications/models/app_notification.dart`, `unread_counts.dart` |
| Flutter contract | `lib/features/notifications/repositories/notification_repository.dart` |
| Flutter implementation | `lib/features/notifications/repositories/firebase_notification_repository.dart`, `unavailable_notification_repository.dart` |
| Flutter state | `lib/features/notifications/providers/notification_provider.dart` |
| Flutter UI and copy | `lib/features/notifications/screens/notification_inbox_page.dart`, `l10n/notification_copy.dart` |
| Push tap routing | `lib/features/notifications/widgets/notification_deep_link_binder.dart`, `lib/core/links/pubget_deep_link.dart`, `lib/app/pubget_app.dart`, `lib/app/app_router.dart` |
| Shared unread display | `UnreadEngine` and its Home / shell consumers |
| Server builder | `functions/src/notificationBuilder.js` |
| Event producers | `functions/src/notificationTriggers.js`, domain modules including `groupsDomain.js`, `economyDomain.js`, `fanWorksDomain.js`, `mafia/mafiaDomain.js`, Events and Achievements |
| Server operations | `functions/src/notificationCallables.js` |
| Function registration | `functions/index.js` |
| Worker bridge | `worker/src/callables.ts`, `worker/src/index.ts`, `worker/src/fcmMessaging.ts` |
| Group cleanup producer | `worker/src/groupDisband.ts` |
| Authorization | `firestore.rules` |
| Existing tests | `functions/test/notificationBuilder.test.js`, `functions/test/notificationTriggers.test.js`, `test/notification_inbox_test.dart`, `test/notification_grouping_test.dart`, Worker callable tests and Firestore rules tests |

## 2. Confirmed defects and gaps

### P0 — Stream errors can leave the inbox in a permanent loading state

Evidence:
- `FirebaseNotificationRepository.getNotifications()` and `watchUnreadCounts()` use `Stream.handleError` callbacks that return a `FailureResult`.
- Dart's `handleError` callback does not convert a stream error into a data event; its return value is ignored.
- `NotificationProvider.open()` waits on `firstPage.future`, which is completed only by a data event. It does not provide `onError` or `onDone` completion handling.
- The subscription listeners also have no explicit error/done handling.

Impact:
- A Firestore stream error may be swallowed without emitting a FailureResult.
- The first-page completer can remain pending and the inbox may stay loading indefinitely.
- Unread-count stream errors may be lost instead of becoming a visible failure.

Required regression coverage:
- Firestore notification stream emits an error before first data.
- Notification stream closes before first data.
- Unread-count stream emits an error.
- Provider exits loading and exposes a typed failure; retry successfully re-subscribes.

### P1 — Multiple notification producers bypass the canonical builder

Confirmed direct-write paths:
- `functions/src/groupsDomain.js`: `warnMember` and manual role-change paths write notification documents inside domain transactions using `buildInboxNotification`, not `notificationBuilder.build`.
- `functions/src/groupsDomain.js`: `enqueueRankNotification` writes a reduced notification shape directly.
- `worker/src/groupDisband.ts`: group-disband notifications are written directly with legacy fields (`title`, `body`, `refId`, `senderId`, `isRead`) rather than the active model contract.
- A legacy group-disband write path also exists in `functions/index.js`.

Impact:
- These paths do not share the builder's counter updates, push policy, grouping, and standard idempotency behavior.
- The reduced auto-rank and legacy disband shapes omit some fields required for correct destination/title/body rendering by the current Flutter model/UI.
- `AppNotification.fromMap` reads `readAt`, `targetId`, `action`, `destination`, and `metadata`; it does not map legacy `isRead`, `refId`, `senderId`, or top-level `title/body`.
- The result can be an inbox tile with a generic title/body or a fallback `/home` destination, and unread badges can undercount direct-write notifications.

Required regression coverage:
- Warning, manual rank change, automatic rank change, and group disband all produce the canonical model shape.
- Each creation updates the global unread count exactly once.
- Each event is idempotent under trigger/Worker retry.
- Each notification renders a localized title/body and opens the intended destination.

### P1 — Grouped notification semantics do not match group-message semantics

Evidence:
- `notificationBuilder.build()` uses `actorIds` to decide whether a grouped event is new.
- For an existing unread group-message notification, a second message from the same sender does not update the document, timestamp, body, or push because the actor is already present.
- `groupCount` is incremented for a new distinct actor, not for every message.
- UI copy labels this field as a count of new group messages.

Impact:
- A burst of messages from one member may leave stale preview content and no refreshed notification activity.
- The displayed message count is actually a distinct-actor count.
- `actorIds` is also an unbounded array for long-lived group/reel aggregation documents.

Required regression coverage:
- Repeated messages from the same sender update the intended aggregate activity without creating duplicate tiles.
- Distinct-actor count and event count have explicitly defined, separate semantics.
- Long-lived aggregation remains bounded and idempotent.

### P1 — Notification type coverage is incomplete and inconsistent

Evidence:
- The active Firestore trigger exports cover group/private messages, join requests/decisions, friend requests/acceptance, Respect, and Kirari publish/comment/like/comment-like.
- Additional producers exist in domain modules and direct-write paths, including warnings/rank changes, economy, Fan Works, Mafia, Events and achievements.
- `PUSH_TYPES` is a deliberate subset; several active types are explicitly inbox-only.
- `NotificationInboxPage` has a finite title/icon/body switch and falls back to generic text for unrecognized types.
- The historical `docs/GAP_AUDIT.md` already records missing first-class types and incomplete route coverage; it is historical evidence, not a substitute for current source.

Impact:
- Some events are not represented consistently across inbox, push, localization, and destination routing.
- Some existing notification types can render generic copy or route to a fallback destination.
- Push policy is not documented as a complete per-type product contract.

Required regression coverage:
- A single notification type registry/matrix defines producer, schema, inbox copy/icon, destination, grouping, push eligibility and privacy filtering.
- Every supported type has model, copy, destination and push-policy tests.
- Unsupported event families are explicitly marked out of scope rather than silently omitted.

### P2 — FCM token lifecycle and push delivery need stronger failure coverage

Evidence:
- Token registration is callable-backed and token refresh is listened to in the repository.
- The async token-refresh callback has no explicit error handling.
- Push delivery uses `sendEachForMulticast`; invalid tokens are removed, but transient/partial failures and delivery accounting need dedicated coverage.
- `unregisterDeviceToken` is called by the legacy/placeholder home sign-out path; no other call site was found in the active code search. The real auth sign-out lifecycle must be checked before changing token ownership behavior.
- The current implementation's success response means FCM accepted the send request, not that the device displayed the notification.

Impact:
- Refresh-registration failures can escape the stream callback without a structured recovery path.
- Token cleanup and sign-out behavior may differ between active auth routes.
- Partial FCM failures are not sufficiently observable/tested.

Required regression coverage:
- Token refresh success/failure, account switch, sign-out, invalid token cleanup, duplicate token ownership, and partial multicast failure.
- Keep FCM acceptance distinct from device receipt/display.

### P2 — Current test coverage does not protect the full contract

Evidence:
- Flutter tests cover retry/pagination and grouped model/UI rendering, but not the real Firebase repository stream error conversion or FCM token lifecycle.
- Builder tests cover deterministic ungrouped idempotency, grouped actor merging, and a small push-type subset; they do not cover FCM send failures, invalid-token deletion, or large recipient/token batches.
- Trigger tests cover selected group/private mute behavior, Kirari events, and Respect; they do not exhaustively validate all exported producer contracts.
- No dedicated notification callable test file was found for mark-read/mark-all-read/token ownership and counter concurrency.
- Rules deny client notification writes and allow self reads; emulator tests need explicit coverage for notification and token subcollections.
- Source inspection cannot prove deployed Functions/Worker/FCM runtime behavior.

Required regression coverage:
- Flutter repository/provider/widget tests.
- Functions builder/trigger/callable tests.
- Worker bridge tests.
- Firestore emulator rules tests.
- CI coverage for all notification-specific suites.

## 3. Authorization and data boundaries

- `users/{uid}/notifications/{notificationId}`: authenticated owner read only; client create/update/delete denied.
- FCM token storage is server-managed through authenticated callables; verify all nested token/owner rules in the final security test matrix.
- Notification writes must remain server-authoritative.
- Every producer must derive recipient IDs from trusted server state, exclude the actor where appropriate, and apply block/mute/membership/visibility rules before delivery.
- Push payloads must contain only routing identifiers and non-sensitive display text; private message content must not leak to unintended recipients or lock-screen surfaces.

## 4. Event-to-notification inventory (source-confirmed)

| Producer family | Current source path | Current status / audit note |
|---|---|---|
| Group message | `notificationTriggers.groupMessage` → `onNewGroupMessage` | Builder-backed; grouped; same-actor update/count semantics need repair |
| Private message | `notificationTriggers.privateMessage` | Builder-backed; grouped; mute filtering exists |
| Group join request / decision | `notificationTriggers.joinRequest/joinDecision` | Builder-backed; push types included |
| Friend request / accepted | `notificationTriggers.friendRequest/friendAccepted` | Builder-backed; push types included |
| Respect received | `notificationTriggers.respectReceived` | Builder-backed; push explicitly enabled |
| Kirari publish/comment/like/comment-like | `notificationTriggers.kirari*` | Builder-backed; explicitly inbox-only; grouping/type coverage needs full contract tests |
| Member warning / manual rank | `groupsDomain.warnMember/changeRole` | Direct transaction writes; bypass builder |
| Automatic rank changes | `enqueueRankNotification` in `groupsDomain.js` | Direct batch write; reduced schema; bypass builder |
| Group disband | `worker/src/groupDisband.ts` and legacy Functions path | Direct legacy-shaped write; bypass builder |
| Economy | `economyDomain.js` | Builder calls exist; push disabled for some events |
| Fan Works | `fanWorksDomain.js` | Builder calls exist; push disabled for interactions |
| Mafia | `mafiaDomain.js` | Builder calls exist; caller swallows builder errors in one helper |
| Events / Achievements | Events domain and achievement event processor | Builder integration exists in source; full event inventory and push/destination tests required |

## 5. Session 1 test plan

| ID | Test area | Required cases | Planned implementation phase |
|---|---|---|---|
| NTF-01 | Firestore stream conversion | data, error-before-data, error-after-data, completion-before-data | Session 2 |
| NTF-02 | Provider lifecycle | open, close, retry, UID switch, no hanging completer, count stream error | Session 2 |
| NTF-03 | Canonical schema | all producer paths map to model fields; legacy records are migrated or safely adapted | Sessions 2–3 |
| NTF-04 | Builder idempotency | duplicate event, concurrent retry, grouped same actor, grouped distinct actors | Session 2 |
| NTF-05 | Aggregation bounds | repeated messages, stable latest activity, bounded actor metadata | Session 2 |
| NTF-06 | Unread counters | create/read/read-all/reopen/concurrent create and read; all producer paths | Session 3 |
| NTF-07 | Producer contracts | recipients, self-exclusion, block/mute, membership, visibility, deleted/invalid targets | Sessions 2 and 6 |
| NTF-08 | Type registry | title/body/icon/localization/destination/grouping/push eligibility for each type | Sessions 4 and 6 |
| NTF-09 | FCM lifecycle | token registration/refresh/unregister/account switch/invalid token/partial send failure | Session 5 |
| NTF-10 | Deep links | foreground, background, terminated, auth-gated, deleted target, malformed/unknown destination | Session 6 |
| NTF-11 | Firestore rules | self-read, cross-user denial, client write denial, token and owner document denial | Session 7 |
| NTF-12 | End-to-end acceptance | real producer → inbox → unread count → push → tap destination | Session 8 |

## 6. External/runtime unknowns that must not be guessed

1. Whether the currently deployed Firebase Functions revision matches the merged `main` source.
2. Whether the Worker callable deployment and Firebase Functions trigger deployment are both current.
3. Real-device FCM delivery behavior for foreground, background and terminated states, including Android notification permission and channel configuration.
4. Production Firestore indexes and query behavior for every active notification path.
5. Exact notification type/recipient contracts for every Events, Games, Mafia, Economy, Fan Works, Anime Hub, Roleplay, Posts, Comments and Likes event; these must be confirmed against their live domain code before adding producers.
6. Whether every active sign-out/account-switch route unregisters or reassigns the current FCM token safely.

These are explicit acceptance tasks, not assumed defects until runtime or source evidence confirms them.

## 7. Session 1 exit verdict

**Architecture mapped: PASS (source-level).**

**Defects confirmed:**
- Stream error conversion does not emit a `FailureResult`; provider can wait forever for its first data event.
- Direct-write producers bypass canonical builder/counters/push/idempotency policy.
- Group-message aggregation counts distinct actors rather than messages and ignores repeated messages by the same sender while unread.
- Type rendering, routing and push coverage are incomplete across producer families.
- FCM refresh and partial-send failure paths lack sufficient structured tests.

**Test plan: PASS (defined above).**

**Runtime/deployment verification: NOT CLAIMED.**

No application code was changed in Session 1. Session 2 will implement and test the stream/provider and builder/aggregation defects in this same PR.


## 8. Session 2 implementation notes (current PR branch)

Implemented in the same PR:
- Grouped notification writes now create a deterministic per-recipient event receipt under the grouped notification. Replaying the same event ID does not increment counters or the grouped event count again.
- `groupCount` now counts distinct event IDs, not distinct actors. Repeated messages/actions from one actor update the aggregate. Actor metadata is capped at 50 IDs.
- Group/private message triggers verify the sender is a current group/chat participant before deriving recipients.
- Friend-request recipients are restricted to the participant set, and the requester must be a participant.
- Conversation mute and Kirari block/mute lookups now fail closed: database lookup failures propagate and cause the trigger to retry rather than sending to a recipient whose privacy state could not be verified.
- Group warning/manual/automatic rank notifications are now generated from the rank-audit trigger through the canonical builder instead of direct notification writes.
- Group-disband notifications now use the canonical client schema and a deterministic transaction that increments the unread count only when the notification is first created.
- Added regression tests for grouped same-actor events/retries, outsider group/private senders, untrusted friend-request actors, and rank-audit recipient routing.

### Remaining Session 2 verification
- GitHub Actions for the current head must pass before this session is marked complete.
- Push transport is still best-effort after the inbox transaction: FCM errors are logged and do not roll back the persisted inbox notification. Durable push retry/outbox and token lifecycle are reserved for the dedicated FCM session; no claim of guaranteed push delivery is made here.
- Runtime deployment behavior is not asserted by source-level tests.


### Safe backend retry coverage added
- Added `functions/src/notificationRetry.js`: bounded exponential retry (maximum five attempts, three by default) around notification creation only. It never replays the domain mutation that generated the event.
- Economy, Fan Works, Mafia and Edit outcome producers now use the shared retry helper; the canonical builder's deterministic IDs/event receipts make repeated attempts idempotent.
- Added unit tests for transient recovery, backoff bounds and exhaustion behavior; included the suite and syntax check in Functions CI.
- FCM delivery remains separately best-effort as recorded above; these retries cover inbox notification creation, not ambiguous push transport outcomes.

## 9. Session 3 — Notification Lifecycle & Database

Implemented on the same PR branch:

- `markRead` remains owner-scoped and transactional. It reads the notification and user counter in the same transaction, and only decrements when the notification exists and is unread. Repeated reads are no-ops.
- `markAllRead` processes bounded pages of up to 400 notification documents. It re-reads every candidate inside the transaction and decrements global and typed unread counters only for documents still unread. Notifications created after a page query are not accidentally marked read.
- Added `deleteNotification` as an authenticated callable. It can address only the caller's own notification path. Deleting an unread item decrements the global counter and its matching group/private/mention counter in the same transaction; deleting a read or missing item does not decrement anything.
- Exposed deletion through the Firebase callable, Worker callable bridge, Flutter repository, provider and inbox tile. Client Firestore notification writes remain denied; the server remains authoritative.
- Inbox queries use `createdAt DESC, documentId DESC`; older pages use the same two-field cursor, so equal timestamps have deterministic pagination order.
- Firestore notification and unread-count stream errors now become typed `FailureResult` data events. Provider stream errors and completion-before-first-data are handled so opening the inbox cannot wait forever.
- Added callable regression tests for idempotent mark-read, mark-all counter/type updates, delete-read/delete-unread behavior, and auth/input validation. Added Flutter provider tests for delete state and stream termination.

### Session 3 consistency notes

- Notification count semantics are per inbox document, not per grouped event. A grouped notification contributes one unread item; reopening it after a new event increments the unread counters once.
- All lifecycle mutations are server transactions against the authenticated user's own notification path. Firestore rules continue to deny client create/update/delete.
- Pagination is stable for equal `createdAt` values because document ID is the explicit secondary order and cursor field.
- CI and all notification lifecycle tests must pass at the current PR head before Session 3 is declared complete.

## 9. Session 4 — Notification Center & UI

Implemented on `fix/notifications-system`:

- Realtime inbox snapshots now replace the prior live window while retaining older pages already fetched. Notifications removed remotely no longer remain as stale live rows.
- First-page stream errors and premature stream completion both complete the provider's open operation; the inbox cannot wait forever for a first result.
- Live notification errors preserve already loaded rows and expose a retry banner rather than replacing real cached content with an empty/error screen.
- Pagination failures are tracked separately from the first-page state. Existing notifications remain visible and older-page loading can be retried.
- Pull-to-refresh re-subscribes to the authoritative Firestore streams.
- Read and delete actions update the visible list after successful repository operations. Unread badge totals remain sourced exclusively from the user-document stream to avoid optimistic double-decrements and counter drift.
- Count stream closure/errors are surfaced instead of silently leaving a stale counter without diagnostics.
- Added bilingual copy for refresh recovery, older-page retry and delete accessibility labels.
- Added provider coverage for live first-page replacement, preserving older pages, count stream updates, stream completion before first data, delete failure, pagination retry, and read-state updates.
- Added widget coverage for the empty and failed inbox states; failure tests assert that real errors are not replaced by sample content.

Acceptance notes:
- Loading exits on stream data, error, or completion.
- Empty, error, offline, loaded, refreshing and loading-more states use the existing shared state system.
- A failed older-page request does not hide previously loaded notifications.
- Badge counts are server-authoritative; the provider does not locally guess cross-domain unread totals.
- CI verification is required before Session 4 is marked complete.


## 10. Session 5 — Push Notifications & FCM

Implemented on the same PR branch:

- FCM token registration now checks the existing permission state first. The app silently re-registers a token only when notification permission is already authorized; the explicit Enable Push action is the only path that requests permission.
- Token refresh registration is installed once, updates the server record for each new token, and catches stream/registration failures without leaking token values. A later authenticated app open re-syncs the current token.
- Server token document IDs now use SHA-256. Registration atomically transfers a token between account owners and removes the previous account's token document. Unregister is authenticated and removes only the caller's token and matching ownership record.
- Signing out attempts token unregistration before Firebase Auth is cleared. A network failure does not trap the user in the account; the next authenticated open re-syncs ownership.
- Invalid/unregistered FCM tokens are removed together with their owner record only when that record still belongs to the same user, preventing cleanup from deleting a newer account's ownership.
- Worker FCM HTTP v1 delivery retries explicit 429/503/504 responses with bounded exponential backoff. Ambiguous network exceptions are not replayed because FCM may already have accepted the message and a retry could create a duplicate.
- Foreground messages surface in an in-app banner. Android background/terminated notification messages use the FCM notification payload and system tray; taps are routed through the existing deep-link binder, including cold-start messages.
- Android creates the declared `pubget_main_channel` at startup and already declares the Android 13 `POST_NOTIFICATIONS` permission.
- Existing notification-event transaction receipts prevent duplicate dispatch when a producer retries the same event. Tests cover token ownership transfer, unregister authorization, token refresh sync on authenticated open, invalid-token cleanup, idempotent push dispatch, transient FCM retries and ambiguous transport failures.

### Session 5 delivery boundary

An FCM HTTP v1 success is recorded only as **accepted by FCM**. It is not treated as proof that Android received, displayed, or that the user saw the notification. Device receipt/display telemetry is not currently implemented, and no real-device delivery claim is made by CI. Background and terminated rendering still require runtime verification on an Android device with notification permission enabled.


## 11. Session 6 — Deep Links & System Integration

Implemented on the same PR branch:

- Notification destinations are now parsed as untrusted input. Only relative in-app routes and HTTPS links on the canonical Pubget Hosting domain are accepted; external hosts, fragments, malformed IDs, duplicate entity query keys and unknown route shapes are rejected.
- Added a route-family contract for known notification types. Group messages, join requests/decisions, rank/warning events, private messages, friend requests/acceptance, Respect, Kirari interactions, Fan Work interactions, game invites/results, achievements, events and economy rewards are checked against their intended destination family.
- Preserved legacy edit/reel highlight links by resolving them to the canonical reel entity while retaining the highlight ID.
- Added canonical routing support for group short links, Store item links, Anime character entities and Kirari reel entities.
- Inbox taps validate both notification type and destination before marking the item read or navigating. Malformed or stale links no longer fall through to the Home page.
- FCM foreground actions and background/terminated notification taps share the same validated resolver. Initial-message lookup failures are contained and cannot block app startup.
- Protected destinations continue through the existing authentication, email-verification, version and onboarding route guard. The router retains a protected pending destination across login/onboarding and restores it only after the guard allows access.
- Existing domain pages remain responsible for checking target existence and membership/visibility at read time; a syntactically valid link is not treated as authorization to read a group, chat, reel, Fan Work or event.
- Added deep-link tests for canonical and legacy routes, route/type mismatch, external hosts, missing/duplicate identifiers, and Anime/Kirari/Fan Work/Event/Group destinations.

### Session 6 source-coverage boundary

Source inspection confirms active notification producers for group/private messages, group join/decision/rank/disband events, friend requests/acceptance, Respect, Kirari publish/comment/reply/like, Fan Work like/comment, Mafia invites, Events and Economy rewards. Home is a landing surface rather than a notification entity target. No active general Posts producer or Anime Hub/Roleplay notification producer was found in the inspected notification source paths; no synthetic notification types or producers were added. Those domains can be added when they expose a real event contract with a verified recipient, visibility rule, entity ID and destination.

### Session 6 acceptance boundary

- Route validation and client-side auth-gate behavior are covered by source-level tests.
- Deleted or inaccessible entities must continue to be rejected by their domain repository/page; this session does not claim a successful live Firestore read for every target.
- FCM foreground/background/terminated navigation still requires runtime device verification. CI cannot prove OS notification presentation or actual delivery.


## Session 7 — Preferences, Security & Reliability

Implemented on the notification branch:

- Added a strict, owner-writable `notificationPreferences` schema to the user document. Supported booleans are `pushEnabled`, `inAppEnabled`, `groups`, `privateMessages`, `social`, `content`, `events`, and `system`; unexpected keys and non-boolean values are rejected by Firestore Rules.
- Added a live Notification Preferences card to Settings. It reads the authenticated user's own document and persists changes to that document; it does not accept a caller-supplied target UID.
- Notification generation now enforces category preferences and separates in-app delivery from push delivery. Push-only delivery uses a deterministic server-written receipt so event retries do not send duplicate pushes when the inbox is disabled.
- Group/private-message text is excluded from OS-level push previews. The push contains a generic message notice; message content remains behind authenticated conversation access.
- Added per-user/per-action callable rate limits: mark-read 120/min, mark-all-read 5/min, delete 60/min, and FCM token register/unregister 20/min. Rate-limit state is server-owned.
- Reduced recipient fan-out transaction pages to 100 to keep notification, receipt and user-counter writes below Firestore transaction write limits.
- Firestore Rules retain owner-only notification reads and deny client writes to notification documents and FCM token documents. Added emulator coverage for cross-user notification reads and attempted client writes, plus preference schema/ownership validation.
- Added Functions tests for preference enforcement, independent push/in-app controls, deterministic push-only retry receipts, privacy-safe message previews and callable rate limiting.

Validation note: the changes are committed to this PR branch. CI must complete on the final head before Session 7 can be accepted; no green result is claimed until the corresponding jobs report success.
