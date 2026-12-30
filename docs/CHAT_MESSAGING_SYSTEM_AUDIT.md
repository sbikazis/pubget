# Chat & Messaging System — Architecture & Complete Audit

**Audit baseline:** `main` at `996978d199af29ce1d44152f6b1ea054d28cb737`  
**Scope:** Group chat, private chat, message lifecycle, realtime presence/typing, receipts, media upload/processing/resolution/cleanup, notifications, authorization, and client state recovery.  
**Audit type:** Source-level repository audit. No production database contents, deployed secrets, live R2 inventory, or real-device network session were inspected.

## 1. Executive result

The repository contains two distinct chat domains with shared message presentation and media infrastructure:

- Group chat: `groups/{groupId}/messages`, membership/role authorization, group-scoped media.
- Private chat: `privateChats/{chatId}/messages`, deterministic pair IDs, participant authorization, relationship/block/message-policy checks, private media.
- Shared media: Cloudflare R2 originals, Firestore media metadata, Firebase Functions derivative processing, Worker signed resolution and durable cleanup.
- Shared realtime signals: conversation-scoped `typing` and `presence`.
- Notifications: Firestore create triggers for both group and private messages, using the central notification pipeline.

The main architecture is identifiable and most server write paths are centralized. The audit found several concrete client/backend gaps and reliability defects that must be addressed before the system can be accepted.

## 2. Architecture and data flow

### 2.1 Group message flow

1. Flutter `ChatProvider` creates an optimistic message with a stable client-generated message ID.
2. `FirebaseChatRepository` calls Worker `POST /callables/sendGroupMessage`.
3. Worker `callables.ts` verifies the Firebase ID token and dispatches to the shared `functions/src/groupChat.js` domain.
4. The domain validates current group membership, bans, role permissions, message payload, reply target and ready media; it creates the message and updates the group preview in a Firestore transaction.
5. Flutter observes `groups/{groupId}/messages` through a Firestore snapshot and reconciles the optimistic message.
6. `onNewGroupMessage` invokes the notification trigger for group members.
7. Media originals are uploaded to R2, registered in `groups/{groupId}/media/{mediaId}`, processed by the Firebase Functions media trigger, and resolved by the Worker.

### 2.2 Private message flow

1. Flutter `PrivateChatProvider` creates an optimistic message.
2. `FirebasePrivateChatRepository` calls Worker `POST /callables/sendPrivateMessage`.
3. Worker verifies the Firebase ID token and dispatches to `functions/src/privateChat.js`.
4. The domain verifies the participant pair, current relationship/block state and recipient messaging policy, then transactionally creates the message and updates the private chat preview.
5. Flutter observes `privateChats/{chatId}/messages`; the chat list observes `privateChats` with `participantIds array-contains uid`.
6. `onNewPrivateMessage` invokes the private-message notification trigger.
7. Private media uses the same R2 registration, derivative, signed-resolution and cleanup infrastructure as group media.

### 2.3 Firestore data map

| Path | Purpose / authoritative fields |
|---|---|
| `groups/{groupId}` | Group metadata, `membersCount`, `lastMessageAt`, `lastMessageText`, `lastMessageId` |
| `groups/{groupId}/members/{uid}` | Membership, role, `lastReadAt` |
| `groups/{groupId}/messages/{messageId}` | Sender, type/content, media/reply metadata, timestamps, reactions, delivery/read maps and counts |
| `groups/{groupId}/media/{mediaId}` | Uploader, media type, R2 original/derivative keys, readiness and processing state |
| `groups/{groupId}/typing/{uid}` | Short-lived typing expiry |
| `groups/{groupId}/presence/{uid}` | Online flag and last-active/last-seen timestamps |
| `privateChats/{chatId}` | Sorted participant pair, participant profiles/read timestamps, hidden state and last-message preview |
| `privateChats/{chatId}/messages/{messageId}` | Private message payload, reply/media metadata, reactions and receipts |
| `privateChats/{chatId}/media/{mediaId}` | Private media metadata and R2 object keys |
| `privateChats/{chatId}/typing/{uid}`, `presence/{uid}` | Private conversation realtime signals |
| `chatMediaCleanup/{jobId}` | Durable R2 cleanup outbox |
| `users/{uid}/mutedChats/{scope}_{id}` | Per-user conversation mute preferences |
| `users/{uid}/notifications/{notificationId}` | Notification documents produced by the central notification pipeline |

