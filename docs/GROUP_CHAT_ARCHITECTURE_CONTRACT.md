## Session 1 — Group Chat Architecture & Existing-System Audit

### Architecture contract
- A group chat is the `groups/{groupId}` document and its subcollections; messages live at `groups/{groupId}/messages/{messageId}`. There is no separate group-conversation document.
- Flutter reads messages directly from Firestore snapshots, ordered by `createdAt desc` and document ID desc; older pages use the same cursor order.
- Flutter mutations use the authenticated Cloudflare Worker callable bridge. The Worker verifies the Firebase ID token and dispatches to the shared `functions/src/groupChat.js` domain. Cloud Functions callable exports remain compatibility entry points to the same domain; they are not a second client-side data contract.
- Message documents are server-written. Firestore rules permit member reads but deny client message writes. Server transactions own sender identity, timestamps, idempotency, group preview fields, and receipt aggregates.
- New chat media bytes live in R2. The client uploads under a scope/uploader key, then `registerChatMedia` verifies object metadata, scope, uploader, MIME and size before creating server-owned `groups/{groupId}/media/{mediaId}` metadata. The `processGroupChatMediaDoc` trigger derives media variants. A message can reference only ready media uploaded by its sender.
- Message deletion tombstones the message and queues a durable `chatMediaCleanup` job for the original and derivative objects.
- Roleplay sender presentation is a snapshot from the current group member's `roleplayCharacter`; it does not create a separate chat namespace.

### Security defect fixed
The audit found an authorization-contract mismatch: the Worker media registrar already checked the explicit ban record, but the Firestore and legacy Storage membership helpers and the shared group-chat callable actor context did not all enforce that same deny signal. In particular, the callable actor context trusted a surviving member document even when a ban record existed. A banned user with stale membership could therefore attempt message mutations and receipt operations even though media registration had a stricter check.

This PR now checks `groups/{groupId}/bans/{uid}` inside the same transaction as group and member reads. The Firestore and legacy Storage rules also deny banned UIDs independently of stale member documents. Regression tests cover callable send/read-receipt denial and Firestore/Storage read denial.

### Invariants for subsequent sessions
1. Only authenticated current, non-banned group members may read or mutate group chat state.
2. `deletionPending == true` closes new chat operations and media registration.
3. Message IDs are client-generated idempotency keys; a retry by the same sender returns the existing message, while another sender cannot claim the ID.
4. Message sender identity and creation/edit/delete timestamps are server-authoritative.
5. Replies resolve only to a message in the same group.
6. Media references must resolve to a ready media record with matching uploader and expected media type.
7. Group root preview fields are updated in the same transaction as message creation and relevant newest-message edits/deletes.
8. Media cleanup is queued durably; object deletion must be retryable and idempotent.

### Known operational boundary (not claimed as production-verified)
The R2 derivative pipeline is invoked by a Cloud Functions Firestore trigger in `europe-west3`. Source and CI establish the code contract, but do not prove the live trigger is deployed and processing production objects. Session 3/6 must verify deployment/runtime. Receipt `recipientCount` is captured from `groups.membersCount - 1` at send time; membership churn and the intended historical receipt semantics must be tested in the real-time/receipt session.

### Validation snapshot
- Firestore/Storage emulator rules job: passed.
- Functions syntax/unit job: passed.
- Worker authorization/callables/media job: passed.
- Flutter analyze: passed.
- Android APK compile gate: passed.
- Full Flutter test job: failed on three unrelated existing assertions in `test/app_shell_test.dart` and `test/unread_badges_test.dart`; no group-chat test is among the failures. These failures are outside this PR's changed files and were already recorded as unrelated in the preceding Roleplay PR.

This PR is now based directly on `main` because PR #255 is already merged.