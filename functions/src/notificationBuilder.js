"use strict";

const PUSH_TYPES = new Set([
  "group_message",
  "private_message",
  "join_request",
  "request_accepted",
  "request_rejected",
  "friend_request",
  "respect_received",
  "edit_published",
  "edit_failed",
  "edit_needs_review",
  "event_starting",
  "event_result_available",
  // §21.1: results, achievements and important social activity must reach
  // the user even when the inbox is not open.
  "event_ended",
  "game_completed",
  "achievement_unlocked",
  "friend_accepted",
  "member_warning",
  "kirari_comment",
  "kirari_comment_reply",
]);

function validId(value) {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= 128;
}

function unreadCounterField(type) {
  if (type === "group_message") return "unreadGroupsCount";
  if (type === "private_message") return "unreadPrivateMessagesCount";
  if (type === "mention") return "unreadMentionsCount";
  return null;
}

function hashId(value, seed = 2166136261) {
  let hash = seed >>> 0;
  for (let index = 0; index < value.length; index++) {
    hash ^= value.charCodeAt(index);
    hash = Math.imul(hash, 16777619) >>> 0;
  }
  return hash.toString(36);
}

// A group lives in one deterministic document per recipient. No query, no
// composite index, and two rebuilds of the same event always touch the same
// document — the same idempotency guarantee as the ungrouped path.
function groupedDocId(groupKey, recipientId) {
  return `g_${hashId(groupKey)}_${hashId(groupKey, 374761393)}_${hashId(recipientId)}`;
}