### 2.4 Service ownership

| Layer | Main files | Responsibility |
|---|---|---|
| Shared message model | `lib/features/groups/models/chat_models.dart` | Shared message types, parsing, receipts and media metadata |
| Group client | `lib/features/groups/providers/chat_provider.dart`, `repositories/chat_repository.dart`, `repositories/firebase_chat_repository.dart` | Group state, optimistic sends, pagination, retries and actions |
| Private client | `lib/features/private_chat/models/private_chat_models.dart`, `providers/private_chat_provider.dart`, `providers/private_chat_list_provider.dart`, `repositories/private_chat_repository.dart`, `repositories/firebase_private_chat_repository.dart` | Private conversation state, list, sends, receipts and retries |
| UI | `group_chat_page.dart`, `private_chat_screen.dart`, shared message bubble/action/composer widgets | Rendering and user actions |
| Server domains | `functions/src/groupChat.js`, `functions/src/privateChat.js` | Authoritative message and conversation mutations |
| Worker bridge | `worker/src/callables.ts`, `worker/src/firebaseAuth.ts`, `worker/src/firestoreGateway.ts` | Token verification, callable routing and Firestore access |
| Media | `functions/src/groupMediaPipeline.js`, `functions/src/r2ChatMediaStorage.js`, `worker/src/chatMedia.ts`, `worker/src/chatMediaCleanup.ts`, `worker/src/index.ts` | R2 registration, derivatives, signed resolution and cleanup |
| Security | `firestore.rules`, `storage.rules` | Client read boundaries and denial of direct authoritative message/media writes |
| Integration | `functions/index.js` | Callable exports, media triggers and message notification triggers |

## 3. Confirmed findings

Severity reflects impact within the Chat & Messaging scope. Findings are source-confirmed unless explicitly marked as a validation gap.

### CHAT-01 — Private-chat UI exposes only a subset of backend message actions
**Severity: High — confirmed**

- Backend callables exist for private edit, pin, reaction and report operations in `functions/src/privateChat.js`; Worker routes and Firebase exports also expose them.
- The Flutter `PrivateChatRepository` interface has no edit, pin, reaction, report or forward methods.
- `PrivateChatScreen._showActions` explicitly sets `canEdit`, `canForward`, `canPin`, `canReport` and `canReact` to `false`.
- Result: backend capabilities are unreachable from the private-chat UI and private/group feature parity is incomplete.

**Required direction:** define the intended private-chat action set, add repository/provider contracts, connect UI actions, and test permissions and error states end-to-end. Do not add UI controls for operations whose product policy is not defined.

### CHAT-02 — Pending media cannot reliably survive process termination during upload
**Severity: Critical — confirmed**

- `PendingChatOutbox` deliberately does not persist raw media bytes.
- Group chat persists a pending media record before upload, but after process restart the outbox restores only message metadata. The in-memory `_pendingUploads` payload containing bytes is gone; restored retry therefore cannot resume an unfinished upload.
- Private chat does not persist the initial pending media message before upload. It persists only after upload succeeds and the message is ready to send.
- The private repository also has no equivalent of the group repository's `findReadyMedia` recovery capability.

**Required direction:** design durable local media staging and a recoverable upload protocol. Persist safe metadata plus a durable local file reference, use deterministic upload identity, and reconcile the server-side ready-media record before uploading again. Do not store large binary payloads in SharedPreferences.

### CHAT-03 — Private chat list can retain stale hidden conversations
**Severity: High — confirmed**

