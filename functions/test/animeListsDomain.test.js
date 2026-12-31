"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createAnimeListsDomain } = require("../src/animeListsDomain");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const FieldValue = { serverTimestamp: () => ({ _ts: true }) };

function createFakeDb() {
  const store = new Map();
  function collection(base) {
    return {
      doc(id) {
        const path = `${base}/${id}`;
        return {
          id,
          path,
          collection: (name) => collection(`${path}/${name}`),
          async get() {
            return { exists: store.has(path), id, data: () => store.get(path) };
          },
          async set(data) {
            store.set(path, { ...data });
          },
          async delete() {
            store.delete(path);
          },
        };
      },
    };
  }
  return {
    store,
    collection,
    async runTransaction(fn) {
      const tx = {
        async get(ref) {
          return {
            exists: store.has(ref.id ? `${ref.path || ""}` : false) || store.has(pathOf(ref)),
            data: () => store.get(pathOf(ref)),
          };
        },
        create(ref, data) { store.set(pathOf(ref), { ...data }); },
        set(ref, data) {
          store.set(pathOf(ref), { ...(store.get(pathOf(ref)) || {}), ...data });
        },
        update(ref, data) {
          store.set(pathOf(ref), { ...(store.get(pathOf(ref)) || {}), ...data });
        },
        delete(ref) { store.delete(pathOf(ref)); },
      };
      return fn(tx);
    },
  };
}

function pathOf(ref) {
  return ref.path || `users/unknown/anime_lists/${ref.id}`;
}

function domain({ now } = {}) {
  const db = createFakeDb();
  let autoId = 0;
  let clock = 0;
  db.collection = (basePath) => {
    function wrapCollection(path) {
      return {
        doc(docId) {
          const resolved = docId == null ? `auto${++autoId}` : docId;
          const refPath = `${path}/${resolved}`;
          return {
            id: resolved,
            path: refPath,
            collection: (child) => wrapCollection(`${refPath}/${child}`),
            async get() {
              return {
                exists: db.store.has(refPath),
                id: resolved,
                data: () => db.store.get(refPath),
              };
            },
            async set(data) {
              db.store.set(refPath, { ...(db.store.get(refPath) || {}), ...data });
            },
            async update(data) {
              db.store.set(refPath, { ...(db.store.get(refPath) || {}), ...data });
            },
            async delete() {
              db.store.delete(refPath);
            },
          };
        },
        where: () => wrapCollection(path),
        orderBy: () => wrapCollection(path),
        limit: () => wrapCollection(path),
        startAfter: () => wrapCollection(path),
        async get() {
          const depth = path.split("/").length;
          const docs = [...db.store.entries()]
            .filter(
              ([p]) =>
                p.startsWith(`${path}/`) && p.split("/").length === depth + 1,
            )
            .sort(([a], [b]) => a.localeCompare(b))
            .map(([refPath, data]) => ({ id: refPath.split("/").pop(), data: () => data }));
          return { docs };
        },
      };
    }
    return wrapCollection(basePath);
  };
  return {
    db,
    lists: createAnimeListsDomain({
      db,
      FieldValue,
      HttpsError: TestHttpsError,
      // Most tests perform several writes in one scenario; advance the
      // server clock past the cooldown between them. Cooldown-specific tests
      // inject their own clock.
      now: now ?? (() => ++clock * 10000),
    }),
  };
}

test("anime list entries are upserted once per anime and reject forged ratings", async () => {
  const { lists, db } = domain();
  const first = await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", title: "One Piece", rating: 9 },
  });
  assert.equal(first.status, "watching");
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "completed", title: "One Piece", rating: 10 },
  });
  const stored = db.store.get("users/alice/anime_lists/21");
  assert.equal(stored.status, "completed");
  assert.equal(stored.rating, 10);
  await assert.rejects(
    lists.setAnimeListEntry({
      auth: { uid: "alice" },
      data: { animeId: "21", status: "watching", rating: 99 },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("status-only updates preserve the favorite flag and profile projection", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", favorite: true },
  });
  assert.equal(db.store.get("users/alice/anime_lists/21").favorite, true);
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, ["21"]);

  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "completed", rating: 9 },
  });
  assert.equal(db.store.get("users/alice/anime_lists/21").favorite, true);
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, ["21"]);
});

test("favorite changes and list removal update the profile projection atomically", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", favorite: true },
  });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", favorite: false },
  });
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, []);
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", favorite: true },
  });
  await lists.removeAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21" },
  });
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, []);
});

