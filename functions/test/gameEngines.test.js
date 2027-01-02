"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createGamesDomain } = require("../src/gamesDomain");
const {
  createFakeAnimeCatalog,
  FAKE_ANIME,
  relatedAnimeId,
  titleOf,
} = require("./support/fakeAnimeCatalog");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const FieldValue = {
  serverTimestamp: () => ({ _serverTimestamp: true }),
  increment: (value) => ({ _increment: value }),
};

function millisOf(value) {
  if (value == null) return null;
  if (typeof value.toMillis === "function") return value.toMillis();
  if (value instanceof Date) return value.getTime();
  if (typeof value === "number" && Number.isFinite(value)) return value;
  const parsed = Date.parse(value);
  return Number.isNaN(parsed) ? null : parsed;
}

function matchesFilter(data, filter) {
  const val = data[filter.field];
  if (filter.op === "==") return val === filter.value;
  const left = millisOf(val);
  const right = millisOf(filter.value);
  if (left == null || right == null) return false;
  if (filter.op === "<=") return left <= right;
  if (filter.op === "<") return left < right;
  if (filter.op === ">=") return left >= right;
  if (filter.op === ">") return left > right;
  return false;
}

function clone(value) {
  if (value === null || typeof value !== "object") return value;
  if (value instanceof Date) return new Date(value.getTime());
  if (Array.isArray(value)) return value.map(clone);
  const next = {};
  for (const [key, item] of Object.entries(value)) next[key] = clone(item);
  return next;
}

function applyUpdate(current, data) {
  const next = clone(current);
  for (const [key, value] of Object.entries(data)) {
    if (value && value._increment != null) {
      next[key] = (next[key] || 0) + value._increment;
      continue;
    }
    next[key] = clone(value);
  }
  return next;
}

function createFakeDb(seed = {}) {
  const store = new Map(Object.entries(clone(seed)));
  let chain = Promise.resolve();
  const makeCollection = (base) => ({
    doc(id) {
      const resolvedId = id || `auto-${store.size + 1}`;
      const resolvedPath = `${base}/${resolvedId}`;
      return {
        path: resolvedPath,
        id: resolvedId,
        collection(name) {
          return makeCollection(`${resolvedPath}/${name}`);
        },
        async set(data) {
          store.set(resolvedPath, clone(data));
        },
        async get() {
          const data = store.get(resolvedPath);
          return {
            exists: data !== undefined,
            id: resolvedId,
            path: resolvedPath,
            data: () => (data === undefined ? undefined : clone(data)),
          };
        },
        async update(data) {
          store.set(resolvedPath, applyUpdate(store.get(resolvedPath) || {}, data));
        },
      };
    },
    where(field, op, value) {
      return query(base, [{ field, op, value }]);
    },
    limit(n) {
      return query(base, []).limit(n);
    },
    get() {
      return query(base, []).get();
    },
  });
  function query(base, filters, orders = []) {
    const chainQuery = {
      _limit: 100,
      where(field, op, value) {
        return query(base, [...filters, { field, op, value }], orders);
      },
      orderBy(field, direction = "asc") {
        return query(base, filters, [...orders, { field, direction }]);
      },
      limit(n) {
        chainQuery._limit = n;
        return chainQuery;
      },
      async get() {
        const prefix = `${base}/`;
        const docs = [];
        for (const [path, data] of store.entries()) {
          if (!path.startsWith(prefix) || path.slice(prefix.length).includes("/")) continue;
          if (!filters.every((filter) => matchesFilter(data, filter))) continue;
          const id = path.slice(prefix.length);
          docs.push({
            id,
            ref: makeCollection(base).doc(id),
            data: () => clone(data),
            _data: data,
          });
        }
        if (orders.length > 0) {
          docs.sort((a, b) => {
            for (const order of orders) {
              const av = millisOf(a._data[order.field]) ?? 0;
              const bv = millisOf(b._data[order.field]) ?? 0;
              if (av === bv) continue;
              return order.direction === "desc" ? bv - av : av - bv;
            }
            return 0;
          });
        }
        return { docs: docs.slice(0, chainQuery._limit) };
      },
    };
    return chainQuery;
  }
  return {
    store,
    collection(name) {
      return makeCollection(name);
    },
    runTransaction(callback) {
      const run = chain.then(() => {
        const transaction = {
          async get(ref) {
            const data = store.get(ref.path);
            return {
              exists: data !== undefined,
              ref,
              data: () => (data === undefined ? undefined : clone(data)),
            };
          },
          create(ref, data) {
            if (store.has(ref.path)) throw new Error("already-exists");
            store.set(ref.path, clone(data));
          },
          set(ref, data) {
            store.set(ref.path, clone(data));
          },
          update(ref, data) {
            if (!store.has(ref.path)) throw new Error("not-found");
            store.set(ref.path, applyUpdate(store.get(ref.path), data));
          },
          delete(ref) {
            store.delete(ref.path);
          },
        };
        return callback(transaction);
      });
      chain = run.then(() => undefined, () => undefined);
      return run;
    },
  };
}

