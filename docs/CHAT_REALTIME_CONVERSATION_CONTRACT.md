# Real-time Conversation Experience Contract

## Authoritative state

- Messages, edits, tombstones, reactions, delivery receipts, read receipts, conversation previews and per-user last-read timestamps are stored in Firestore and written through authenticated Worker callables.
- Group and private message streams use ordered Firestore snapshots. Clients reconcile optimistic sends using stable message IDs and the durable pending outbox; retries must not create a second message.
- A message is delivered only after the recipient's device observes its server snapshot and the server accepts the delivery receipt.
- A message is read only after it is visible in the active conversation and the server accepts the read receipt. Group receipt failures remain queued and retry after network recovery; private chat already has the same retry queue.

## Typing

- Each current participant may write only their own `typing/{uid}` record.
- `typingUntil` must be in the future and no more than 10 seconds ahead of server time.
- The client renews activity while text is being entered and clears it when the composer becomes empty.
- Readers ignore expired records and re-evaluate expiry every second, so a crashed/disconnected client cannot leave a permanent typing indicator.

## Presence

- Presence is conversation-scoped, not a public profile-wide online status.
- An active conversation writes a heartbeat every 45 seconds.
- App backgrounding marks the device offline; resume marks it online again.
- A heartbeat older than 90 seconds is considered offline even if an abrupt process termination prevented the offline write.
- Firestore does not provide an onDisconnect hook; the 90-second stale threshold is the explicit crash-recovery contract.

## Muting and search

- Mute preferences are private per-user records under `users/{uid}/mutedChats`; they do not alter membership or hide messages from the conversation.
- Group/private message notification triggers filter muted recipients before creating in-app notifications and sending FCM.
- Private conversation search filters the loaded conversation list by participant display name and latest-message preview. It is not a full-text index of all historical message bodies.

## Access control

- Typing and presence reads require current group membership or private-chat participation.
- Clients can write only their own typing/presence documents; the server validates bounded expiry and timestamps through Firestore Rules.
- Mute records are readable and writable only by their owner.
- Existing server authorization for message send, read, delivery, and conversation membership remains unchanged.