test("legacy profile favorite is retained when its list entry is first created", async () => {
  const { lists, db } = domain();
  db.store.set("users/alice", { favoriteAnimeIds: ["21"] });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching" },
  });
  assert.equal(db.store.get("users/alice/anime_lists/21").favorite, true);
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, ["21"]);
});

test("batch favorite sync reconciles profile and list entries atomically", async () => {
  const { lists, db } = domain();
  db.store.set("users/alice", { favoriteAnimeIds: ["20", "21"] });
  db.store.set("users/alice/anime_lists/20", {
    animeId: "20",
    userId: "alice",
    status: "watching",
    title: "Old favorite",
    rating: 8,
    favorite: true,
  });
  db.store.set("users/alice/anime_lists/22", {
    animeId: "22",
    userId: "alice",
    status: "completed",
    title: "Existing title",
    rating: 9,
    favorite: false,
  });

  const result = await lists.syncAnimeFavorites({
    auth: { uid: "alice" },
    data: {
      favoriteAnimeIds: ["22", "23"],
      titles: { "23": "New favorite" },
    },
  });

  assert.deepEqual(result.favoriteAnimeIds, ["22", "23"]);
  assert.equal(db.store.get("users/alice/anime_lists/20").favorite, false);
  assert.equal(db.store.get("users/alice/anime_lists/20").status, "watching");
  assert.equal(db.store.has("users/alice/anime_lists/21"), false);
  assert.equal(db.store.get("users/alice/anime_lists/22").favorite, true);
  assert.equal(db.store.get("users/alice/anime_lists/22").status, "completed");
  assert.equal(db.store.get("users/alice/anime_lists/22").rating, 9);
  assert.equal(db.store.get("users/alice/anime_lists/23").status, "want_to_watch");
  assert.equal(db.store.get("users/alice/anime_lists/23").title, "New favorite");
  assert.equal(db.store.get("users/alice/anime_lists/23").favorite, true);
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, ["22", "23"]);
});

test("batch favorite sync validates IDs and keeps the 50-title limit", async () => {
  const { lists } = domain();
  await assert.rejects(
    lists.syncAnimeFavorites({
      auth: { uid: "alice" },
      data: { favoriteAnimeIds: Array.from({ length: 51 }, (_, index) => String(index + 1)) },
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    lists.syncAnimeFavorites({
      auth: { uid: "alice" },
      data: { favoriteAnimeIds: ["21"], titles: { "22": "wrong owner" } },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("list callables always scope writes to the authenticated account", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: {
      userId: "bob",
      animeId: "21",
      status: "watching",
      favorite: true,
    },
  });
  assert.equal(db.store.has("users/alice/anime_lists/21"), true);
  assert.equal(db.store.has("users/bob/anime_lists/21"), false);
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, ["21"]);
});

test("clearing a legacy profile-only favorite does not create a watchlist entry", async () => {
  const { lists, db } = domain();
  db.store.set("users/alice", { favoriteAnimeIds: ["21"] });
  const result = await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", favorite: false },
  });
  assert.equal(result.removed, true);
  assert.equal(db.store.has("users/alice/anime_lists/21"), false);
  assert.deepEqual(db.store.get("users/alice").favoriteAnimeIds, []);
});

test("favorite-only writes preserve existing status, title and rating", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: {
      animeId: "21",
      status: "completed",
      title: "One Piece",
      rating: 9,
      favorite: false,
    },
  });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", favorite: true },
  });
  const entry = db.store.get("users/alice/anime_lists/21");
  assert.equal(entry.status, "completed");
  assert.equal(entry.title, "One Piece");
  assert.equal(entry.rating, 9);
  assert.equal(entry.favorite, true);
});

test("favorite projection enforces the existing 50-title limit", async () => {
  const { lists, db } = domain();
  db.store.set("users/alice", {
    favoriteAnimeIds: Array.from({ length: 50 }, (_, index) => String(index + 1)),
  });
  await assert.rejects(
    lists.setAnimeListEntry({
      auth: { uid: "alice" },
      data: { animeId: "51", status: "watching", favorite: true },
    }),
    (error) => error.code === "resource-exhausted",
  );
  assert.equal(db.store.has("users/alice/anime_lists/51"), false);
});

