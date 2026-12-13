import { describe, expect, test, vi } from "vitest";
import { createChatMediaDiscarder, createChatMediaRegistrar } from "./chatMedia";

class TestCallableError extends Error {
  constructor(public code: string, message: string) {
    super(message);
  }
}

function fakeDb(seed: Record<string, Record<string, unknown>>) {
  const store = new Map(Object.entries(seed));
  const collection = (name: string) => ({
    doc(id: string) {
      const path = `${name}/${id}`;
      return {
        path,
        collection(child: string) {
          return {
            doc(childId: string) {
              const childPath = `${path}/${child}/${childId}`;
              return { path: childPath };
            },
          };
        },
      };
    },
  });
  return {
    store,
    collection,
    async runTransaction(callback: (transaction: any) => Promise<unknown>) {
      return callback({
        async get(ref: { path: string }) {
          const value = store.get(ref.path);
          return {
            exists: value !== undefined,
            data: () => value,
          };
        },
        create(ref: { path: string }, value: Record<string, unknown>) {
          if (store.has(ref.path)) throw new Error("already-exists");
          store.set(ref.path, value);
        },
        update(ref: { path: string }, value: Record<string, unknown>) {
          const current = store.get(ref.path);
          if (!current) throw new Error("not-found");
          store.set(ref.path, { ...current, ...value });
        },
        set(ref: { path: string }, value: Record<string, unknown>, _options?: unknown) {
          store.set(ref.path, { ...(store.get(ref.path) ?? {}), ...value });
        },
      });
    },
  };
}

const imageObject = {
  size: 5120,
  httpMetadata: { contentType: "image/png" },
  customMetadata: {
    uploadedBy: "alice",
    scopeType: "privateChats",
    scopeId: "chat-1",
    mediaKind: "image",
  },
};

const request = (scopeType = "privateChats", scopeId = "chat-1") => ({
  auth: { uid: "alice" },
  data: {
    scopeType,
    scopeId,
    mediaId: "media-1",
    key: `${scopeType}/${scopeId}/alice/photo.png`,
    mediaType: "image",
  },
});

describe("server-owned chat media registration", () => {
  test("registers a verified private-chat R2 object for a participant", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
    });
    const bucket = { head: vi.fn(async () => imageObject) };
    const register = createChatMediaRegistrar({
      db,
      bucket: bucket as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    const result = await register(request());

    expect(result).toMatchObject({
      ok: true,
      mediaId: "media-1",
      mediaType: "image",
      mediaUrl: "privateChats/chat-1/alice/photo.png",
    });
    expect(db.store.get("privateChats/chat-1/media/media-1")).toMatchObject({
      uploaderId: "alice",
      mediaType: "image",
      originalPath: "privateChats/chat-1/alice/photo.png",
      thumbnailPath: "privateChats/chat-1/alice/photo.png",
      mediumPath: "privateChats/chat-1/alice/photo.png",
      status: "ready",
      mediaBackend: "r2",
      contentType: "image/png",
      sizeBytes: 5120,
    });
  });


  test("rejects private-chat media after either participant blocks the relationship", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
      "friendships/5:alice3:bob": {
        userA: "alice",
        userB: "bob",
        userIds: ["alice", "bob"],
        status: "blocked",
        blockedBy: "bob",
      },
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: { head: vi.fn(async () => imageObject) } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).rejects.toMatchObject({
      code: "permission-denied",
    });
    expect(db.store.has("privateChats/chat-1/media/media-1")).toBe(false);
  });

  test("rejects private-chat media when the recipient changes to friends-only", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob", whoCanMessageMe: "friends" },
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: { head: vi.fn(async () => imageObject) } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).rejects.toMatchObject({
      code: "permission-denied",
    });
    expect(db.store.has("privateChats/chat-1/media/media-1")).toBe(false);
  });

  test("registers group media only for an active member", async () => {
    const db = fakeDb({
      "groups/group-1": { deletionPending: false },
      "groups/group-1/members/alice": { role: "ronin" },
    });
    const bucket = {
      head: vi.fn(async () => ({
        ...imageObject,
        customMetadata: {
          uploadedBy: "alice",
          scopeType: "groups",
          scopeId: "group-1",
          mediaKind: "image",
        },
      })),
    };
    const register = createChatMediaRegistrar({
      db,
      bucket: bucket as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request("groups", "group-1"))).resolves.toMatchObject({
      ok: true,
      mediaType: "image",
    });
    expect(db.store.has("groups/group-1/media/media-1")).toBe(true);
  });

  test("stores GIF attachments as image media while preserving the message type", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
    });
    const bucket = {
      head: vi.fn(async () => ({
        size: 4096,
        httpMetadata: { contentType: "image/gif" },
        customMetadata: {
          uploadedBy: "alice",
          scopeType: "privateChats",
          scopeId: "chat-1",
          mediaKind: "image",
        },
      })),
    };
    const register = createChatMediaRegistrar({
      db,
      bucket: bucket as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    const result = await register({
      ...request(),
      data: { ...request().data, mediaType: "gif", key: "privateChats/chat-1/alice/animation.gif" },
    });

    expect(result).toMatchObject({ ok: true, mediaType: "gif" });
    expect(db.store.get("privateChats/chat-1/media/media-1")).toMatchObject({
      mediaType: "image",
      contentType: "image/gif",
      thumbnailPath: "privateChats/chat-1/alice/animation.gif",
      mediumPath: "privateChats/chat-1/alice/animation.gif",
    });
  });

  test("rejects a non-participant and does not write metadata", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["bob", "carol"] },
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: { head: vi.fn(async () => imageObject) } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).rejects.toMatchObject({
      code: "permission-denied",
    });
    expect(db.store.has("privateChats/chat-1/media/media-1")).toBe(false);
  });

  test("rejects an R2 object whose uploader or conversation metadata differs", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: {
        head: vi.fn(async () => ({
          ...imageObject,
          customMetadata: { ...imageObject.customMetadata, uploadedBy: "bob" },
        })),
      } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).rejects.toMatchObject({
      code: "permission-denied",
    });
    expect(db.store.has("privateChats/chat-1/media/media-1")).toBe(false);
  });

  test("is idempotent for the same completed upload but rejects media ID reuse", async () => {
    const key = "privateChats/chat-1/alice/photo.png";
    const existing = {
      mediaId: "media-1",
      uploaderId: "alice",
      mediaType: "image",
      originalPath: key,
      status: "ready",
    };
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
      "privateChats/chat-1/media/media-1": existing,
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: { head: vi.fn(async () => imageObject) } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).resolves.toMatchObject({ ok: true });
    expect(db.store.get("privateChats/chat-1/media/media-1")).toEqual(existing);
  });
});


