import { describe, expect, it, vi } from "vitest";
import { processChatMediaCleanupBatch } from "./chatMediaCleanup";

function fakeDb(seed: Record<string, unknown>) {
  const store = new Map(Object.entries(seed));
  const document = (path: string) => ({
    path,
    async delete() { store.delete(path); },
    async update(patch: Record<string, unknown>) {
      store.set(path, { ...(store.get(path) as object ?? {}), ...patch });
    },
  });
  const collection = (path: string) => ({
    doc(id: string) {
      const docPath = `${path}/${id}`;
      return {
        ...document(docPath),
        collection(name: string) { return collection(`${docPath}/${name}`); },
      };
    },
    where(field: string, op: string, value: unknown) {
      if (field !== "status" || op !== "==" || value !== "pending") {
        throw new Error("Unexpected cleanup query");
      }
      return {
        limit(count: number) {
          return {
            async get() {
              const docs = [...store.entries()]
                .filter(([path, value]) =>
                  path.startsWith("chatMediaCleanup/") &&
                  (value as { status?: string }).status === "pending")
                .slice(0, count)
                .map(([path, value]) => ({
                  ref: document(path),
                  data: () => value,
                }));
              return { docs };
            },
          };
        },
      };
    },
  });
  return { store, collection };
}

describe("chat media cleanup outbox", () => {
  it("deletes only scoped R2 keys and removes metadata and job after success", async () => {
    const db = fakeDb({
      "chatMediaCleanup/groups_club_m1": {
        scopeType: "groups",
        scopeId: "club",
        mediaId: "m1",
        keys: [
          "groups/club/alice/original.jpg",
          "groups/club/alice/medium.jpg",
          "groups/club/alice/original.jpg",
          "privateChats/other/alice/do-not-delete.jpg",
        ],
        status: "pending",
        attempts: 0,
      },
      "groups/club/media/m1": { status: "deleting" },
    });
    const deleted: string[] = [];
    const bucket = { delete: vi.fn(async (key: string) => { deleted.push(key); }) };

    const result = await processChatMediaCleanupBatch({
      db: db as never,
      bucket: bucket as never,
    });

    expect(result).toEqual({ scanned: 1, cleaned: 1, retried: 0 });
    expect(deleted).toEqual([
      "groups/club/alice/original.jpg",
      "groups/club/alice/medium.jpg",
    ]);
    expect(db.store.has("groups/club/media/m1")).toBe(false);
    expect(db.store.has("chatMediaCleanup/groups_club_m1")).toBe(false);
  });

  it("retains pending work and increments attempts when R2 deletion fails", async () => {
    const db = fakeDb({
      "chatMediaCleanup/private_chat_m2": {
        scopeType: "privateChats",
        scopeId: "chat",
        mediaId: "m2",
        keys: ["privateChats/chat/alice/voice.m4a"],
        status: "pending",
        attempts: 2,
      },
      "privateChats/chat/media/m2": { status: "deleting" },
    });
    const bucket = { delete: vi.fn(async () => { throw new Error("R2 unavailable"); }) };

    const result = await processChatMediaCleanupBatch({
      db: db as never,
      bucket: bucket as never,
    });

    expect(result).toEqual({ scanned: 1, cleaned: 0, retried: 1 });
    expect(db.store.get("chatMediaCleanup/private_chat_m2")).toMatchObject({
      status: "pending",
      attempts: 3,
      lastError: "Error: R2 unavailable",
    });
    expect(db.store.get("privateChats/chat/media/m2")).toEqual({ status: "deleting" });
  });
});