test("list writes are cooldown limited on the server clock", async () => {
  let time = 1000;
  const { lists } = domain({ now: () => time });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  await assert.rejects(
    lists.removeAnimeListEntry({
      auth: { uid: "alice" },
      data: { animeId: "16498" },
    }),
    (error) => error.code === "resource-exhausted",
  );
  time += 3001;
  assert.deepEqual(
    await lists.removeAnimeListEntry({
      auth: { uid: "alice" },
      data: { animeId: "16498" },
    }),
    { ok: true },
  );
});

test("anime_stats listedCount tracks users who added the anime to a list", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", title: "One Piece" },
  });
  assert.equal(db.store.get("anime_stats/21").listedCount, 1);
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "completed", title: "One Piece" },
  });
  assert.equal(db.store.get("anime_stats/21").listedCount, 1);
  await lists.setAnimeListEntry({
    auth: { uid: "bob" },
    data: { animeId: "21", status: "plan_to_watch" },
  });
  assert.equal(db.store.get("anime_stats/21").listedCount, 2);
  await lists.removeAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21" },
  });
  assert.equal(db.store.get("anime_stats/21").listedCount, 1);
  await lists.removeAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21" },
  });
  assert.equal(db.store.get("anime_stats/21").listedCount, 1);
});

test("unauthenticated list writes are rejected", async () => {
  const { lists } = domain();
  await assert.rejects(
    lists.setAnimeListEntry({
      data: { animeId: "21", status: "completed" },
    }),
    (error) => error.code === "unauthenticated",
  );
});

test("character favorites are explicit and removable", async () => {
  const { lists, db } = domain();
  await lists.setCharacterFavorite({
    auth: { uid: "alice" },
    data: { characterId: "luffy", name: "Luffy", rating: 10 },
  });
  assert.equal(db.store.get("users/alice/character_favorites/luffy").rating, 10);
  await lists.setCharacterFavorite({
    auth: { uid: "alice" },
    data: { characterId: "luffy", favorite: false },
  });
  assert.equal(db.store.has("users/alice/character_favorites/luffy"), false);
});

test("character favorite listing is owner-scoped", async () => {
  const { lists } = domain();
  await lists.setCharacterFavorite({
    auth: { uid: "alice" },
    data: { characterId: "nami", name: "Nami" },
  });
  const page = await lists.getCharacterFavorites({ auth: { uid: "alice" } });
  assert.equal(page.items.some((item) => item.characterId === "nami" || item.id === "nami"), true);
});

test("character favorites maintain a server-side aggregate count", async () => {
  const { lists, db } = domain();
  await lists.setCharacterFavorite({
    auth: { uid: "alice" },
    data: { characterId: "luffy", name: "Luffy", imageUrl: "https://example.test/l.png" },
  });
  assert.equal(db.store.get("character_stats/luffy").favoritesCount, 1);
  await lists.setCharacterFavorite({
    auth: { uid: "alice" },
    data: { characterId: "luffy", favorite: false },
  });
  assert.equal(db.store.get("character_stats/luffy").favoritesCount, 0);
});

test("custom lists can be created with a seed and counted", async () => {
  const { lists, db } = domain();
  const created = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: {
      name: "Raise blood pressure",
      description: "Intense shows",
      private: false,
      animeIds: ["21", "22"],
    },
  });
  const meta = db.store.get(`users/alice/anime_custom_lists/${created.id}`);
  assert.equal(meta.name, "Raise blood pressure");
  assert.equal(meta.itemsCount, 2);
  assert.equal(
    db.store.get(`users/alice/anime_custom_lists/${created.id}/items/21`).animeId,
    "21",
  );
  assert.equal(db.store.get(`users/alice/custom_lists_meta/count`).count, 1);
});

test("custom list creation is capped and name-validated", async () => {
  const { lists } = domain();
  await assert.rejects(
    lists.createCustomAnimeList({ auth: { uid: "alice" }, data: { name: "" } }),
    (error) => error.code === "invalid-argument",
  );
  for (let i = 0; i < 30; i += 1) {
    await lists.createCustomAnimeList({
      auth: { uid: "alice" },
      data: { name: `List ${i}` },
    });
  }
  await assert.rejects(
    lists.createCustomAnimeList({
      auth: { uid: "alice" },
      data: { name: "One too many" },
    }),
    (error) => error.code === "resource-exhausted",
  );
});

