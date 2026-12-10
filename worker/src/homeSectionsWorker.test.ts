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