- `FirebasePrivateChatRepository._summaries` filters `hiddenFor[uid]` after the Firestore query has been limited.
- `PrivateChatListProvider._merge` only inserts or replaces incoming rows; it does not remove an already-loaded row when a later snapshot excludes it.
- If a conversation is hidden from another device, the stream can stop returning it while the local provider keeps the old row.
- If the newest query page contains only hidden conversations, the visible list can be empty while `loadMore()` refuses to run because it requires `_chats.isNotEmpty`.

**Required direction:** reconcile the live first page against its snapshot while preserving independently paged older rows; handle an empty visible first page with a raw query cursor; add cross-device hide and hidden-page pagination tests.

### CHAT-04 — Private unread badge is only a count of loaded conversations
**Severity: Medium — confirmed**

- `PrivateChatListProvider.unreadCount` counts only `_chats`.
- The live query is limited to 20; older conversations are loaded only through pagination.
- Unread conversations outside the currently loaded pages are therefore not represented in the badge.

**Required direction:** use a server-authoritative per-user unread conversation aggregate/counter or another complete bounded strategy. Do not claim the current client-side count is globally accurate.

### CHAT-05 — Group receipt denominator is not tied to a fixed recipient set
**Severity: High — confirmed data-model inconsistency**

- Group send stores `recipientCount = membersCount - 1` at send time.
- Read/delivered operations add the current caller to `readBy` / `deliveredBy` for any existing message while the caller is a current group member.
- No immutable recipient snapshot is stored with the message.
- A member who joins later can mark an older message read and increase the count beyond the original denominator; members who leave remain in the original denominator.

**Required direction:** define the intended semantics (send-time recipients versus current members), then store and enforce a stable recipient set or use a receipt aggregate whose denominator is consistent with that policy. Add join/leave/read-after-join regression tests.

### CHAT-06 — Idempotent send retry can fail after permissions change even when the message already committed
**Severity: High — confirmed ordering issue**

- Group send validates current actor context before checking whether the stable message ID already exists.
- Private send validates participant/relationship/block/messaging policy before checking the existing message ID.
- If the first request commits but its response is lost, and membership or relationship policy changes before retry, the retry can be rejected instead of returning the already-committed message owned by that sender.

**Required direction:** preserve security while making committed-send acknowledgement recoverable. Design an owner-bound idempotency receipt or carefully ordered transaction check that cannot disclose another sender's message and cannot create a new message after access is revoked.

### CHAT-07 — Private send retry returns a fresh timestamp instead of the stored timestamp
**Severity: Medium — confirmed**

- Group send reconstructs the response timestamp from the persisted message when an idempotent retry finds an existing message.
- Private send always returns `createdAt: new Date().toISOString()`, including when it returns an existing message.
- The immediate callable response can therefore disagree with the persisted server timestamp until the Firestore stream reconciles it.

**Required direction:** return the timestamp from the stored document on both first send and retry, with a defined fallback only while a server timestamp sentinel has not resolved.

### CHAT-08 — Cleanup retries have no terminal state or operational alert
**Severity: Medium — confirmed operational gap**

- Worker cleanup retries failed jobs by incrementing `attempts` and leaving them `pending`.
- There is no maximum-attempt/dead-letter state or alerting path in `worker/src/chatMediaCleanup.ts`.
- Persistent R2 or Firestore failures can leave jobs pending indefinitely with only logs as visibility.

**Required direction:** retain retry safety, add bounded backoff/age tracking and a recoverable dead-letter/needs-attention state, and expose actionable monitoring without silently dropping cleanup work.

## 4. Security and access-control review

### Confirmed protections

- Group message and media metadata direct client writes are denied in Firestore rules; group membership and ban checks gate reads.
- Private chat documents/messages/media metadata are readable only by participants; authoritative writes are denied to clients.
- Group/private message mutations are routed through authenticated Worker callables, which dispatch to the shared server domain modules.
- Private send re-checks block state and recipient `whoCanMessageMe` policy.
- R2 registration checks conversation scope, uploader identity, MIME type, size and current membership/participant policy.
- Worker media resolution verifies the requesting user's access to the relevant group or private conversation.
- Legacy Firebase Storage chat upload write paths are disabled; new chat media uses the R2 pipeline.
- Typing and presence writes are self-scoped and constrained by Firestore rules.