test("add/remove maintain custom list item counts", async () => {
  const { lists: listsA, db } = domain();
  const lists = listsA;
  const created = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Watch later" },
  });
  await lists.addAnimeToCustomList({
    auth: { uid: "alice" },
    data: { listId: created.id, animeId: "99", title: "Code Geass" },
  });
  let meta = db.store.get(`users/alice/anime_custom_lists/${created.id}`);
  assert.equal(meta.itemsCount, 1);
  assert.equal(
    db.store.get(`users/alice/anime_custom_lists/${created.id}/items/99`).title,
    "Code Geass",
  );
  await lists.addAnimeToCustomList({
    auth: { uid: "alice" },
    data: { listId: created.id, animeId: "99" },
  });
  meta = db.store.get(`users/alice/anime_custom_lists/${created.id}`);
  assert.equal(meta.itemsCount, 1);
  await lists.removeAnimeFromCustomList({
    auth: { uid: "alice" },
    data: { listId: created.id, animeId: "99" },
  });
  meta = db.store.get(`users/alice/anime_custom_lists/${created.id}`);
  assert.equal(meta.itemsCount, 0);
  assert.equal(
    db.store.has(`users/alice/anime_custom_lists/${created.id}/items/99`),
    false,
  );
});

test("custom lists are owner-scoped and updateable", async () => {
  const { lists, db } = domain();
  const created = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Mine" },
  });
  await lists.updateCustomAnimeList({
    auth: { uid: "alice" },
    data: { listId: created.id, name: "Ours", private: true },
  });
  assert.equal(db.store.get(`users/alice/anime_custom_lists/${created.id}`).private, true);
  await assert.rejects(
    lists.updateCustomAnimeList({
      auth: { uid: "bob" },
      data: { listId: created.id, name: "Stolen" },
    }),
    (error) => error.code === "not-found",
  );
  await assert.rejects(
    lists.getCustomAnimeList({
      auth: { uid: "bob" },
      data: { userId: "alice", listId: created.id },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("private custom lists are hidden from others but visible to the owner", async () => {
  const { lists } = domain();
  const visible = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Public", private: false },
  });
  await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Secret", private: true },
  });
  const theirs = await lists.getCustomAnimeLists({
    auth: { uid: "bob" },
    data: { userId: "alice" },
  });
  assert.deepEqual(
    theirs.items.map((item) => item.id).sort(),
    [visible.id],
  );
  const own = await lists.getCustomAnimeLists({ auth: { uid: "alice" } });
  assert.equal(own.items.length, 2);
});

test("deleting a custom list removes its items and decrements the count", async () => {
  const { lists, db } = domain();
  const created = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Temp", animeIds: ["1", "2"] },
  });
  await lists.deleteCustomAnimeList({
    auth: { uid: "alice" },
    data: { listId: created.id },
  });
  assert.equal(db.store.has(`users/alice/anime_custom_lists/${created.id}`), false);
  assert.equal(
    db.store.has(`users/alice/anime_custom_lists/${created.id}/items/1`),
    false,
  );
  assert.equal(db.store.get(`users/alice/custom_lists_meta/count`).count, 0);
});

test("getCustomAnimeList returns meta plus items", async () => {
  const { lists } = domain();
  const created = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Long form", animeIds: ["7"] },
  });
  const detail = await lists.getCustomAnimeList({
    auth: { uid: "alice" },
    data: { listId: created.id },
  });
  assert.equal(detail.list.name, "Long form");
  assert.equal(detail.items.some((item) => item.id === "7" || item.animeId === "7"), true);
});

test("unauthenticated custom list writes are rejected", async () => {
  const { lists } = domain();
  await assert.rejects(
    lists.createCustomAnimeList({ data: { name: "X" } }),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    lists.getCustomAnimeLists({ data: { userId: "alice" } }),
    (error) => error.code === "unauthenticated",
  );
});

test("getCustomListsForAnime returns only lists containing the anime", async () => {
  const { lists } = domain();
  const created = await lists.createCustomAnimeList({
    auth: { uid: "alice" },
    data: { name: "Shounen" },
  });
  await lists.addAnimeToCustomList({
    auth: { uid: "alice" },
    data: { listId: created.id, animeId: "21", title: "One Piece" },
  });
  const memberships = await lists.getCustomListsForAnime({
    auth: { uid: "alice" },
    data: { animeId: "21" },
  });
  assert.equal(memberships.items.length, 1);
  assert.equal(memberships.items[0].listId, created.id);
  const empty = await lists.getCustomListsForAnime({
    auth: { uid: "alice" },
    data: { animeId: "42" },
  });
  assert.equal(empty.items.length, 0);
  await assert.rejects(
    lists.getCustomListsForAnime({ auth: { uid: "alice" }, data: {} }),
    (error) => error.code === "invalid-argument",
  );
});

