"use strict";

function createNotificationCallables({ db, FieldValue, HttpsError }) {
  function counterField(type) {
    if (type === "group_message") return "unreadGroupsCount";
    if (type === "private_message") return "unreadPrivateMessagesCount";
    if (type === "mention") return "unreadMentionsCount";
    return null;
  }

  function auth(request) {
    if (!request.auth || typeof request.auth.uid !== "string") {
      throw new HttpsError("unauthenticated", "Authentication is required.");
    }
    return request.auth.uid;
  }

  async function enforceRateLimit(uid, action, limit, windowMs = 60_000) {
    const ref = db.collection("notificationRateLimits").doc(`${uid}_${action}`);
    const now = Date.now();
    await db.runTransaction(async (tx) => {
      const snapshot = await tx.get(ref);
      const current = snapshot.data() || {};
      const startedAt = Number(current.windowStartedAt || 0);
      const count = startedAt > 0 && now - startedAt < windowMs
        ? Number(current.count || 0) : 0;
      if (count >= limit) {
        throw new HttpsError("resource-exhausted", "Too many notification requests. Try again shortly.");
      }
      tx.set(ref, {
        windowStartedAt: count === 0 ? now : startedAt,
        count: count + 1,
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
  }

  function notificationRef(uid, id) {
    return db.collection("users").doc(uid).collection("notifications").doc(id);
  }

  function tokenRef(uid, tokenId) {
    return db.collection("users").doc(uid).collection("fcmTokens").doc(tokenId);
  }

  function decrementCounters(user, notification, amount = 1) {
    const data = user.data() || {};
    const counters = {
      unreadNotificationsCount: Math.max(
        0, Number(data.unreadNotificationsCount || 0) - amount,
      ),
    };
    const domainCounter = counterField(notification.type);
    if (domainCounter) {
      counters[domainCounter] = Math.max(
        0, Number(data[domainCounter] || 0) - amount,
      );
    }
    return counters;
  }

  async function markRead(request) {
    const uid = auth(request);
    await enforceRateLimit(uid, "markRead", 120);
    const id = request.data && request.data.notificationId;
    if (typeof id !== "string" || !id.trim() || id.trim().length > 128) {
      throw new HttpsError("invalid-argument", "notificationId is required.");
    }
    await db.runTransaction(async (tx) => {
      const ref = notificationRef(uid, id.trim());
      const snapshot = await tx.get(ref);
      if (!snapshot.exists || snapshot.data()?.readAt) return;
      const userRef = db.collection("users").doc(uid);
      const user = await tx.get(userRef);
      tx.update(ref, { readAt: FieldValue.serverTimestamp() });
      tx.set(userRef, decrementCounters(user, snapshot.data()), { merge: true });
    });
    return { ok: true };
  }

  async function markAllRead(request) {
    const uid = auth(request);
    await enforceRateLimit(uid, "markAllRead", 5);
    const userRef = db.collection("users").doc(uid);
    const notifications = db.collection("users").doc(uid).collection("notifications");
    let total = 0;
    while (true) {
      // Query only selects a bounded candidate page. The transaction re-reads
      // every candidate before writing, so concurrent read/delete operations
      // cannot decrement counters twice. New notifications committed after
      // this query remain unread and are deliberately not swept into the batch.
      const query = await notifications.where("readAt", "==", null).limit(400).get();
      if (query.empty) break;
      const changed = await db.runTransaction(async (tx) => {
        const snapshots = await Promise.all(query.docs.map((doc) => tx.get(doc.ref)));
        const unread = snapshots.filter((snapshot) =>
          snapshot.exists && !snapshot.data()?.readAt);
        if (unread.length === 0) return 0;
        const user = await tx.get(userRef);
        const counters = {
          unreadNotificationsCount: Math.max(
            0,
            Number(user.data()?.unreadNotificationsCount || 0) - unread.length,
          ),
        };
        for (const field of [
          "unreadGroupsCount",
          "unreadPrivateMessagesCount",
          "unreadMentionsCount",
        ]) {
          const removed = unread.filter((snapshot) =>
            counterField(snapshot.data()?.type) === field).length;
          if (removed > 0) {
            counters[field] = Math.max(
              0, Number(user.data()?.[field] || 0) - removed,
            );
          }
        }
        for (const snapshot of unread) {
          tx.update(snapshot.ref, { readAt: FieldValue.serverTimestamp() });
        }
        tx.set(userRef, counters, { merge: true });
        return unread.length;
      });
      total += changed;
      if (query.size < 400) break;
    }
    return { ok: true, count: total };
  }

  async function deleteNotification(request) {
    const uid = auth(request);
    await enforceRateLimit(uid, "deleteNotification", 60);
    const id = request.data && request.data.notificationId;
    if (typeof id !== "string" || !id.trim() || id.trim().length > 128) {
      throw new HttpsError("invalid-argument", "notificationId is required.");
    }
    await db.runTransaction(async (tx) => {
      const ref = notificationRef(uid, id.trim());
      const snapshot = await tx.get(ref);
      if (!snapshot.exists) return;
      const notification = snapshot.data() || {};
      const userRef = db.collection("users").doc(uid);
      if (!notification.readAt) {
        const user = await tx.get(userRef);
        tx.set(userRef, decrementCounters(user, notification), { merge: true });
      }
      tx.delete(ref);
    });
    return { ok: true };
  }

  async function tokenDocumentId(token) {
    const digest = await crypto.subtle.digest(
      "SHA-256", new TextEncoder().encode(token),
    );
    return Array.from(new Uint8Array(digest), (byte) =>
      byte.toString(16).padStart(2, "0"),
    ).join("");
  }

  async function registerToken(request) {
    const uid = auth(request);
    await enforceRateLimit(uid, "registerToken", 20);
    const data = request.data || {};
    if (typeof data.token !== "string" || data.token.length < 10 ||
        data.token.length > 4096) {
      throw new HttpsError("invalid-argument", "Invalid FCM token.");
    }
    const tokenId = await tokenDocumentId(data.token);
    const ownerRef = db.collection("fcmTokenOwners").doc(tokenId);
    await db.runTransaction(async (tx) => {
      const owner = await tx.get(ownerRef);
      const previousUid = owner.data()?.uid;
      if (typeof previousUid === "string" && previousUid !== uid) {
        tx.delete(tokenRef(previousUid, tokenId));
      }
      tx.set(tokenRef(uid, tokenId), {
        token: data.token,
        platform: typeof data.platform === "string" ?
          data.platform.slice(0, 32) : "unknown",
        uid,
        updatedAt: FieldValue.serverTimestamp(),
      }, { merge: true });
      tx.set(ownerRef, { uid, updatedAt: FieldValue.serverTimestamp() });
    });
    return { ok: true, tokenId };
  }

  async function unregisterToken(request) {
    const uid = auth(request);
    await enforceRateLimit(uid, "unregisterToken", 20);
    const token = request.data && request.data.token;
    if (typeof token !== "string" || token.length < 10 || token.length > 4096) {
      throw new HttpsError("invalid-argument", "Invalid FCM token.");
    }
    const tokenId = await tokenDocumentId(token);
    const ownerRef = db.collection("fcmTokenOwners").doc(tokenId);
    await db.runTransaction(async (tx) => {
      const owner = await tx.get(ownerRef);
      tx.delete(tokenRef(uid, tokenId));
      if (owner.data()?.uid === uid) tx.delete(ownerRef);
    });
    return { ok: true };
  }

  return {
    markRead,
    markAllRead,
    deleteNotification,
    registerToken,
    unregisterToken,
  };
}

module.exports = { createNotificationCallables };