function createNotificationBuilder({ db, messaging, FieldValue }) {
  async function tokensForUsers(userIds) {
    const result = [];
    for (let offset = 0; offset < userIds.length; offset += 30) {
      const chunk = userIds.slice(offset, offset + 30);
      const snapshot = await db.collectionGroup("fcmTokens")
        .where("uid", "in", chunk).get();
      snapshot.docs.forEach((doc) => {
        const token = doc.data()?.token;
        if (typeof token === "string" && token.length <= 4096) {
          result.push({ ref: doc.ref, token, uid: doc.data().uid });
        }
      });
    }
    return result;
  }

  async function removeInvalidToken(item, error) {
    const invalid = error && (
      error.code === "messaging/registration-token-not-registered" ||
      error.code === "messaging/invalid-registration-token");
    if (!invalid) return;
    await item.ref.delete().catch(() => {});
  }

  async function sendPush(notification, recipientIds, title, body) {
    if (!notification.pushWorthy || recipientIds.length === 0) return;
    const recipients = await tokensForUsers(recipientIds);
    const uniqueTokens = [...new Map(
      recipients.map((item) => [item.token, item]),
    ).values()];
    for (let offset = 0; offset < uniqueTokens.length; offset += 500) {
      const chunk = uniqueTokens.slice(offset, offset + 500);
      const response = await messaging.sendEachForMulticast({
        tokens: chunk.map((item) => item.token),
        notification: { title, body },
        data: {
          type: notification.type,
          destination: notification.destination,
          targetId: notification.targetId || "",
          notificationId: notification.id,
          groupKey: notification.groupKey || "",
          groupCount: String(notification.groupCount || 1),
        },
      });
      await Promise.all(response.responses.map((item, index) =>
        item.success ? null : removeInvalidToken(chunk[index], item.error)));
    }
  }

  async function build({
    id,
    recipientIds,
    type,
    actorId = null,
    targetId,
    action,
    destination,
    metadata = {},
    groupKey = null,
    title,
    body,
    pushWorthy = PUSH_TYPES.has(type),
  }) {
    if (!validId(id) || !Array.isArray(recipientIds) || !validId(targetId) ||
        !validId(action) || !validId(destination)) {
      throw new Error("Invalid notification builder input.");
    }
    const uniqueRecipients = [...new Set(recipientIds.filter(validId))];
    const useGroup = typeof groupKey === "string" && groupKey.trim().length > 0;
    const normalizedGroupKey = useGroup ? groupKey.trim().slice(0, 128) : null;
    const normalizedActor = actorId && validId(actorId) ? actorId : null;
    let changedCount = 0;
    let groupedCount = 0;
    for (let offset = 0; offset < uniqueRecipients.length; offset += 200) {
      const recipients = uniqueRecipients.slice(offset, offset + 200);
      const changed = await db.runTransaction(async (transaction) => {
        const refs = recipients.map((recipientId) =>
          db.collection("users").doc(recipientId)
            .collection("notifications")
            .doc(useGroup ? groupedDocId(normalizedGroupKey, recipientId) : id));
        const snapshots = await Promise.all(
          refs.map((ref) => transaction.get(ref)),
        );
        const committed = [];
        let grouped = 0;
        recipients.forEach((recipientId, index) => {
          const ref = refs[index];
          const existing = snapshots[index];
          const userRef = db.collection("users").doc(recipientId);
          const domainCounter = unreadCounterField(type);

          if (existing.exists) {
            // Ungrouped notifications stay strictly idempotent. A grouped
            // document merges a new actor into the same tile instead of
            // creating a second unread row.
            if (!useGroup) return;
            const previous = existing.data() || {};
            if (previous.groupKey !== normalizedGroupKey) return;
            const actors = Array.isArray(previous.actorIds)
              ? previous.actorIds
              : previous.actorId ? [previous.actorId] : [];
            const newActor = normalizedActor && !actors.includes(normalizedActor);
            const reopened = Boolean(previous.readAt);
            if (!newActor && !reopened) return;
            const update = {
              lastActorId: normalizedActor,
              action,
              destination,
              metadata,
              // Keep the feed ordered by newest activity. The original
              // creation time is preserved for auditing as firstCreatedAt.
              createdAt: FieldValue.serverTimestamp(),
              lastActivityAt: FieldValue.serverTimestamp(),
              readAt: null,
              pushWorthy: Boolean(pushWorthy),
            };
            if (newActor) {
              update.groupCount = FieldValue.increment(1);
              if (typeof FieldValue.arrayUnion === "function") {
                update.actorIds = FieldValue.arrayUnion(normalizedActor);
              }
            }
            transaction.update(ref, update);
            if (reopened) {
              const counters = {
                unreadNotificationsCount: FieldValue.increment(1),
              };
              if (domainCounter) counters[domainCounter] = FieldValue.increment(1);
              transaction.set(userRef, counters, { merge: true });
            }
            committed.push(recipientId);
            grouped++;
            return;
          }

          transaction.create(ref, {
            type,
            actorId: normalizedActor,
            targetId,
            action,
            destination,
            metadata,
            groupKey: normalizedGroupKey,
            groupCount: 1,
            actorIds: normalizedActor ? [normalizedActor] : [],
            lastActorId: normalizedActor,
            createdAt: FieldValue.serverTimestamp(),
            firstCreatedAt: FieldValue.serverTimestamp(),
            lastActivityAt: FieldValue.serverTimestamp(),
            readAt: null,
            pushWorthy: Boolean(pushWorthy),
          });
          const counters = {
            unreadNotificationsCount: FieldValue.increment(1),
          };
          if (domainCounter) counters[domainCounter] = FieldValue.increment(1);
          transaction.set(userRef, counters, { merge: true });
          committed.push(recipientId);
        });
        return { committed, grouped };
      });
      changedCount += changed.committed.length;
      groupedCount += changed.grouped;
      if (changed.committed.length > 0) {
        await sendPush({
          id, type, targetId, destination, pushWorthy,
          groupKey: normalizedGroupKey,
          groupCount: changed.grouped > 0 ? 2 : 1,
        }, changed.committed, title || "Pubget", body || "لديك إشعار جديد");
      }
    }
    return { created: changedCount, grouped: groupedCount };
  }

  return { build };
}

module.exports = { createNotificationBuilder, PUSH_TYPES };