function seed() {
  return {
    "users/alice": { username: "Alice", coinsBalance: 0 },
    "users/bob": { username: "Bob", coinsBalance: 0 },
    "users/dave": { username: "Dave", coinsBalance: 0 },
    "groups/g1": { founderId: "alice", name: "G" },
    "groups/g1/members/alice": { role: "founder", userId: "alice" },
    "groups/g1/members/bob": { role: "member", userId: "bob" },
    "groups/g1/members/dave": { role: "member", userId: "dave" },
    "groups/g1/roles/founder": { permissions: ["manageGames"] },
    "groups/g1/roles/member": { permissions: [] },
  };
}

function domain(db, extras = {}) {
  return createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    clock: extras.clock,
    random: extras.random || (() => 0.2),
    economy: extras.economy,
    achievements: extras.achievements,
    catalog: extras.catalog || createFakeAnimeCatalog(),
  });
}

async function startGuess(db, games) {
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  await games.submitGameAction({
    auth: { uid: "alice" },
    data: {
      gameId: created.gameId,
      actionType: "select",
      payload: { characterId: "jikan:2001" },
    },
  });
  await games.submitGameAction({
    auth: { uid: "bob" },
    data: {
      gameId: created.gameId,
      actionType: "select",
      payload: { characterId: "jikan:2003" },
    },
  });
  return created.gameId;
}

test("guess character scores server-side and ignores client score", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const gameId = await startGuess(db, games);
  const publicState = db.store.get(`games/${gameId}`).publicState;
  assert.equal(publicState.phase, "ask");
  await games.submitGameAction({
    auth: { uid: "alice" },
    data: {
      gameId,
      actionType: "guess",
      payload: { characterId: "jikan:2003", score: 100 },
      clientActionId: "a1",
    },
  });
  const after = db.store.get(`games/${gameId}`);
  assert.equal(after.result.scores.alice, 1);
  assert.equal(after.status, "COMPLETED");
});

test("guess character rejects duplicate answers, non-players, and stale versions", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const gameId = await startGuess(db, games);
  const choice = "jikan:2003";
  await games.submitGameAction({
    auth: { uid: "alice" },
     data: { gameId, actionType: "guess", payload: { characterId: choice }, clientActionId: "a1" },
  });
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: "alice" },
       data: { gameId, actionType: "guess", payload: { characterId: choice }, clientActionId: "a2" },
    }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: "dave" },
      data: { gameId, actionType: "guess", payload: { characterId: choice } },
    }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: "bob" },
      data: {
        gameId,
        actionType: "guess",
        payload: { characterId: choice, stateVersion: -1 },
      },
    }),
    (error) => error.code === "failed-precondition",
  );
});

test("guess character timeout advances the round without client clocks", async () => {
  let now = new Date("2026-09-02T12:00:00Z");
  const db = createFakeDb(seed());
  const games = domain(db, { clock: { now: () => now } });
  const gameId = await startGuess(db, games);
  now = new Date("2026-09-02T12:05:00Z");
  await games.processExpiredGames();
  const after = db.store.get(`games/${gameId}`);
  assert.ok(after.publicState.phase === "ask" || after.status === "COMPLETED");
  if (after.status === "COMPLETED") assert.equal(after.result.scores.alice, 0);
});

