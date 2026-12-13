import { describe, expect, test } from "vitest";
import homeSectionsModule from "./homeSectionsWorker.js";

const { createHomeSections } = homeSectionsModule as any;

class TestError extends Error {
  code: string;
  constructor(code: string, message: string) {
    super(message);
    this.code = code;
  }
}

function emptyDb() {
  const query: any = {
    where: () => query,
    limit: () => query,
    get: async () => ({ docs: [], exists: false }),
  };
  return { collection: () => query };
}

describe("Worker home sections", () => {
  test("returns honest empty sections when there is no real signal", async () => {
    const domain = createHomeSections({ db: emptyDb(), HttpsError: TestError });
    const result = await domain.getHomeSections({
      auth: { uid: "viewer" },
      data: { limit: 8 },
    });

    expect(Object.keys(result).sort()).toEqual(
      [
        "animeOfTheWeek",
        "freshestContent",
        "friendsActivity",
        "popularCharacters",
        "risingCreators",
      ].sort(),
    );
    for (const section of Object.values(result) as any[]) {
      expect(section.items).toEqual([]);
      expect(section.cursor).toBeNull();
      expect(section.hasMore).toBe(false);
    }
  });


  test("filters blocked creators from rising and freshest Home sections", async () => {
    const data: Record<string, Array<{ id: string; value: Record<string, unknown> }>> = {
      friendships: [{
        id: "viewer_blocked",
        value: { userIds: ["viewer", "blocked"], status: "blocked" },
      }],
      edits: [
        { id: "blocked-1", value: { creatorId: "blocked", status: "published", moderationStatus: "approved", caption: "Blocked one", createdAt: new Date("2026-12-10T10:00:00Z") } },
        { id: "blocked-2", value: { creatorId: "blocked", status: "published", moderationStatus: "approved", caption: "Blocked two", createdAt: new Date("2026-12-10T11:00:00Z") } },
        { id: "safe-1", value: { creatorId: "safe", status: "published", moderationStatus: "approved", caption: "Safe", createdAt: new Date("2026-12-10T09:00:00Z") } },
      ],
      fanWorks: [],
      groups: [
        { id: "blocked-group", value: { founderId: "blocked", isSearchable: true, name: "Blocked group", createdAt: new Date("2026-12-10T12:00:00Z") } },
        { id: "safe-group", value: { founderId: "safe", isSearchable: true, name: "Safe group", createdAt: new Date("2026-12-10T08:00:00Z") } },
      ],
      events: [],
    };
    const db = {
      collection(name: string) {
        return {
          doc(id: string) {
            return {
              async get() {
                return { exists: true, data: () => ({ username: id }) };
              },
            };
          },
          where(field: string, op: string, operand: unknown) {
            const filters = [{ field, op, operand }];
            const query: any = {
              where(nextField: string, nextOp: string, nextOperand: unknown) {
                filters.push({ field: nextField, op: nextOp, operand: nextOperand });
                return query;
              },
              limit(count: number) {
                query.count = count;
                return query;
              },
              async get() {
                const docs = (data[name] ?? [])
                  .filter((entry) => filters.every((filter) => {
                    const actual = entry.value[filter.field];
                    if (filter.op === "==") return actual === filter.operand;
                    if (filter.op === "in") return Array.isArray(filter.operand) && filter.operand.includes(actual);
                    if (filter.op === "array-contains") return Array.isArray(actual) && actual.includes(filter.operand);
                    return true;
                  }))
                  .slice(0, query.count ?? 20)
                  .map((entry) => ({ id: entry.id, data: () => entry.value }));
                return { docs };
              },
            };
            return query;
          },
          limit(count: number) {
            return {
              async get() {
                return { docs: (data[name] ?? []).slice(0, count).map((entry) => ({ id: entry.id, data: () => entry.value })) };
              },
            };
          },
        };
      },
    };
    const domain = createHomeSections({ db, HttpsError: TestError });

    const rising = await domain.getHomeSections({
      auth: { uid: "viewer" },
      data: { section: "risingCreators" },
    });
    const freshest = await domain.getHomeSections({
      auth: { uid: "viewer" },
      data: { section: "freshestContent" },
    });

    expect(rising.risingCreators.items).toEqual([]);
    expect(freshest.freshestContent.items.some((item: any) => item.id === "edit:blocked-1")).toBe(false);
    expect(freshest.freshestContent.items.some((item: any) => item.id === "groupJoin:blocked-group")).toBe(false);
    expect(freshest.freshestContent.items.some((item: any) => item.id === "edit:safe-1")).toBe(true);
    expect(freshest.freshestContent.items.some((item: any) => item.id === "groupJoin:safe-group")).toBe(true);
  });

  test("rejects anonymous callers and unknown sections", async () => {
    const domain = createHomeSections({ db: emptyDb(), HttpsError: TestError });

    await expect(
      domain.getHomeSections({ auth: {}, data: {} }),
    ).rejects.toMatchObject({ code: "unauthenticated" });
    await expect(
      domain.getHomeSections({
        auth: { uid: "viewer" },
        data: { section: "invented" },
      }),
    ).rejects.toMatchObject({ code: "invalid-argument" });
  });
});
