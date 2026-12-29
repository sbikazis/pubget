"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createHash } = require("node:crypto");
const { createNotificationCallables } = require("../src/notificationCallables");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function createHarness(seed = {}) {
  const values = new Map(Object.entries(seed));
  const ref = (path) => ({
    path,
    collection(name) {
      return collection(path + "/" + name);
    },
    doc(id) {
      return ref(path + "/" + id);
    },
  });
  const collection = (path) => ({
    doc: (id) => ref(path + "/" + id),
    where(field, operator, expected) {
      assert.equal(operator, "==");
      return {
        limit(max) {
          return {
            async get() {
              const prefix = path + "/";
              const docs = [...values.entries()]
                .filter(([key, data]) => key.startsWith(prefix) &&
                  !key.slice(prefix.length).includes("/") &&
                  data[field] === expected)
                .slice(0, max)
                .map(([key, data]) => ({
                  ref: ref(key),
                  id: key.slice(prefix.length),
                  exists: true,
                  data: () => data,
                }));
              return { docs, empty: docs.length === 0, size: docs.length };
            },
          };
        },
      };
    },
  });
  const db = {
    collection,
    async runTransaction(callback) {
      return callback({
        async get(documentRef) {
          const data = values.get(documentRef.path);
          return {
            exists: data !== undefined,
            ref: documentRef,
            data: () => data,
          };
        },
        update(documentRef, patch) {
          values.set(documentRef.path, {
            ...(values.get(documentRef.path) || {}),
            ...patch,
          });
        },
        set(documentRef, patch, options) {
          values.set(documentRef.path, options?.merge
            ? { ...(values.get(documentRef.path) || {}), ...patch }
            : patch);
        },
        delete(documentRef) {
          values.delete(documentRef.path);
        },
      });
    },
  };
  const callables = createNotificationCallables({
    db,
    FieldValue: { serverTimestamp: () => "server-time" },
    HttpsError: TestHttpsError,
  });
  const request = (uid, data = {}) => ({
    auth: uid ? { uid } : null,
    data,
  });
  return { values, callables, request };
}

test("registerToken transfers a device token to the authenticated account", async () => {
  const token = "fcm-device-token-123456789";
  const tokenId = createHash("sha256").update(token).digest("hex");
  const harness = createHarness({
    ["fcmTokenOwners/" + tokenId]: { uid: "old-user" },
    ["users/old-user/fcmTokens/" + tokenId]: {
      uid: "old-user", token, platform: "android",
    },
  });

  const result = await harness.callables.registerToken(
    harness.request("new-user", { token, platform: "android" }),
  );

  assert.equal(result.ok, true);
  assert.equal(harness.values.has("users/old-user/fcmTokens/" + tokenId), false);
  assert.equal(
    harness.values.get("users/new-user/fcmTokens/" + tokenId).uid,
    "new-user",
  );
  assert.equal(harness.values.get("fcmTokenOwners/" + tokenId).uid, "new-user");
});

test("unregisterToken removes only the caller's token and its matching owner record", async () => {
  const token = "fcm-device-token-123456789";
  const tokenId = createHash("sha256").update(token).digest("hex");
  const harness = createHarness({
    ["fcmTokenOwners/" + tokenId]: { uid: "alice" },
    ["users/alice/fcmTokens/" + tokenId]: { uid: "alice", token },
  });

  const result = await harness.callables.unregisterToken(
    harness.request("alice", { token }),
  );

  assert.equal(result.ok, true);
  assert.equal(harness.values.has("users/alice/fcmTokens/" + tokenId), false);
  assert.equal(harness.values.has("fcmTokenOwners/" + tokenId), false);
});

test("token registration rejects unauthenticated and malformed tokens", async () => {
  const harness = createHarness();
  await assert.rejects(
    () => harness.callables.registerToken(harness.request(null, {
      token: "fcm-device-token-123456789",
    })),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    () => harness.callables.registerToken(harness.request("alice", { token: "short" })),
    (error) => error.code === "invalid-argument",
  );
});

