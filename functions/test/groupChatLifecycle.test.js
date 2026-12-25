"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createGroupChat } = require("../src/groupChat");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const FieldValue = {
  serverTimestamp: () => ({ serverTimestamp: true }),
};

function fakeDb(seed = {}) {
  const store = new Map(Object.entries(seed));
  const collection = (base) => ({
    doc(id) {
      const path = `${base}/${id}`;
      return {
        path,
        id,
        collection: (name) => collection(`${path}/${name}`),
        async get() {
          const value = store.get(path);
          return { exists: value !== undefined, data: () => value };
        },
        async set(value) {
          store.set(path, value);
        },
      };
    },
  });
  return {
    store,
    collection,
    async runTransaction(work) {
      const transaction = {
        async get(ref) {
          const value = store.get(ref.path);
          return { exists: value !== undefined, data: () => value };
        },
        create(ref, value) {
          if (store.has(ref.path)) {
            const error = new Error("already-exists");
            error.code = "already-exists";
            throw error;
          }
          store.set(ref.path, value);
        },
        set(ref, value) {
          store.set(ref.path, value);
        },
        update(ref, patch) {
          const current = store.get(ref.path);
          if (!current) throw new Error("not-found");
          store.set(ref.path, { ...current, ...patch });
        },
      };
      return work(transaction);
    },
  };
}

function seed() {
  return {
    "groups/g1": {
      founderId: "owner",
      membersCount: 3,
      lastMessageId: "latest",
      lastMessageText: "old preview",
    },
    "groups/g1/members/alice": { userId: "alice", role: "samurai", displayName: "Alice" },
    "groups/g1/members/bob": { userId: "bob", role: "ronin", displayName: "Bob" },
    "groups/g1/members/carol": { userId: "carol", role: "ronin", displayName: "Carol" },
    "groups/g1/messages/latest": {
      senderId: "alice",
      type: "text",
      text: "old preview",
      createdAt: new Date(),
      deletedAt: null,
    },
  };
}

function handlers(db) {
  return createGroupChat({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    randomUUID: () => "forwarded-id",
  });
}

test("send retry with the same messageId is idempotent and cannot be claimed by another sender", async () => {
  const db = fakeDb(seed());
  const chat = handlers(db);
  const first = await chat.sendMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "stable-id", type: "text", text: "first payload" },
  });
  const originalCreatedAt = new Date("2026-12-01T10:00:00.000Z");
  db.store.get("groups/g1/messages/stable-id").createdAt = originalCreatedAt;
  const retry = await chat.sendMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "stable-id", type: "text", text: "different retry payload" },
  });

  assert.equal(first.messageId, retry.messageId);
  assert.equal(retry.message.createdAt, originalCreatedAt.toISOString());
  assert.equal(db.store.get("groups/g1/messages/stable-id").text, "first payload");
  assert.equal(
    [...db.store.keys()].filter((key) => key === "groups/g1/messages/stable-id").length,
    1,
  );
  await assert.rejects(
    chat.sendMessage({
      auth: { uid: "bob" },
      data: { groupId: "g1", messageId: "stable-id", type: "text", text: "claim it" },
    }),
    (error) => error.code === "already-exists",
  );
});

test("a registered document attachment sends with its server-verified filename", async () => {
  const db = fakeDb(seed());
  db.store.set("groups/g1/media/document-1", {
    uploaderId: "alice",
    mediaType: "file",
    originalPath: "groups/g1/alice/brief.pdf",
    fileName: "brief.pdf",
    status: "ready",
  });
  const result = await handlers(db).sendMessage({
    auth: { uid: "alice" },
    data: {
      groupId: "g1",
      messageId: "file-message",
      type: "file",
      mediaId: "document-1",
    },
  });
  const message = db.store.get("groups/g1/messages/file-message");
  assert.equal(message.text, "brief.pdf");
  assert.equal(message.mediaUrl, "groups/g1/alice/brief.pdf");
  assert.equal(message.type, "file");
  assert.equal(result.messageId, "file-message");
});

test("editing the newest message atomically updates the group preview", async () => {
  const db = fakeDb(seed());
  await handlers(db).editMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "latest", text: "corrected preview" },
  });
  assert.equal(db.store.get("groups/g1/messages/latest").text, "corrected preview");
  assert.equal(db.store.get("groups/g1").lastMessageText, "corrected preview");
});

test("delete creates an idempotent tombstone and clears the group preview", async () => {
  const db = fakeDb(seed());
  const chat = handlers(db);
  await chat.deleteMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "latest" },
  });
  const deleted = db.store.get("groups/g1/messages/latest");
  assert.ok(deleted.deletedAt);
  assert.equal(deleted.text, null);
  assert.equal(db.store.get("groups/g1").lastMessageText, "[deleted]");

  await chat.deleteMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "latest" },
  });
  assert.equal(db.store.get("groups/g1/messages/latest").deletedAt, deleted.deletedAt);
});

test("reaction toggles are user-scoped and counts stay consistent", async () => {
  const db = fakeDb(seed());
  const chat = handlers(db);
  const request = (uid) => ({
    auth: { uid },
    data: { groupId: "g1", messageId: "latest", reaction: "🔥" },
  });

  await chat.addReaction(request("alice"));
  await chat.addReaction(request("bob"));
  let message = db.store.get("groups/g1/messages/latest");
  assert.equal(message.reactions["🔥"], 2);
  assert.deepEqual(Object.keys(message.reactionUsers["🔥"]).sort(), ["alice", "bob"]);

  await chat.addReaction(request("alice"));
  message = db.store.get("groups/g1/messages/latest");
  assert.equal(message.reactions["🔥"], 1);
  assert.deepEqual(Object.keys(message.reactionUsers["🔥"]), ["bob"]);
});

test("pin and unpin enforce the member permission and remain reversible", async () => {
  const db = fakeDb(seed());
  const chat = handlers(db);
  await chat.pinMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "latest", pinned: true },
  });
  assert.ok(db.store.get("groups/g1/messages/latest").pinnedAt);

  await assert.rejects(
    chat.pinMessage({
      auth: { uid: "bob" },
      data: { groupId: "g1", messageId: "latest", pinned: true },
    }),
    (error) => error.code === "permission-denied",
  );

  await chat.pinMessage({
    auth: { uid: "alice" },
    data: { groupId: "g1", messageId: "latest", pinned: false },
  });
  assert.equal(db.store.get("groups/g1/messages/latest").pinnedAt, null);
});