test("guess character answer timeout blames the player who stalled", async () => {
  let now = new Date("2026-09-02T12:00:00Z");
  const db = createFakeDb(seed());
  const games = domain(db, { clock: { now: () => now } });
  const gameId = await startGuess(db, games);
  const before = db.store.get(`games/${gameId}`).publicState;
  const asker = before.currentPlayerId;
  assert.ok(asker, "ask phase must have a current player");
  const answerer = asker === "alice" ? "bob" : "alice";
  await games.submitGameAction({
    auth: { uid: asker },
    data: { gameId, actionType: "ask", payload: { question: "Is it from the 90s?" } },
  });
  const answering = db.store.get(`games/${gameId}`);
  assert.equal(answering.publicState.phase, "answer");
  assert.equal(answering.publicState.answeringPlayerId, answerer);
  now = new Date("2026-09-02T12:01:00Z");
  await games.processExpiredGames();
  const after = db.store.get(`games/${gameId}`);
  assert.notEqual(after.status, "COMPLETED");
  assert.equal(after.publicState.phase, "ask");
  assert.equal(after.publicState.lastAction.type, "timeout");
  assert.equal(after.publicState.lastAction.playerId, answerer);
  assert.equal(after.publicState.currentPlayerId, asker);
});

test("guess character does not expose selected answers", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const gameId = await startGuess(db, games);
  const publicState = db.store.get(`games/${gameId}`).publicState;
  assert.equal(publicState.question, null);
  assert.equal(JSON.stringify(publicState).includes("2001"), false);
});


test("anime chain validates studio/character relations and turn order", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "animeChain", title: "Chain", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const game = db.store.get(`games/${created.gameId}`);
  const lastId = game.publicState.chain[0].animeId;
  const current = game.publicState.currentPlayerId;
  const other = current === "alice" ? "bob" : "alice";
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: other },
      data: {
        gameId: created.gameId,
        actionType: "submit",
        payload: { title: titleOf(relatedAnimeId(lastId)) },
      },
    }),
    (error) => error.code === "failed-precondition",
  );
  const valid = { id: relatedAnimeId(lastId), title: titleOf(relatedAnimeId(lastId)) };
  await games.submitGameAction({
    auth: { uid: current },
    data: {
      gameId: created.gameId,
      actionType: "submit",
      payload: { title: valid.title },
      clientActionId: "c1",
    },
  });
  const next = db.store.get(`games/${created.gameId}`);
  assert.equal(next.publicState.chain.length, 2);
  assert.equal(next.publicState.scores[current], 1);
  await games.submitGameAction({
    auth: { uid: next.publicState.currentPlayerId },
    data: { gameId: created.gameId, actionType: "submit", payload: { animeId: valid.id } },
  });
  assert.equal(db.store.get(`games/${created.gameId}`).status, "COMPLETED");
});

test("emoji guess uses server-derived emoji and scores a correct title", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "Emoji", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const publicState = db.store.get(`games/${created.gameId}`).publicState;
  const secret = db.store.get(`games/${created.gameId}/secret/round`);
  assert.equal(publicState.phase, "guess");
  assert.ok(Array.isArray(publicState.emojis) && publicState.emojis.length >= 3);
  assert.equal(JSON.stringify(publicState).includes(secret.title), false);
  assert.ok(!publicState.title);
  const current = publicState.currentPlayerId;
  const other = current === "alice" ? "bob" : "alice";
  await games.submitGameAction({
    auth: { uid: other },
    data: {
      gameId: created.gameId,
      actionType: "guess",
      payload: { animeId: secret.targetAnimeId },
    },
  });
  const after = db.store.get(`games/${created.gameId}`);
  assert.ok(after.publicState.scores[other] >= 1);
  assert.ok(after.publicState.lastReveal);
  assert.equal(after.publicState.lastReveal.title, secret.title);
});

test("emoji guess timeout advances without scoring the current player", async () => {
  let now = new Date("2026-09-02T12:00:00Z");
  const db = createFakeDb(seed());
  const games = domain(db, { clock: { now: () => now } });
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "Emoji", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const before = db.store.get(`games/${created.gameId}`).publicState.currentPlayerId;
  now = new Date("2026-09-02T12:05:00Z");
  await games.processExpiredGames();
  const after = db.store.get(`games/${created.gameId}`);
  assert.notEqual(after.publicState.currentPlayerId, before);
  assert.equal(after.publicState.scores[before], 0);
});

test("emoji guess uses the configured per-player turn count instead of forcing three rounds", async () => {
  async function startEmoji(roundCount) {
    const db = createFakeDb(seed());
    const games = domain(db);
    const created = await games.createGame({
      auth: { uid: "alice" },
      data: {
        type: "emojiAnimeGuess",
        title: "Emoji rounds",
        groupId: "g1",
        creationSource: "group_chat",
        ...(roundCount == null ? {} : { configuration: { roundCount } }),
      },
    });
    await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
    await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
    return db.store.get(`games/${created.gameId}`);
  }

  const defaults = await startEmoji();
  assert.equal(defaults.configuration.roundCount, 1);
  assert.equal(defaults.publicState.totalTurns, 2);

  const extended = await startEmoji(3);
  assert.equal(extended.configuration.roundCount, 3);
  assert.equal(extended.publicState.totalTurns, 6);
});

