"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createNotificationBuilder, PUSH_TYPES } = require("../src/notificationBuilder");

function fakeDb() {
  const documents = new Map();
  const writes = [];
  const reference = (path) => ({
    path,
    collection(name) {
      return reference(`${path}/${name}`);
    },
    doc(id) {
      return reference(`${path}/${id}`);
    },
  });
  const db = {
    collection(name) {
      return reference(name);
    },
    async getAll() {
      return [];
    },
    collectionGroup() {
      return {
        where() {
          return { get: async () => ({ docs: [] }) };
        },
      };
    },
    async runTransaction(callback) {
      return callback({
        get: async (ref) => ({
          exists: documents.has(ref.path),
          data: () => documents.get(ref.path),
        }),
        create(ref, data) {
          documents.set(ref.path, data);
          writes.push(ref.path);
        },
        update(ref, data) {
          const previous = documents.get(ref.path) || {};
          const next = { ...previous };
          Object.entries(data).forEach(([key, value]) => {
            next[key] = applySentinel(previous[key], value);
          });
          documents.set(ref.path, next);
          writes.push(ref.path);
        },
        set() {},
        delete(ref) {
          documents.delete(ref.path);
          writes.push(ref.path);
        },
      });
    },
  };
  return { db, writes, documents };
}

function applySentinel(current, value) {
  if (value && typeof value === "object" && value.__inc) {
    return Number(current || 0) + value.__inc;
  }
  if (value && typeof value === "object" && value.__union) {
    return [...new Set([...(Array.isArray(current) ? current : []), ...value.__union])];
  }
  return value;
}