### Security tests that must remain mandatory

- Unauthenticated callable requests.
- Non-member and banned group access.
- Non-participant private-chat read/write attempts.
- Sender identity spoofing and message-ID collision attempts.
- Block and recipient-policy changes between chat creation and send.
- Cross-conversation media registration, media resolution and deletion.
- Upload MIME/size/path metadata tampering.
- Unauthorized deletion, edit, pin, reaction and report operations.
- Rules emulator tests proving client writes cannot mutate server-owned messages or media metadata.

## 5. Media and R2 flow

### Current design

- Flutter uploads the original to R2 through the shared media provider.
- Flutter calls Worker `registerChatMedia`; Worker verifies the object with R2 HEAD and creates a server-owned media metadata document.
- Firebase Functions `processGroupChatMediaDoc` and `processPrivateChatMediaDoc` create image/video derivatives and update message media references.
- Flutter resolves private media through the Worker `/resolve` route, which returns a short-lived signed URL after authorization.
- Message deletion queues cleanup in the same Firestore transaction; the Worker scheduled job deletes the R2 objects and media metadata.

### Validation gaps

- No production R2 object inventory was available during this source audit.
- No live upload was performed against the deployed Worker/R2 bucket.
- Process-death recovery and network interruption were not exercised on a physical device.
- Derivative retry, deletion race and cleanup retry code have unit coverage, but full deployed end-to-end behavior still needs CI/emulator and runtime evidence.

## 6. Existing test surface

The repository already has targeted coverage in:

- Functions: `groupChat.test.js`, `groupChatLifecycle.test.js`, `privateChat.test.js`, `privateChatActions.test.js`, `chatMediaR2.test.js`, `firestore.rules.test.js`, `storage.rules.test.js`.
- Worker: `chatMedia.test.ts`, `chatMediaObjects.test.ts`, `chatMediaCleanup.test.ts`, plus callable/auth/Firestore gateway tests.
- Flutter: `chat_provider_test.dart`, `private_chat_provider_test.dart`, `private_chat_screens_test.dart`, `pending_chat_outbox_test.dart`, `chat_media_retry_widget_test.dart`, `chat_failure_classification_test.dart`, `message_delivery_indicator_test.dart`, and group chat widget/rebuild tests.

The existing tests do not, by themselves, prove the missing cross-device, process-death, membership-churn and full private-action scenarios listed above. These scenarios must be added before final acceptance.

## 7. Implementation file map for the single PR

### Flutter
- `lib/features/groups/models/chat_models.dart`
- `lib/features/groups/providers/chat_provider.dart`
- `lib/features/groups/repositories/chat_repository.dart`
- `lib/features/groups/repositories/firebase_chat_repository.dart`
- `lib/features/groups/screens/group_chat_page.dart`
- `lib/features/private_chat/models/private_chat_models.dart`
- `lib/features/private_chat/providers/private_chat_provider.dart`
- `lib/features/private_chat/providers/private_chat_list_provider.dart`
- `lib/features/private_chat/repositories/private_chat_repository.dart`
- `lib/features/private_chat/repositories/firebase_private_chat_repository.dart`
- `lib/features/private_chat/screens/private_chat_screen.dart`
- `lib/features/groups/services/pending_chat_outbox.dart`
- `lib/features/groups/services/chat_send_reliability.dart`
- `lib/features/groups/services/chat_pending_mutations.dart`
- `lib/features/groups/services/conversation_realtime_state.dart`
- Shared chat widgets and media-resolution services as required by implementation.

