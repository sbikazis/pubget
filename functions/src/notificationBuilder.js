"use strict";

const PUSH_TYPES = new Set([
  "group_message", "private_message", "join_request", "request_accepted",
  "request_rejected", "friend_request", "respect_received", "edit_published",
  "edit_failed", "edit_needs_review", "event_starting", "event_result_available",
  "event_ended", "game_completed", "achievement_unlocked", "friend_accepted",
  "member_warning", "kirari_comment", "kirari_comment_reply",
]);

function validId(value) {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= 128;
}

function preferenceCategory(type) {
  if (["group_message", "join_request", "request_accepted", "request_rejected",
    "member_warning", "group_disbanded"].includes(type)) return "groups";
  if (type === "private_message") return "privateMessages";
  if (["friend_request", "friend_accepted", "respect_received"].includes(type)) return "social";
  if (type.startsWith("kirari_") || type.startsWith("edit_") ||
      type.startsWith("fan_work_")) return "content";
  if (type.startsWith("event_")) return "events";
  return "system";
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

function groupedDocId(groupKey, recipientId) {
  return `g_${hashId(groupKey)}_${hashId(groupKey, 374761393)}_${hashId(recipientId)}`;
}

function createNotificationBuilder({ db, messaging, FieldValue, logger = console }) {
  async function tokensForUsers(userIds) {
    const result = [];
    for (let offset = 0; offset < userIds.length; offset += 30) {
      const chunk = userIds.slice(offset, offset + 30);
      const snapshot = await db.collectionGroup("fcmTokens")
        .where("uid", "in", chunk).get();
      snapshot.docs.forEach((doc) => {
        const token = doc.data()?.token;
        if (typeof token === "string" && token.length > 0 && token.length <= 4096) {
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
    try {
      const tokenId = item.ref.id || item.ref.path?.split("/").pop();
      if (!tokenId) {
        await item.ref.delete();
        return;
      }
      const ownerRef = db.collection("fcmTokenOwners").doc(tokenId);
      await db.runTransaction(async (transaction) => {
        const owner = await transaction.get(ownerRef);
        transaction.delete(item.ref);
        // Never clear a newer account's ownership record after a token has
        // moved between accounts while an old send was in flight.
        if (owner.data()?.uid === item.uid) transaction.delete(ownerRef);
      });
    } catch (cleanupError) {
      logger.warn?.("Unable to remove invalid FCM token", cleanupError);
    }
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
        // Message contents never enter OS-level lock-screen previews. The
        // authenticated inbox remains the only place to read conversation data.
        notification: {
          title: ["group_message", "private_message"].includes(notification.type)
            ? "Pubget" : title,
          body: ["group_message", "private_message"].includes(notification.type)
            ? "لديك رسالة جديدة" : body,
        },
        data: {
          type: notification.type,
          destination: notification.destination,
          targetId: notification.targetId || "",
          notificationId: notification.id,
          groupKey: notification.groupKey || "",
          groupCount: String(notification.groupCount || 1),
        },
      });
      await Promise.all((response.responses || []).map((item, index) =>
        item.success ? null : removeInvalidToken(chunk[index], item.error)));
      if (response.failureCount > 0) {
        logger.warn?.("Some notification push deliveries failed", {
          type: notification.type,
          failureCount: response.failureCount,
        });
      }
    }
  }

  async function build({
    id, recipientIds, type, actorId = null, targetId, action, destination,
    metadata = {}, groupKey = null, title, body,
    pushWorthy = PUSH_TYPES.has(type),
  }) {
    if (!validId(id) || !Array.isArray(recipientIds) || !validId(targetId) ||
        !validId(action) || !validId(destination) ||
        !type || typeof type !== "string" || type.length > 80 ||
        !metadata || typeof metadata !== "object" || Array.isArray(metadata)) {
      throw new Error("Invalid notification builder input.");
    }
    const uniqueRecipients = [...new Set(recipientIds.filter(validId))];
    if (uniqueRecipients.length === 0) {
      return { created: 0, grouped: 0, skipped: 0 };
    }
    const useGroup = typeof groupKey === "string" && groupKey.trim().length > 0;
    const normalizedGroupKey = useGroup ? groupKey.trim().slice(0, 128) : null;
    const normalizedActor = actorId && validId(actorId) ? actorId : null;
    let changedCount = 0;
    let groupedCount = 0;
    let skippedCount = 0;

    for (let offset = 0; offset < uniqueRecipients.length; offset += 200) {
      const recipients = uniqueRecipients.slice(offset, offset + 100);
      const changed = await db.runTransaction(async (transaction) => {
        const refs = recipients.map((recipientId) =>
          db.collection("users").doc(recipientId).collection("notifications")
            .doc(useGroup ? groupedDocId(normalizedGroupKey, recipientId) : id));
        const eventRefs = useGroup ? refs.map((ref) =>
          ref.collection("events").doc(`${hashId(id)}_${hashId(id, 374761393)}`)) : [];
        const snapshots = await Promise.all(refs.map((ref) => transaction.get(ref)));
        const eventSnapshots = useGroup
          ? await Promise.all(eventRefs.map((ref) => transaction.get(ref)))
          : [];
        const userRefs = recipients.map((uid) => db.collection("users").doc(uid));
        const userSnapshots = await Promise.all(userRefs.map((ref) => transaction.get(ref)));
        const deliveryReceiptRefs = recipients.map((uid) =>
          userRefs[recipients.indexOf(uid)].collection("notificationReceipts")
            .doc(`${hashId(id)}_${hashId(id, 374761393)}`));
        const deliveryReceiptSnapshots = await Promise.all(
          deliveryReceiptRefs.map((ref) => transaction.get(ref)));
        const committed = [];
        const pushRecipients = [];
        let grouped = 0;
        let skipped = 0;

        recipients.forEach((recipientId, index) => {
          const ref = refs[index];
          const existing = snapshots[index];
          const userRef = db.collection("users").doc(recipientId);
          const domainCounter = unreadCounterField(type);
          const preferences = userSnapshots[index].data()?.notificationPreferences || {};
          const category = preferenceCategory(type);
          if (preferences[category] === false) {
            skipped++;
            return;
          }
          if (preferences.inAppEnabled === false) {
            // Push and inbox preferences are independent. A private server-only
            // receipt prevents duplicate push sends when the inbox is disabled.
            if (pushWorthy && preferences.pushEnabled !== false &&
                !deliveryReceiptSnapshots[index].exists) {
              transaction.create(deliveryReceiptRefs[index], {
                eventId: id,
                type,
                createdAt: FieldValue.serverTimestamp(),
              });
              pushRecipients.push(recipientId);
            } else {
              skipped++;
            }
            return;
          }

          // The per-event receipt is the idempotency key for grouped events.
          // It makes retries safe even when the same actor emits many events.
          if (useGroup && eventSnapshots[index].exists) {
            skipped++;
            return;
          }

          if (existing.exists) {
            if (!useGroup) {
              skipped++;
              return;
            }
            const previous = existing.data() || {};
            if (previous.groupKey !== normalizedGroupKey || previous.type !== type) {
              skipped++;
              return;
            }
            const previousActors = Array.isArray(previous.actorIds)
              ? previous.actorIds : (previous.actorId ? [previous.actorId] : []);
            const newActor = normalizedActor && !previousActors.includes(normalizedActor);
            const reopened = Boolean(previous.readAt);
            const update = {
              lastActorId: normalizedActor,
              action,
              destination,
              metadata,
              createdAt: FieldValue.serverTimestamp(),
              lastActivityAt: FieldValue.serverTimestamp(),
              readAt: null,
              pushWorthy: Boolean(pushWorthy),
              groupCount: FieldValue.increment(1),
            };
            // Keep actor metadata bounded. groupCount is the event count,
            // not the number of distinct actors.
            if (newActor && previousActors.length < 50 &&
                typeof FieldValue.arrayUnion === "function") {
              update.actorIds = FieldValue.arrayUnion(normalizedActor);
            }
            transaction.update(ref, update);
            transaction.create(eventRefs[index], {
              eventId: id,
              actorId: normalizedActor,
              createdAt: FieldValue.serverTimestamp(),
            });
            if (reopened) {
              const counters = {
                unreadNotificationsCount: FieldValue.increment(1),
              };
              if (domainCounter) counters[domainCounter] = FieldValue.increment(1);
              transaction.set(userRef, counters, { merge: true });
            }
            committed.push(recipientId);
            if (preferences.pushEnabled !== false) pushRecipients.push(recipientId);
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
          if (useGroup) {
            transaction.create(eventRefs[index], {
              eventId: id,
              actorId: normalizedActor,
              createdAt: FieldValue.serverTimestamp(),
            });
          }
          const counters = {
            unreadNotificationsCount: FieldValue.increment(1),
          };
          if (domainCounter) counters[domainCounter] = FieldValue.increment(1);
          transaction.set(userRef, counters, { merge: true });
          committed.push(recipientId);
          if (preferences.pushEnabled !== false) pushRecipients.push(recipientId);
        });
        return { committed, pushRecipients, grouped, skipped };
      });

      changedCount += changed.committed.length;
      groupedCount += changed.grouped;
      skippedCount += changed.skipped;
      if (changed.pushRecipients.length > 0) {
        try {
          await sendPush({
            id, type, targetId, destination, pushWorthy,
            groupKey: normalizedGroupKey,
            groupCount: 1,
          }, changed.pushRecipients, title || "Pubget", body || "لديك إشعار جديد");
        } catch (error) {
          // Inbox persistence is authoritative. A push transport failure must
          // not roll back or cause the event trigger to recreate the inbox row.
          logger.error?.("Notification persisted but FCM dispatch failed", {
            notificationId: id, type, error,
          });
        }
      }
    }
    return { created: changedCount, grouped: groupedCount, skipped: skippedCount };
  }

  return { build };
}

module.exports = { createNotificationBuilder, PUSH_TYPES };