test("deterministic notification IDs make builder retries idempotent", async () => {
  const { db, writes } = fakeDb();
  const builder = createNotificationBuilder({
    db,
    messaging: { sendEachForMulticast: async () => ({ responses: [] }) },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  const input = {
    id: "group_message_group_message",
    recipientIds: ["recipient"],
    type: "group_message",
    actorId: "actor",
    targetId: "group",
    action: "message_created",
    destination: "/group-chat?groupId=group",
    title: "Group",
    body: "Message",
  };
  assert.deepEqual(await builder.build(input), {
    created: 1, grouped: 0, skipped: 0,
  });
  assert.deepEqual(await builder.build(input), {
    created: 0, grouped: 0, skipped: 1,
  });
  assert.equal(writes.length, 1);
});

test("grouped events count each unique event and deduplicate retries", async () => {
  const { db, writes, documents } = fakeDb();
  const builder = createNotificationBuilder({
    db,
    messaging: { sendEachForMulticast: async () => ({ responses: [] }) },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  const base = {
    recipientIds: ["recipient"],
    type: "kirari_like",
    targetId: "reel",
    action: "liked",
    destination: "/kirari/reel",
    groupKey: "kirari_likes_reel",
    title: "Kirari",
    body: "Someone liked your video",
  };
  assert.deepEqual(
    await builder.build({ ...base, id: "like-1", actorId: "a1" }),
    { created: 1, grouped: 0, skipped: 0 },
  );
  assert.deepEqual(
    await builder.build({ ...base, id: "like-2", actorId: "a1" }),
    { created: 1, grouped: 1, skipped: 0 },
  );
  const notificationDocs = [...documents.entries()]
    .filter(([path]) => path.includes("/notifications/") &&
      !path.includes("/events/"));
  assert.equal(notificationDocs.length, 1, "a group must stay in one inbox document");
  const grouped = notificationDocs[0][1];
  assert.equal(grouped.groupCount, 2, "count events, not distinct actors");
  assert.deepEqual(grouped.actorIds, ["a1"]);
  assert.equal(grouped.lastActorId, "a1");

  // Replaying the same event id is idempotent, even for grouped events.
  assert.deepEqual(
    await builder.build({ ...base, id: "like-2", actorId: "a1" }),
    { created: 0, grouped: 0, skipped: 1 },
  );
  assert.equal(notificationDocs[0][1].groupCount, 2);
});

test("invalid FCM tokens and matching ownership records are cleaned after send", async () => {
  const { db, documents } = fakeDb();
  const tokenId = "token-doc";
  const tokenPath = "users/recipient/fcmTokens/" + tokenId;
  const ownerPath = "fcmTokenOwners/" + tokenId;
  documents.set(tokenPath, { uid: "recipient", token: "stale-device-token-12345" });
  documents.set(ownerPath, { uid: "recipient" });
  const tokenRef = { id: tokenId, path: tokenPath };
  db.collectionGroup = () => ({
    where: () => ({
      get: async () => ({
        docs: [{
          ref: tokenRef,
          data: () => ({ uid: "recipient", token: "stale-device-token-12345" }),
        }],
      }),
    }),
  });
  let sends = 0;
  const builder = createNotificationBuilder({
    db,
    messaging: {
      sendEachForMulticast: async () => {
        sends++;
        return {
          failureCount: 1,
          responses: [{
            success: false,
            error: { code: "messaging/registration-token-not-registered" },
          }],
        };
      },
    },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  const input = {
    id: "push-event-1",
    recipientIds: ["recipient"],
    type: "friend_request",
    targetId: "recipient",
    action: "friend_request",
    destination: "/friend-requests",
    title: "Friend request",
    body: "Someone sent you a request",
  };

  await builder.build(input);
  await builder.build(input);

  assert.equal(sends, 1, "an idempotent event retry must not dispatch a second push");
  assert.equal(documents.has(tokenPath), false);
  assert.equal(documents.has(ownerPath), false);
});


test("in-app and category preferences suppress inbox creation; push preference only suppresses FCM", async () => {
  const { db, documents } = fakeDb();
  documents.set("users/no-inbox", {
    notificationPreferences: { inAppEnabled: false },
  });
  documents.set("users/no-push", {
    notificationPreferences: { pushEnabled: false },
  });
  documents.set("users/no-group-alerts", {
    notificationPreferences: { groups: false },
  });
  db.collectionGroup = () => ({
    where: (_field, _operator, userIds) => ({
      get: async () => ({
        docs: userIds.includes("no-push") ? [{
          ref: { id: "token-no-push", path: "users/no-push/fcmTokens/token-no-push" },
          data: () => ({ uid: "no-push", token: "device-token-no-push-123456" }),
        }] : [],
      }),
    }),
  });
  const sent = [];
  const builder = createNotificationBuilder({
    db,
    messaging: {
      sendEachForMulticast: async (message) => {
        sent.push(message);
        return { failureCount: 0, responses: message.tokens.map(() => ({ success: true })) };
      },
    },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  const base = {
    id: "preference-test",
    type: "group_message",
    targetId: "group-1",
    action: "message_created",
    destination: "/group-chat?groupId=group-1",
    title: "Group",
    body: "New message",
  };
  const result = await builder.build({
    ...base,
    recipientIds: ["no-inbox", "no-push", "no-group-alerts"],
  });
  assert.deepEqual(result, { created: 1, grouped: 0, skipped: 1 });
  assert.equal(documents.has("users/no-inbox/notifications/preference-test"), false);
  assert.equal(documents.has("users/no-group-alerts/notifications/preference-test"), false);
  assert.equal(documents.has("users/no-push/notifications/preference-test"), true);
  assert.equal(sent.length, 0, "push-disabled recipient must not receive an FCM request");
});


test("group and private message push previews never contain message text", async () => {
  const { db, documents } = fakeDb();
  db.collectionGroup = () => ({
    where: () => ({
      get: async () => ({
        docs: [{
          ref: { id: "private-token", path: "users/recipient/fcmTokens/private-token" },
          data: () => ({ uid: "recipient", token: "device-token-private-123456" }),
        }],
      }),
    }),
  });
  const payloads = [];
  const builder = createNotificationBuilder({
    db,
    messaging: {
      sendEachForMulticast: async (payload) => {
        payloads.push(payload);
        return { failureCount: 0, responses: [{ success: true }] };
      },
    },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  await builder.build({
    id: "private-message-privacy",
    recipientIds: ["recipient"],
    type: "private_message",
    targetId: "chat-1",
    action: "message_created",
    destination: "/private-chat?chatId=chat-1",
    title: "Sensitive sender",
    body: "Highly confidential message body",
  });
  assert.equal(payloads.length, 1);
  assert.equal(payloads[0].notification.title, "Pubget");
  assert.equal(payloads[0].notification.body, "لديك رسالة جديدة");
  assert.equal(JSON.stringify(payloads[0]).includes("Highly confidential"), false);
});


test("push remains enabled when the in-app inbox is disabled", async () => {
  const { db, documents } = fakeDb();
  documents.set("users/recipient", {
    notificationPreferences: { inAppEnabled: false, pushEnabled: true },
  });
  db.collectionGroup = () => ({
    where: () => ({
      get: async () => ({
        docs: [{
          ref: { id: "token-1", path: "users/recipient/fcmTokens/token-1" },
          data: () => ({ uid: "recipient", token: "device-token-recipient-123456" }),
        }],
      }),
    }),
  });
  let sent = 0;
  const builder = createNotificationBuilder({
    db,
    messaging: {
      sendEachForMulticast: async () => {
        sent++;
        return { failureCount: 0, responses: [{ success: true }] };
      },
    },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  const input = {
    id: "push-only-event",
    recipientIds: ["recipient"],
    type: "private_message",
    targetId: "chat-1",
    action: "message_created",
    destination: "/private-chat?chatId=chat-1",
    title: "Pubget",
    body: "New message",
  };
  await builder.build(input);
  await builder.build(input);
  assert.equal(sent, 1, "the private delivery receipt makes retries idempotent");
  assert.equal(documents.has("users/recipient/notifications/push-only-event"), false);
  assert.equal(
    [...documents.keys()].some((key) =>
      key.startsWith("users/recipient/notificationReceipts/")),
    true,
    "a server-only receipt must be stored to deduplicate push-only retries",
  );
});

test("important spec types are push-worthy", () => {
  for (const type of [
    "event_ended",
    "game_completed",
    "achievement_unlocked",
    "friend_accepted",
    "member_warning",
    "kirari_comment",
  ]) {
    assert.equal(PUSH_TYPES.has(type), true, `${type} must reach the user`);
  }
});


test("fan-out processes every recipient across 100-recipient transaction batches", async () => {
  const { db, documents } = fakeDb();
  const builder = createNotificationBuilder({
    db,
    messaging: { sendEachForMulticast: async () => ({ responses: [] }) },
    FieldValue: {
      serverTimestamp: () => "timestamp",
      increment: (value) => ({ __inc: value }),
      arrayUnion: (...values) => ({ __union: values }),
    },
  });
  const recipientIds = Array.from({ length: 205 }, (_, index) => `recipient-${index}`);
  const result = await builder.build({
    id: "large-fanout-event",
    recipientIds,
    type: "friend_request",
    targetId: "target",
    action: "friend_request",
    destination: "/friend-requests",
    title: "Friend request",
    body: "A new friend request",
    pushWorthy: false,
  });

  assert.deepEqual(result, { created: 205, grouped: 0, skipped: 0 });
  for (const recipientId of recipientIds) {
    assert.equal(
      documents.has(`users/${recipientId}/notifications/large-fanout-event`),
      true,
      `missing notification for ${recipientId}`,
    );
  }
});