### Backend / infrastructure
- `functions/src/groupChat.js`
- `functions/src/privateChat.js`
- `functions/src/chatMediaCleanup.js`
- `functions/src/groupMediaPipeline.js`
- `functions/src/r2ChatMediaStorage.js`
- `functions/index.js`
- `worker/src/callables.ts`
- `worker/src/chatMedia.ts`
- `worker/src/chatMediaCleanup.ts`
- `worker/src/index.ts`
- `worker/wrangler.toml` only if a verified configuration change is required.
- `firestore.rules`, `storage.rules`, `firestore.indexes.json` only when justified by verified behavior and covered by emulator tests.

### Tests
- Existing Functions, Worker and Flutter tests above, plus regression tests for every confirmed finding.
- Add integration tests for full message and media lifecycle, process restart, network interruption, private action parity, group membership churn, list reconciliation and unread-count correctness.

## 8. Work boundaries and acceptance

This document records the audit only; it does not implement fixes.

All implementation work is to remain on one branch and one draft PR. No second PR is to be opened for this Chat & Messaging system. Every subsequent implementation session must update the same PR, run its focused tests, fix regressions found in that session, and leave the system in a coherent state.

Final acceptance must include:
1. Flutter analyze and all relevant Flutter tests.
2. Functions syntax/unit tests and Firestore/Storage rules emulator tests.
3. Worker typecheck/build and all relevant Worker tests.
4. Android and Web build gates configured by the repository.
5. End-to-end tests for private and group messages, receipts, media, retries, cleanup, notifications and deep links.
6. Security negative tests.
7. All required GitHub Actions checks green on the final PR head.
8. No known in-scope high/critical issue left unresolved.

A source audit cannot certify deployed production behavior without live service/device evidence. Such evidence must be collected during the appropriate implementation and final acceptance checks rather than assumed.


## Session 6 — Notifications & Deep Links Integration

### Verified existing integration

- The group and private message Firestore create triggers are wired to the canonical notification builder.
- Group recipients are derived from current group membership and exclude the sender. Private recipients are derived from chat participants and exclude the sender.
- The canonical builder applies category, in-app and push preferences independently, persists deterministic notification/event receipts, and uses idempotent event IDs for grouped inbox records.
- FCM lock-screen payloads for private and group messages use generic title/body rather than message text. Message text remains in authenticated Firestore chat data, not OS preview payloads.
- PubgetDeepLink validates known notification type/route families and rejects malformed, external or mismatched destinations. Existing tests cover group and private chat destinations.
- NotificationDeepLinkBinder handles foreground, background-open and terminated-launch FCM paths; the app router auth guard retains protected destinations through login.

### Session 6 changes

1. Private-message notification trigger now re-checks the current friendship/block relationship for each recipient before notification creation. A newly blocked relationship suppresses the notification; a failed lookup propagates so the trigger retries rather than silently bypassing privacy.
2. Foreground notification binder suppresses a redundant snackbar when the validated destination is the exact conversation currently displayed.
3. Foreground push notifications are deduplicated in-memory by notification ID, with a bounded recent-ID set.
4. Added a Functions regression test proving blocked private-chat recipients receive no notification.

### Remaining runtime validation

- Verify the deployed FCM delivery path on Android for foreground, background and terminated states.
- Verify the chat screen membership/deleted-conversation handling after a notification tap against live Firestore data.
- Verify actual per-user settings and token lifecycle with real device accounts. Source tests establish builder policy but cannot prove device delivery.
- The current client has no verified server-side active-conversation presence contract. Foreground duplicate alerts are suppressed client-side; server-side suppression while an app is backgrounded is not claimed.


## Session 7 — Chat UI & UX Completion

### UI review and fixes

1. Private conversation search previously filtered only the currently loaded page and hid the pagination affordance while a query was active. Search could therefore appear to return no results even when an older conversation existed. The list now keeps a load-more action available during search, and clearly labels the empty loaded-page state.
2. The private chat file picker advertised both PDF and TXT, but the upload contract only accepts PDF for `file` messages. Selecting TXT silently returned without sending. The picker now advertises only the supported PDF type, matching Worker validation.
3. Added a widget regression test for a no-match search with older pages still available.