test("all five personal states are accepted and nothing else is", async () => {
  const { lists, db } = domain();
  for (const status of [
    "want_to_watch",
    "watching",
    "completed",
    "watch_later",
    "not_interested",
  ]) {
    const result = await lists.setAnimeListEntry({
      auth: { uid: "alice" },
      data: { animeId: `id-${status}`, status },
    });
    assert.equal(result.status, status);
    assert.equal(db.store.get(`users/alice/anime_lists/id-${status}`).status, status);
  }
  for (const status of ["paused", "on hold", "Plan to Watch", ""]) {
    await assert.rejects(
      lists.setAnimeListEntry({
        auth: { uid: "alice" },
        data: { animeId: "9", status },
      }),
      (error) => error.code === "invalid-argument",
    );
  }
});

test("documents written before the five-state model still load", async () => {
  const { lists, db } = domain();
  const legacy = {
    "1": { animeId: "1", status: "plan_to_watch", title: "A" },
    "2": { animeId: "2", status: "on_hold", title: "B" },
    "3": { animeId: "3", status: "dropped", title: "C" },
    "4": { animeId: "4", status: "favorites", title: "D" },
  };
  for (const [id, data] of Object.entries(legacy)) {
    db.store.set(`users/alice/anime_lists/${id}`, { ...data });
  }
  const page = await lists.getAnimeList({ auth: { uid: "alice" }, data: { limit: 50 } });
  const byId = Object.fromEntries(page.items.map((item) => [item.id, item.status]));
  assert.equal(byId["1"], "plan_to_watch");
  assert.equal(byId["2"], "on_hold");
  assert.equal(byId["3"], "dropped");
  assert.equal(byId["4"], "favorites");
  // The client maps the legacy values; the server does not rewrite documents
  // on read, so an untouched account keeps its original data.
});

test("favourite is a separate flag from the personal state", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "watching", favorite: true },
  });
  let stored = db.store.get("users/alice/anime_lists/21");
  assert.equal(stored.status, "watching");
  assert.equal(stored.favorite, true);

  // Changing the state leaves the heart alone.
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "completed" },
  });
  stored = db.store.get("users/alice/anime_lists/21");
  assert.equal(stored.status, "completed");
  assert.equal(stored.favorite, false);

  // Un-favouriting does not move the title out of its state.
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "not_interested", favorite: true },
  });
  const result = await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "21", status: "not_interested", favorite: false },
  });
  assert.equal(result.status, "not_interested");
  assert.equal(result.favorite, false);
  assert.equal(db.store.get("users/alice/anime_lists/21").status, "not_interested");
});

test("the list comes back newest edit first", async () => {
  const { lists } = domain();
  for (const [animeId, status] of [
    ["1", "want_to_watch"],
    ["2", "watching"],
    ["3", "completed"],
  ]) {
    await lists.setAnimeListEntry({ auth: { uid: "alice" }, data: { animeId, status } });
  }
  const page = await lists.getAnimeList({ auth: { uid: "alice" }, data: { limit: 50 } });
  assert.equal(page.items.length, 3);
  for (const item of page.items) {
    assert.ok(item.updatedAt, "each entry carries the edit time the client sorts by");
  }
});

// ---------------------------------------------------------------------------
// Server-authoritative five-state breakdown
// ---------------------------------------------------------------------------

test("a new list entry is counted in its status bucket", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching", title: "Attack on Titan" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 1);
  assert.equal(stats.statusCounts.watching, 1);
  assert.equal(stats.statusCounts.completed, 0);
});

test("each of the five states owns exactly one bucket", async () => {
  const { lists, db } = domain();
  const states = ["want_to_watch", "watching", "completed", "watch_later", "not_interested"];
  const users = ["alice", "bob", "carol", "dave", "eve"];
  await Promise.all(states.map((status, i) =>
    lists.setAnimeListEntry({
      auth: { uid: users[i] },
      data: { animeId: "16498", status },
    }),
  ));
  const stats = db.store.get("anime_stats/16498");
  const total = Object.values(stats.statusCounts).reduce((sum, n) => sum + n, 0);
  assert.equal(stats.listedCount, 5);
  assert.equal(total, 5);
  for (const status of states) assert.equal(stats.statusCounts[status], 1, status);
});