test("emoji guess rejects an authenticated group member who is not in the match roster", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "Roster guard", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  db.store.set(`games/${created.gameId}/participants/dave`, {
    gameId: created.gameId,
    userId: "dave",
    status: "active",
  });
  const secret = db.store.get(`games/${created.gameId}/secret/round`);
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: "dave" },
      data: {
        gameId: created.gameId,
        actionType: "guess",
        payload: { animeId: secret.targetAnimeId },
        clientActionId: "outsider-guess",
      },
    }),
    (error) => error.code === "permission-denied",
  );
  assert.equal(db.store.get(`games/${created.gameId}`).publicState.scores.dave, undefined);
});

test("guess character completes a full ask, answer, wrong guess, and correct guess cycle", async () => {
  const db = createFakeDb(seed());
  const games = domain(db);
  const gameId = await startGuess(db, games);
  const initial = db.store.get(`games/${gameId}`).publicState;
  const asker = initial.currentPlayerId;
  const answerer = asker === "alice" ? "bob" : "alice";

  await games.submitGameAction({
    auth: { uid: asker },
    data: { gameId, actionType: "ask", payload: { question: "Is the character a pirate?" }, clientActionId: "ask-1" },
  });
  let state = db.store.get(`games/${gameId}`).publicState;
  assert.equal(state.phase, "answer");
  assert.equal(state.answeringPlayerId, answerer);
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: asker },
      data: { gameId, actionType: "answer", payload: { answer: "yes" }, clientActionId: "answer-wrong-actor" },
    }),
    (error) => error.code === "failed-precondition",
  );

  await games.submitGameAction({
    auth: { uid: answerer },
    data: { gameId, actionType: "answer", payload: { answer: "yes" }, clientActionId: "answer-1" },
  });
  state = db.store.get(`games/${gameId}`).publicState;
  assert.equal(state.phase, "ask");
  assert.equal(state.currentPlayerId, answerer);

  await games.submitGameAction({
    auth: { uid: answerer },
    data: {
      gameId,
      actionType: "guess",
      payload: { characterId: "jikan:2002" },
      clientActionId: "wrong-guess-1",
    },
  });
  state = db.store.get(`games/${gameId}`).publicState;
  assert.equal(state.currentPlayerId, asker);
  assert.equal(state.lastAction.type, "wrong_guess");

  await games.submitGameAction({
    auth: { uid: asker },
    data: {
      gameId,
      actionType: "guess",
      payload: { characterId: "jikan:2003" },
      clientActionId: "correct-guess-1",
    },
  });
  const finished = db.store.get(`games/${gameId}`);
  assert.equal(finished.status, "COMPLETED");
  assert.deepEqual(finished.result.winnerIds, [asker]);
});

test("emoji guess advances with zero points after every eligible player answers incorrectly", async () => {
  const db = createFakeDb(seed());
  const games = domain(db, { random: () => 0 });
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "No correct guesses", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.joinGame({ auth: { uid: "dave" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const first = db.store.get(`games/${created.gameId}`);
  assert.equal(first.publicState.currentPlayerId, "alice");
  assert.equal(first.publicState.totalTurns, 3);
  const wrongAnimeId = first.store?.wrongAnimeId || "jikan:1002";

  await games.submitGameAction({
    auth: { uid: "bob" },
    data: { gameId: created.gameId, actionType: "guess", payload: { animeId: wrongAnimeId }, clientActionId: "wrong-bob" },
  });
  let after = db.store.get(`games/${created.gameId}`);
  assert.deepEqual(after.publicState.answeredPlayerIds, ["bob"]);
  assert.equal(after.publicState.currentPlayerId, "alice");

  await games.submitGameAction({
    auth: { uid: "dave" },
    data: { gameId: created.gameId, actionType: "guess", payload: { animeId: wrongAnimeId }, clientActionId: "wrong-dave" },
  });
  after = db.store.get(`games/${created.gameId}`);
  assert.equal(after.publicState.turnIndex, 1);
  assert.equal(after.publicState.currentPlayerId, "bob");
  assert.equal(after.publicState.scores.bob, 0);
  assert.equal(after.publicState.scores.dave, 0);
  assert.equal(after.publicState.lastReveal.correct, false);
});