### Existing UI behavior verified by source review

- Private and group message screens are backed by their respective providers and realtime repositories; no hardcoded demo message list was found in these screens.
- Both message lists expose first-load loading, empty, offline and error states, plus older-message pagination and failed-message retry/delete actions.
- Both screens route media taps through the shared media viewer/download resolution flow; group chat also wires sticker, audio, event and game message actions.
- Private chat supports text, image/video selection, voice capture and PDF attachment; unsupported TXT selection has been removed rather than pretending it is uploadable.
- Group message rows are cached against content revision and list bounds to avoid rebuilding the full row model for every chrome/progress update.

### Remaining validation / known limits

- Search is a local filter over loaded private conversation summaries; pagination now lets the user progressively search older pages, but this is not a server-side global search.
- Group-chat message search is not exposed as a supported feature in the current UI; it is not claimed as implemented.
- Run Flutter analyze and targeted widget/provider tests on the latest PR head. Verify the resulting CI before declaring Session 7 complete.
- Physical-device layout, accessibility and media playback QA across screen sizes still requires runtime validation; source review alone cannot certify it.


## Session 8 — Final Acceptance & Release Closure (in progress)

### CI evidence on the pre-acceptance head

- PR head before this acceptance update: `136e87f00d8c9fac1a115995bd00d124d93ceb87`.
- All seven GitHub Actions workflows on that exact SHA completed successfully: CI, Validate Flutter Builds, Cloudflare R2 Worker validation, Verify Client, Deploy Hosting, Flutter failure diagnostics, and Kirari CI.
- The CI job explicitly completed `flutter analyze --no-pub --no-fatal-infos`, Flutter tests, Functions syntax/unit tests, Worker route/domain tests, Firestore/Storage emulator tests, Flutter Web release build, and Android APK compile.
- The Firestore/Storage emulator job reported 122 tests passed, 0 failed, 0 skipped. The Storage emulator reported cross-service Firestore lookups as SUPPORTED in this run, so the cross-service guarded Storage tests executed rather than being skipped.
- Functions `npm test` includes the group/private chat domain tests and notification trigger tests. Worker CI includes chat media registration, media object, route authorization, callable and related Worker tests.
- The Linux Flutter job intentionally used `flutter test --exclude-tags golden`; therefore the earlier green result did not include golden tests.

### Acceptance improvement added

- Added a macOS CI job, `Full Flutter suite (including goldens)`, to run the complete `flutter test --reporter expanded` suite without excluding golden tests. This addresses the platform-specific golden-test omission in the Linux gate.
- This new workflow change is commit `acfcae0b2945820aa9abf9fea3928b27923cd271`. Its CI result must be checked on the final PR head before acceptance.

### Release blockers / evidence still missing

1. **Recoverable media upload is not complete.** Current upload flow can retain bytes in memory; process termination or network loss does not have a verified durable/resumable continuation path. The upload interruption and app-restart acceptance case is not passed.
2. **No full deployed end-to-end chat lifecycle has been demonstrated.** Current CI proves unit, emulator, Worker contract and build behavior, but does not exercise one real private/group conversation across Flutter, Firebase Functions/Firestore, Worker and live R2 from send through read, retry and deletion.
3. **No physical-device FCM/deep-link acceptance evidence yet.** Foreground/background/terminated delivery, actual per-user notification preferences/token lifecycle, expired authentication and deleted/non-member destination behavior still need device/backend verification.
4. **Network interruption/recovery and cross-device realtime synchronization** have not been exercised in a real client session. Provider tests and source inspection are not substitutes for this runtime evidence.
5. **UI/device QA** for media playback, responsive layouts and accessibility has not been certified on physical devices.

### Current decision

Session 8 is **not accepted and PR must not be merged** until the new full Flutter/macOS gate is green and the release blockers above are either resolved with evidence or explicitly accepted as out of scope by the project owner. The PR remains a single draft PR; no merge or CI bypass is authorized.