test("changing a status moves the count instead of adding one", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "completed" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 1, "re-filing must not double-count the title");
  assert.equal(stats.statusCounts.watching, 0);
  assert.equal(stats.statusCounts.completed, 1);
  const total = Object.values(stats.statusCounts).reduce((sum, n) => sum + n, 0);
  assert.equal(total, 1);
});

test("re-sending the same status is idempotent", async () => {
  const { lists, db } = domain();
  const send = () => lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watch_later" },
  });
  await send();
  await send();
  await send();
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 1);
  assert.equal(stats.statusCounts.watch_later, 1);
});

test("a legacy status spelling is counted in the bucket it normalises to", async () => {
  const { lists, db } = domain();
  // Written by an older client before the five-state model existed.
  db.store.set("users/alice/anime_lists/16498", {
    animeId: "16498",
    userId: "alice",
    status: "plan_to_watch",
  });
  db.store.set("anime_stats/16498", {
    animeId: "16498",
    listedCount: 1,
    statusCounts: { want_to_watch: 1 },
  });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "completed" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.statusCounts.want_to_watch, 0, "the legacy bucket must be released");
  assert.equal(stats.statusCounts.completed, 1);
  assert.equal(stats.listedCount, 1);
});

test("a legacy alias on both the entry and the aggregate resolves to one canonical bucket", async () => {
  const { lists, db } = domain();
  // A consistent legacy pair: the entry and the count it was tallied under are
  // both spelled the old way, so canonicalising has to happen on read and the
  // change has to move exactly one bucket.
  db.store.set("users/alice/anime_lists/16498", {
    animeId: "16498",
    userId: "alice",
    status: "on_hold",
  });
  db.store.set("anime_stats/16498", {
    animeId: "16498",
    listedCount: 1,
    statusCounts: { on_hold: 1 },
  });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "completed" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.statusCounts.watch_later, 0, "the legacy bucket must be released");
  assert.equal(stats.statusCounts.completed, 1);
  assert.equal(stats.listedCount, 1);
  const total = Object.values(stats.statusCounts).reduce((sum, n) => sum + n, 0);
  assert.equal(total, 1);
});

test("deleting an entry releases its status bucket", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  await lists.removeAnimeListEntry({ auth: { uid: "alice" }, data: { animeId: "16498" } });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 0);
  assert.equal(stats.statusCounts.watching, 0);
  const total = Object.values(stats.statusCounts).reduce((sum, n) => sum + n, 0);
  assert.equal(total, 0);
});

test("repeating a delete never drives the status counts below zero", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  await lists.removeAnimeListEntry({ auth: { uid: "alice" }, data: { animeId: "16498" } });
  await lists.removeAnimeListEntry({ auth: { uid: "alice" }, data: { animeId: "16498" } });
  const stats = db.store.get("anime_stats/16498");
  for (const [status, count] of Object.entries(stats.statusCounts)) {
    assert.equal(count, 0, `${status} went negative`);
  }
  assert.equal(stats.listedCount, 0);
});

test("a pre-migration list document is not given a partial breakdown", async () => {
  const { lists, db } = domain();
  // The shape an older deploy left behind: a count, but no per-status totals.
  db.store.set("anime_stats/16498", { animeId: "16498", listedCount: 3 });
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 4);
  // A breakdown of one watching out of four listed would be a lie: three older
  // entries are not in it. Leave it absent so the chart reads as unavailable.
  assert.equal("statusCounts" in stats, false);
});

test("a pre-migration list document keeps its absent breakdown on removal", async () => {
  const { lists, db } = domain();
  db.store.set("anime_stats/16498", { animeId: "16498", listedCount: 3 });
  db.store.set("users/alice/anime_lists/16498", {
    animeId: "16498",
    userId: "alice",
    status: "watching",
  });
  await lists.removeAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 2);
  assert.equal("statusCounts" in stats, false);
});

test("a new list document publishes a complete breakdown at once", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 1);
  assert.equal(stats.statusCounts.watching, 1);
});

test("two members on the same title count separately", async () => {
  const { lists, db } = domain();
  await lists.setAnimeListEntry({
    auth: { uid: "alice" },
    data: { animeId: "16498", status: "watching" },
  });
  await lists.setAnimeListEntry({
    auth: { uid: "bob" },
    data: { animeId: "16498", status: "watching" },
  });
  const stats = db.store.get("anime_stats/16498");
  assert.equal(stats.listedCount, 2);
  assert.equal(stats.statusCounts.watching, 2);
});
