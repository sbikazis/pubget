import { describe, expect, test, vi } from "vitest";
import { createChatMediaDiscarder, createChatMediaRegistrar } from "./chatMedia";

class TestCallableError extends Error {
  constructor(public code: string, message: string) {
    super(message);
  }
}

function fakeDb(seed: Record<string, Record<string, unknown>>) {
  const store = new Map(Object.entries(seed));
  const makeCollection = (path: string): any => ({
    doc(id: string) {
      const docPath = `${path}/${id}`;
      return {
        path: docPath,
        collection(child: string) {
          return makeCollection(`${docPath}/${child}`);
        },
        async get() {
          const value = store.get(docPath);
          return { exists: value !== undefined, data: () => value };
        },
        async set(value: Record<string, unknown>, options?: { merge?: boolean }) {
          const current = store.get(docPath) ?? {};
          store.set(docPath, options?.merge ? { ...current, ...value } : value);
        },
        async update(value: Record<string, unknown>) {
          const current = store.get(docPath);
          if (!current) throw new Error("not-found");
          store.set(docPath, { ...current, ...value });
        },
      };
    },
    where(field: string, operator: string, value: unknown) {
      if (operator !== "==") throw new Error(`Unsupported test query operator: ${operator}`);
      return { kind: "query", path, field, value };
    },
  });
  const collection = (name: string) => makeCollection(name);
  return {
    store,
    collection,
    async runTransaction(callback: (transaction: any) => Promise<unknown>) {
      return callback({
        async get(ref: { path: string; kind?: string; field?: string; value?: unknown }) {
          if (ref.kind === "query") {
            const prefix = `${ref.path}/`;
            const docs = [...store.entries()]
              .filter(([path, data]) => path.startsWith(prefix) &&
                !path.slice(prefix.length).includes("/") &&
                data[ref.field!] === ref.value)
              .map(([path, data]) => ({
                id: path.slice(prefix.length),
                ref: { path },
                exists: true,
                data: () => data,
              }));
            return { empty: docs.length === 0, size: docs.length, docs };
          }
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


  test("treats a repeated registration for the same ready media object as idempotent", async () => {
    const key = "privateChats/chat-1/alice/photo.png";
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
      "privateChats/chat-1/media/media-1": {
        uploaderId: "alice",
        mediaType: "image",
        originalPath: key,
        status: "ready",
      },
    });
    const bucket = { head: vi.fn(async () => imageObject) };
    const register = createChatMediaRegistrar({
      db,
      bucket: bucket as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).resolves.toMatchObject({
      ok: true,
      mediaId: "media-1",
      mediaUrl: key,
    });
    expect(db.store.get("privateChats/chat-1/media/media-1")).toMatchObject({
      originalPath: key,
      status: "ready",
    });
  });

  test("rejects reuse of a media ID for a different uploaded object", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
      "privateChats/chat-1/media/media-1": {
        uploaderId: "alice",
        mediaType: "image",
        originalPath: "privateChats/chat-1/alice/old-photo.png",
        status: "ready",
      },
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: { head: vi.fn(async () => imageObject) } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request())).rejects.toMatchObject({
      code: "already-exists",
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

  test("registers a PDF document with a bounded safe filename", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
      "users/alice": { username: "Alice" },
      "users/bob": { username: "Bob" },
    });
    const bucket = {
      head: vi.fn(async () => ({
        size: 2048,
        httpMetadata: { contentType: "application/pdf" },
        customMetadata: {
          uploadedBy: "alice",
          scopeType: "privateChats",
          scopeId: "chat-1",
          mediaKind: "documents",
        },
      })),
    };
    const register = createChatMediaRegistrar({
      db,
      bucket: bucket as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register({
      auth: { uid: "alice" },
      data: {
        scopeType: "privateChats",
        scopeId: "chat-1",
        mediaId: "document-1",
        key: "privateChats/chat-1/alice/brief.pdf",
        mediaType: "file",
        fileName: "brief.pdf",
      },
    })).resolves.toMatchObject({ ok: true, mediaType: "file" });
    expect(db.store.get("privateChats/chat-1/media/document-1")).toMatchObject({
      mediaType: "file",
      fileName: "brief.pdf",
      originalPath: "privateChats/chat-1/alice/brief.pdf",
      status: "ready",
      derivativeStatus: "ready",
      sizeBytes: 2048,
    });
  });

  test("registers group media only for an active member", async () => {
    const db = fakeDb({
      "users/alice": { moderationState: "clear" },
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

  test("rejects media registration from an actively restricted group member", async () => {
    const db = fakeDb({
      "users/alice": {
        moderationState: "restricted",
        restrictedUntil: new Date(Date.now() + 60_000),
      },
      "groups/group-1": { deletionPending: false },
      "groups/group-1/members/alice": { role: "ronin" },
    });
    const register = createChatMediaRegistrar({
      db,
      bucket: { head: vi.fn(async () => ({
        ...imageObject,
        customMetadata: {
          uploadedBy: "alice",
          scopeType: "groups",
          scopeId: "group-1",
          mediaKind: "image",
        },
      })) } as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });

    await expect(register(request("groups", "group-1"))).rejects.toMatchObject({
      code: "permission-denied",
    });
    expect(db.store.has("groups/group-1/media/media-1")).toBe(false);
  });

  test("rejects media registration from an actively restricted private-chat participant", async () => {
    const db = fakeDb({
      "users/alice": {
        username: "Alice",
        moderationState: "restricted",
        restrictedUntil: new Date(Date.now() + 60_000),
      },
      "users/bob": { username: "Bob" },
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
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
      "users/alice": { username: "Alice", moderationState: "clear" },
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

  test("queues cleanup for an R2 upload whose registration never created metadata", async () => {
    const db = fakeDb({
      "privateChats/chat-1": { participantIds: ["alice", "bob"] },
    });
    const bucket = {
      head: vi.fn(async () => ({
        customMetadata: {
          uploadedBy: "alice",
          scopeType: "privateChats",
          scopeId: "chat-1",
          mediaKind: "image",
        },
      })),
    };
    const discard = createChatMediaDiscarder({
      db,
      bucket: bucket as any,
      FieldValue: { serverTimestamp: () => "server-time" },
      HttpsError: TestCallableError,
    });
    await expect(discard({
      auth: { uid: "alice" },
      data: {
        scopeType: "privateChats",
        scopeId: "chat-1",
        mediaId: "media-orphan",
        key: "privateChats/chat-1/alice/photo.jpg",
      },
    })).resolves.toMatchObject({ ok: true, queued: true });
    const cleanup = db.store.get("chatMediaCleanup/orphan_privateChats_chat-1_media-orphan") as {
      keys?: string[];
      status?: string;
    };
    expect(cleanup.status).toBe("pending");
    expect(cleanup.keys).toEqual(expect.arrayContaining([
      "privateChats/chat-1/alice/photo.jpg",
      "privateChats/chat-1/alice/photo_thumb.jpg",
      "privateChats/chat-1/alice/photo_medium.jpg",
    ]));
  });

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
    const cleanup = [...db.store.entries()].find(([key]) => key.startsWith("chatMediaCleanup/"))?.[1] as {
      keys?: string[];
    } | undefined;
    expect(cleanup?.keys).toEqual(expect.arrayContaining([
      "privateChats/chat-1/alice/photo.png",
      "privateChats/chat-1/alice/photo_thumb.jpg",
      "privateChats/chat-1/alice/photo_medium.jpg",
    ]));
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

  test.each(["privateChats", "groups"] as const)(
    "refuses to discard %s media referenced by a message with a different document ID",
    async (scopeType) => {
      const scopeId = scopeType === "groups" ? "group-1" : "chat-1";
      const messagePath = `${scopeType}/${scopeId}/messages/message-doc-id`;
      const mediaPath = `${scopeType}/${scopeId}/media/media-1`;
      const seed: Record<string, Record<string, unknown>> = {
        [`${scopeType}/${scopeId}`]: scopeType === "groups"
          ? { deletionPending: false }
          : { participantIds: ["alice", "bob"] },
        [messagePath]: { senderId: "alice", mediaId: "media-1", deletedAt: null },
        [mediaPath]: {
          ...readyMedia,
          originalPath: `${scopeType}/${scopeId}/alice/photo.png`,
        },
      };
      if (scopeType === "groups") {
        seed[`groups/group-1/members/alice`] = { role: "ronin" };
      }
      const db = fakeDb(seed);
      const discard = createChatMediaDiscarder({
        db, FieldValue: { serverTimestamp: () => "server-time" }, HttpsError: TestCallableError,
      });

      await expect(discard({
        auth: { uid: "alice" },
        data: { scopeType, scopeId, mediaId: "media-1" },
      })).rejects.toMatchObject({ code: "failed-precondition" });
      expect(db.store.get(mediaPath)).toMatchObject({ status: "ready" });
      expect([...db.store.keys()].some((key) => key.startsWith("chatMediaCleanup/"))).toBe(false);
    },
  );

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