test("markRead decrements unread counters exactly once", async () => {
  const harness = createHarness({
    "users/alice": {
      unreadNotificationsCount: 1,
      unreadGroupsCount: 1,
    },
    "users/alice/notifications/n1": {
      type: "group_message",
      readAt: null,
    },
  });
  await harness.callables.markRead(harness.request("alice", { notificationId: "n1" }));
  await harness.callables.markRead(harness.request("alice", { notificationId: "n1" }));
  assert.equal(harness.values.get("users/alice/notifications/n1").readAt, "server-time");
  assert.equal(harness.values.get("users/alice").unreadNotificationsCount, 0);
  assert.equal(harness.values.get("users/alice").unreadGroupsCount, 0);
});

test("markAllRead marks only unread documents and decrements each counter by type", async () => {
  const harness = createHarness({
    "users/alice": {
      unreadNotificationsCount: 2,
      unreadGroupsCount: 1,
      unreadMentionsCount: 1,
    },
    "users/alice/notifications/group": { type: "group_message", readAt: null },
    "users/alice/notifications/mention": { type: "mention", readAt: null },
    "users/alice/notifications/read": { type: "friend_request", readAt: "yesterday" },
  });
  const result = await harness.callables.markAllRead(harness.request("alice"));
  assert.deepEqual(result, { ok: true, count: 2 });
  assert.equal(harness.values.get("users/alice").unreadNotificationsCount, 0);
  assert.equal(harness.values.get("users/alice").unreadGroupsCount, 0);
  assert.equal(harness.values.get("users/alice").unreadMentionsCount, 0);
  assert.equal(harness.values.get("users/alice/notifications/read").readAt, "yesterday");
});

test("deleteNotification decrements counters only when deleting an unread notification", async () => {
  const harness = createHarness({
    "users/alice": {
      unreadNotificationsCount: 1,
      unreadPrivateMessagesCount: 1,
    },
    "users/alice/notifications/unread": {
      type: "private_message",
      readAt: null,
    },
    "users/alice/notifications/read": {
      type: "friend_request",
      readAt: "yesterday",
    },
  });
  await harness.callables.deleteNotification(
    harness.request("alice", { notificationId: "unread" }),
  );
  await harness.callables.deleteNotification(
    harness.request("alice", { notificationId: "read" }),
  );
  await harness.callables.deleteNotification(
    harness.request("alice", { notificationId: "missing" }),
  );
  assert.equal(harness.values.has("users/alice/notifications/unread"), false);
  assert.equal(harness.values.has("users/alice/notifications/read"), false);
  assert.equal(harness.values.get("users/alice").unreadNotificationsCount, 0);
  assert.equal(harness.values.get("users/alice").unreadPrivateMessagesCount, 0);
});



test("notification lifecycle callables cannot mutate another user's inbox", async () => {
  const harness = createHarness({
    "users/alice": { unreadNotificationsCount: 1 },
    "users/alice/notifications/secret": {
      type: "private_message", readAt: null,
      metadata: { messageId: "private-message-1" },
    },
  });
  await harness.callables.markRead(
    harness.request("bob", { notificationId: "secret" }),
  );
  await harness.callables.deleteNotification(
    harness.request("bob", { notificationId: "secret" }),
  );
  assert.equal(harness.values.has("users/alice/notifications/secret"), true);
  assert.equal(harness.values.get("users/alice/notifications/secret").readAt, null);
  assert.equal(harness.values.get("users/alice").unreadNotificationsCount, 1);
});

test("notification callables enforce a per-user rate limit", async () => {
  const harness = createHarness();
  for (let index = 0; index < 120; index++) {
    await harness.callables.markRead(
      harness.request("alice", { notificationId: "missing-" + index }),
    );
  }
  await assert.rejects(
    () => harness.callables.markRead(
      harness.request("alice", { notificationId: "over-limit" }),
    ),
    (error) => error.code === "resource-exhausted",
  );
  assert.equal(
    harness.values.get("notificationRateLimits/alice_markRead").count,
    120,
  );
});

test("notification lifecycle rejects unauthenticated and malformed identifiers", async () => {
  const harness = createHarness();
  await assert.rejects(
    () => harness.callables.markRead(harness.request(null, { notificationId: "n1" })),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    () => harness.callables.deleteNotification(harness.request("alice", { notificationId: " " })),
    (error) => error.code === "invalid-argument",
  );
});