describe("safe discard of uncommitted chat media", () => {
  const readyMedia = {
    mediaId: "media-1",
    uploaderId: "alice",
    originalPath: "privateChats/chat-1/alice/photo.png",
    thumbnailPath: "privateChats/chat-1/alice/photo.png",
    mediumPath: "privateChats/chat-1/alice/photo.png",
    status: "ready",
  };

  test("queues cleanup for sender-owned private media with no committed message", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "privateChats/chat-1/media/media-1": readyMedia,
    });
    const discard = createChatMediaDiscarder({
      db, FieldValue: { serverTimestamp: () => "server-time" }, HttpsError: TestCallableError,
    });
    await expect(discard({
      auth: { uid: "alice" },
      data: { scopeType: "privateChats", scopeId: "chat-1", mediaId: "media-1" },
    })).resolves.toMatchObject({ ok: true, mediaId: "media-1" });
    expect(db.store.get("privateChats/chat-1/media/media-1")).toMatchObject({
      status: "deleting", deletionRequestedAt: "server-time",
    });
    expect([...db.store.keys()].some((key) => key.startsWith("chatMediaCleanup/"))).toBe(true);
  });

  test("refuses to discard media once its message exists", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "privateChats/chat-1/messages/media-1": { senderId: "alice", mediaId: "media-1" },
      "privateChats/chat-1/media/media-1": readyMedia,
    });
    const discard = createChatMediaDiscarder({
      db, FieldValue: { serverTimestamp: () => "server-time" }, HttpsError: TestCallableError,
    });
    await expect(discard({
      auth: { uid: "alice" },
      data: { scopeType: "privateChats", scopeId: "chat-1", mediaId: "media-1" },
    })).rejects.toMatchObject({ code: "failed-precondition" });
    expect(db.store.get("privateChats/chat-1/media/media-1")).toMatchObject({ status: "ready" });
    expect([...db.store.keys()].some((key) => key.startsWith("chatMediaCleanup/"))).toBe(false);
  });

  test("refuses another participant's media", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "privateChats/chat-1/media/media-1": readyMedia,
    });
    const discard = createChatMediaDiscarder({
      db, FieldValue: { serverTimestamp: () => "server-time" }, HttpsError: TestCallableError,
    });
    await expect(discard({
      auth: { uid: "bob" },
      data: { scopeType: "privateChats", scopeId: "chat-1", mediaId: "media-1" },
    })).rejects.toMatchObject({ code: "permission-denied" });
  });

  test("supports group media only for an active group member", async () => {
    const db = fakeDb({
      "groups/group-1": { deletionPending: false },
      "groups/group-1/members/alice": { role: "ronin" },
      "groups/group-1/media/media-1": {
        ...readyMedia, originalPath: "groups/group-1/alice/photo.png",
      },
    });
    const discard = createChatMediaDiscarder({
      db, FieldValue: { serverTimestamp: () => "server-time" }, HttpsError: TestCallableError,
    });
    await expect(discard({
      auth: { uid: "alice" },
      data: { scopeType: "groups", scopeId: "group-1", mediaId: "media-1" },
    })).resolves.toMatchObject({ ok: true });
    expect(db.store.get("groups/group-1/media/media-1")).toMatchObject({ status: "deleting" });
  });
});
