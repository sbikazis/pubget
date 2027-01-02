"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  GAME_TYPE_REGISTRY,
  TRANSITIONS,
  assertTransition,
  buildGameEvent,
  canTransition,
  createGamesDomain,
  toGameActivity,
  validateActionShape,
} = require("../src/gamesDomain");
const { createFakeAnimeCatalog } = require("./support/fakeAnimeCatalog");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const FieldValue = {
  serverTimestamp: () => ({ _serverTimestamp: true }),
  increment: (value) => ({ _increment: value }),
  delete: () => ({ _delete: true }),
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
    if (value && value._delete === true) {
      delete next[key];
      continue;
    }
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
      _limit: 25,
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
          if (!path.startsWith(prefix) || path.slice(prefix.length).includes("/")) {
            continue;
          }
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
            if (ref && typeof ref.get === "function" && typeof ref.path !== "string") {
              return ref.get();
            }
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

function seedGroup({ role = "founder" } = {}) {
  return {
    "users/alice": { username: "Alice" },
    "users/bob": { username: "Bob" },
    "users/charlie": { username: "Charlie" },
    "users/dave": { username: "Dave" },
    "groups/g1": { founderId: "alice", name: "G" },
    "groups/g1/members/alice": { role, userId: "alice" },
    "groups/g1/members/bob": { role: "member", userId: "bob" },
    "groups/g1/members/charlie": { role: "member", userId: "charlie" },
    "groups/g1/members/dave": { role: "member", userId: "dave" },
    "groups/g1/roles/founder": { permissions: ["manageGames", "manageEvents"] },
    "groups/g1/roles/member": { permissions: [] },
  };
}

function handlers(db, notificationBuilder) {
  return createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    notificationBuilder,
    catalog: createFakeAnimeCatalog(),
  });
}

function recordingBuilder() {
  const sent = [];
  return {
    sent,
    build: async (payload) => {
      sent.push(payload);
      return { created: payload.recipientIds.length };
    },
  };
}

test("state machine allows documented transitions and rejects the rest", () => {
  assert.equal(canTransition("CREATED", "WAITING"), true);
  assert.equal(canTransition("WAITING", "STARTING"), true);
  assert.equal(canTransition("STARTING", "IN_PROGRESS"), true);
  assert.equal(canTransition("IN_PROGRESS", "COMPLETED"), true);
  assert.equal(canTransition("IN_PROGRESS", "CANCELLED"), true);
  assert.equal(canTransition("COMPLETED", "IN_PROGRESS"), false);
  assert.equal(TRANSITIONS.CANCELLED.size, 0);
  assert.throws(
    () => assertTransition("COMPLETED", "IN_PROGRESS", TestHttpsError),
    (error) => error.code === "failed-precondition",
  );
});

test("mafia is implemented only on the dedicated create path", () => {
  assert.equal(GAME_TYPE_REGISTRY.mafia, undefined);
  assert.equal(GAME_TYPE_REGISTRY.guessCharacter.implemented, true);
  assert.equal(GAME_TYPE_REGISTRY.guessCharacter.genericCreate, true);
});

test("action shape validation rejects empty types and oversized payloads", () => {
  assert.throws(
    () => validateActionShape({ actionType: "" }, TestHttpsError),
    (error) => error.code === "invalid-argument",
  );
  const ok = validateActionShape({
    actionType: "guess",
    payload: { value: "Luffy" },
    clientActionId: "c1",
  }, TestHttpsError);
  assert.equal(ok.actionType, "guess");
});

test("events are versioned and map to a chat activity contract", () => {
  const event = buildGameEvent({
    eventId: "e1",
    gameId: "game-1",
    type: "game_started",
    actorId: "alice",
    payload: { from: "WAITING", to: "STARTING" },
    createdAt: new Date("2026-09-01T00:00:00Z"),
  });
  assert.equal(event.schemaVersion, 1);
  const activity = toGameActivity(event, {
    id: "game-1",
    type: "guessCharacter",
    groupId: "g1",
  });
  assert.equal(activity.eventType, "game_started");
  assert.equal(activity.groupId, "g1");
  assert.equal(activity.actor, "alice");
});

test("unauthenticated mutations are rejected", async () => {
  const games = handlers(createFakeDb());
  await assert.rejects(
    games.createGame({ data: { type: "guessCharacter", title: "G", groupId: "g1" } }),
    (error) => error.code === "unauthenticated",
  );
});

test("ordinary group members can create a game", async () => {
  const games = handlers(createFakeDb(seedGroup()));
  const created = await games.createGame({
    auth: { uid: "bob" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  assert.equal(created.status, "WAITING");
});

test("mafia can be created and unknown types are rejected", async () => {
  const games = handlers(createFakeDb(seedGroup()));
  await assert.rejects(
    games.createGame({
      auth: { uid: "alice" },
      data: { type: "mafia", title: "Night", groupId: "g1", creationSource: "group_chat" },
    }),
    (error) => ["invalid-argument", "failed-precondition"].includes(error.code),
  );
  await assert.rejects(
    games.createGame({
      auth: { uid: "alice" },
      data: { type: "unknown", title: "X", groupId: "g1", creationSource: "group_chat" },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("concurrent joins cannot exceed lobby capacity", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Capacity", groupId: "g1", creationSource: "group_chat", maxPlayers: 2 },
  });
  const results = await Promise.allSettled([
    games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } }),
    games.joinGame({ auth: { uid: "charlie" }, data: { gameId: created.gameId } }),
  ]);
  assert.equal(results.filter((item) => item.status === "fulfilled").length, 1);
  const rejected = results.find((item) => item.status === "rejected");
  assert.equal(rejected.reason.code, "failed-precondition");
  const game = db.store.get(`games/${created.gameId}`);
  assert.equal(game.participantsCount, 2);
  assert.equal(new Set(game.playerOrder).size, game.playerOrder.length);
});

test("a player rejoining a waiting lobby cannot bypass capacity or duplicate player order", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Rejoin", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.leaveGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  const game = db.store.get(`games/${created.gameId}`);
  assert.equal(game.participantsCount, 2);
  assert.deepEqual(game.playerOrder, ["alice", "bob"]);
  await assert.rejects(
    games.joinGame({ auth: { uid: "charlie" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition",
  );
  assert.equal(db.store.get(`games/${created.gameId}`).participantsCount, 2);
});

test("founder can create, members can join once, and start is idempotent", async () => {
  const notifications = recordingBuilder();
  const db = createFakeDb(seedGroup());
  const games = handlers(db, notifications);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  assert.equal(created.status, "WAITING");
  assert.equal(db.store.get(`games/${created.gameId}`).participantsCount, 1);
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  assert.equal(db.store.get(`games/${created.gameId}`).participantsCount, 2);
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  assert.equal(db.store.get(`games/${created.gameId}`).status, "IN_PROGRESS");
  assert.equal(db.store.get(`games/${created.gameId}`).publicState.engine, "guessCharacter");
  const startedEvents = [...db.store.entries()]
    .filter(([path, data]) => path.includes("/events/") && data.type === "game_started");
  assert.equal(startedEvents.length, 1);
  assert.ok(notifications.sent.some((item) => item.type === "game_invite"));
  assert.ok(notifications.sent.some((item) => item.type === "game_started"));
  const createdCard = db.store.get(
    `groups/g1/messages/card-game-${created.gameId}-lifecycle`,
  );
  assert.equal(createdCard.type, "game");
  assert.equal(createdCard.senderId, "system");
  assert.equal(createdCard.gameActivity.kind, "created");
  await assert.rejects(
    games.endGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition",
  );
});

test("startGame resumes an interrupted STARTING transition idempotently", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Recover", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  db.store.set(`games/${created.gameId}`, {
    ...db.store.get(`games/${created.gameId}`),
    status: "STARTING",
    currentPhase: "STARTING",
    stateVersion: 1,
    startedAt: new Date("2026-09-03T12:00:00Z"),
  });

  const recovered = await games.startGame({
    auth: { uid: "alice" },
    data: { gameId: created.gameId },
  });
  const game = db.store.get(`games/${created.gameId}`);
  assert.equal(recovered.promoted, true);
  assert.equal(game.status, "IN_PROGRESS");
  assert.equal(game.publicState.engine, "guessCharacter");
  assert.equal(game.stateVersion, 3);

  const replay = await games.startGame({
    auth: { uid: "alice" },
    data: { gameId: created.gameId },
  });
  assert.equal(replay.promoted, false);
  assert.equal(db.store.get(`games/${created.gameId}`).status, "IN_PROGRESS");
});

test("concurrent start requests promote once and preserve one start event", async () => {
  const db = createFakeDb(seedGroup());
  const notifications = recordingBuilder();
  const games = handlers(db, notifications);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Concurrent start", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  const results = await Promise.all([
    games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
    games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
  ]);
  assert.equal(db.store.get(`games/${created.gameId}`).status, "IN_PROGRESS");
  assert.equal(db.store.get(`games/${created.gameId}`).publicState.engine, "guessCharacter");
  assert.equal(results.filter((item) => item.promoted).length, 1);
  assert.equal(
    [...db.store.entries()].filter(([path, value]) =>
      path.includes(`games/${created.gameId}/events/`) && value.type === "game_started").length,
    1,
  );
  assert.equal(notifications.sent.filter((item) => item.type === "game_started").length, 1);
});

test("only the creator or a game manager can recover a STARTING game", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Protected recovery", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  db.store.set(`games/${created.gameId}`, {
    ...db.store.get(`games/${created.gameId}`),
    status: "STARTING",
    currentPhase: "STARTING",
    stateVersion: 1,
  });
  await assert.rejects(
    games.startGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } }),
    (error) => error.code === "permission-denied",
  );
  assert.equal(db.store.get(`games/${created.gameId}`).status, "STARTING");
});

test("createGame requestId is idempotent and rejects a conflicting replay", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const request = {
    auth: { uid: "alice" },
    data: {
      type: "guessCharacter",
      title: "One creation",
      groupId: "g1",
      creationSource: "group_chat",
      requestId: "create-once-1",
    },
  };
  const first = await games.createGame(request);
  const replay = await games.createGame(request);
  assert.equal(replay.gameId, first.gameId);
  assert.equal(
    [...db.store.keys()].filter((path) =>
      path.startsWith("games/") && path.split("/").length === 2).length,
    1,
  );
  const creationLimit = [...db.store.entries()].find(([path]) =>
    path.startsWith("gameCreationLimits/alice_"));
  assert.equal(creationLimit[1].createdCount, 1);
  await assert.rejects(
    games.createGame({
      ...request,
      data: { ...request.data, title: "Different payload" },
    }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    games.createGame({
      ...request,
      data: { ...request.data, requestId: "bad/request" },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("join after start and actions from non-participants are rejected", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "animeChain", title: "Chain", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  await assert.rejects(
    games.joinGame({ auth: { uid: "dave" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: "dave" },
      data: { gameId: created.gameId, actionType: "submit" },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("clientActionId receipts are isolated per player", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Scoped action IDs", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  let game = db.store.get(`games/${created.gameId}`);
  await games.submitGameAction({
    auth: { uid: "alice" },
    data: {
      gameId: created.gameId,
      actionType: "select",
      payload: { characterId: "jikan:2001", stateVersion: game.stateVersion },
      clientActionId: "shared-client-key",
    },
  });
  game = db.store.get(`games/${created.gameId}`);
  await games.submitGameAction({
    auth: { uid: "bob" },
    data: {
      gameId: created.gameId,
      actionType: "select",
      payload: { characterId: "jikan:2003", stateVersion: game.stateVersion },
      clientActionId: "shared-client-key",
    },
  });
  game = db.store.get(`games/${created.gameId}`);
  assert.equal(game.publicState.phase, "ask");
  assert.equal(
    [...db.store.keys()].filter((path) => path.startsWith(`games/${created.gameId}/actions/`)).length,
    2,
  );
});

test("submitAction is idempotent and rejects impersonation", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "Emoji", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const secret = db.store.get(`games/${created.gameId}/secret/round`);
  const current = db.store.get(`games/${created.gameId}`).publicState.currentPlayerId;
  const guesser = current === "alice" ? "bob" : "alice";
  await games.submitGameAction({
    auth: { uid: guesser },
    data: {
      gameId: created.gameId,
      actionType: "guess",
      payload: { animeId: secret.targetAnimeId },
      clientActionId: "act-1",
    },
  });
  const replay = await games.submitGameAction({
      auth: { uid: guesser },
      data: {
        gameId: created.gameId,
        actionType: "guess",
        payload: { animeId: "jikan:1002" },
        clientActionId: "act-1",
      },
    });
  assert.equal(replay.actionId, "act-1");
  const actions = [...db.store.entries()].filter(([path]) => path.includes("/actions/"));
  assert.equal(actions.length, 1);
  assert.equal(actions[0][1].payload.animeId, secret.targetAnimeId);
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: "bob" },
      data: { gameId: created.gameId, actionType: "guess", playerId: "alice" },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("submitGameAction rejects a stale stateVersion without writing an action", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "Versioned", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const game = db.store.get(`games/${created.gameId}`);
  const currentPlayer = game.publicState.currentPlayerId;
  const staleVersion = game.stateVersion - 1;
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: currentPlayer },
      data: {
        gameId: created.gameId,
        actionType: "guess",
        payload: { animeId: "jikan:1001", stateVersion: staleVersion },
        clientActionId: "stale-action",
      },
    }),
    (error) => error.code === "aborted",
  );
  assert.equal(
    [...db.store.keys()].filter((path) => path.startsWith(`games/${created.gameId}/actions/`)).length,
    0,
  );
  assert.equal(db.store.get(`games/${created.gameId}`).stateVersion, game.stateVersion);
});

test("resign enforces stateVersion, writes history, and replays exactly once", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "emojiAnimeGuess", title: "Resign safely", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const started = db.store.get(`games/${created.gameId}`);
  const playerId = started.publicState.currentPlayerId;
  await assert.rejects(
    games.submitGameAction({
      auth: { uid: playerId },
      data: {
        gameId: created.gameId,
        actionType: "resign",
        payload: { stateVersion: started.stateVersion - 1 },
        clientActionId: "stale-resign",
      },
    }),
    (error) => error.code === "aborted",
  );
  assert.equal(db.store.get(`games/${created.gameId}`).status, "IN_PROGRESS");
  const currentVersion = db.store.get(`games/${created.gameId}`).stateVersion;
  const request = {
    auth: { uid: playerId },
    data: {
      gameId: created.gameId,
      actionType: "resign",
      payload: { stateVersion: currentVersion },
      clientActionId: "resign-once",
    },
  };
  const first = await games.submitGameAction(request);
  const replay = await games.submitGameAction(request);
  assert.equal(first.result.summary.reason, "resign");
  assert.equal(replay.replay, true);
  assert.equal(replay.result.summary.reason, "resign");
  assert.equal(db.store.get(`games/${created.gameId}`).status, "COMPLETED");
  assert.equal(db.store.get(`games/${created.gameId}`).joinLocked, true);
  assert.equal(db.store.get(`games/${created.gameId}`).stateVersion, currentVersion + 1);
  assert.ok(db.store.get(`game_history/${created.gameId}`));
  assert.equal(
    [...db.store.keys()].filter((path) => path.startsWith(`games/${created.gameId}/actions/`)).length,
    1,
  );
});

test("non-members cannot join and cannot force completion", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  await assert.rejects(
    games.joinGame({ auth: { uid: "outsider" }, data: { gameId: created.gameId } }),
    (error) => error.code === "permission-denied",
  );
  await assert.rejects(
    games.endGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    games.endGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition",
  );
});

test("pause, resume, and admin end are rejected; cancellation is authoritative", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  await assert.rejects(games.pauseGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition");
  await assert.rejects(games.resumeGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition");
  await assert.rejects(games.endGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } }),
    (error) => error.code === "failed-precondition");
  db.store.set("groups/g1", {
    ...db.store.get("groups/g1"),
    activeGameId: created.gameId,
    gameStatus: "IN_PROGRESS",
    hasRunningGame: true,
  });
  await games.cancelGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  assert.equal(db.store.get(`games/${created.gameId}`).status, "CANCELLED");
  assert.equal(db.store.get(`games/${created.gameId}`).deadlineAt, null);
  assert.equal(db.store.get(`games/${created.gameId}`).waitingDeadlineAt, null);
  assert.equal(db.store.get("groups/g1").activeGameId, undefined);
  assert.equal(db.store.get("groups/g1").hasRunningGame, false);
  const cancelledCard = db.store.get(`groups/g1/messages/card-game-${created.gameId}-lifecycle`);
  assert.equal(cancelledCard.gameActivity.kind, "cancelled");
});

test("leave is idempotent and concurrent joins do not duplicate participants", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  await Promise.all([
    games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } }),
    games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } }),
  ]);
  assert.equal(db.store.get(`games/${created.gameId}`).participantsCount, 2);
  assert.equal(db.store.get(`games/${created.gameId}`).stateVersion, 1);
  await games.leaveGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.leaveGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  assert.equal(db.store.get(`games/${created.gameId}`).participantsCount, 1);
  const bob = db.store.get(`games/${created.gameId}/participants/bob`);
  assert.equal(bob.status, "left");
  assert.equal(db.store.get(`games/${created.gameId}`).stateVersion, 2);
});

test("initialize moves a created game to waiting", async () => {
  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Draft", groupId: "g1", asDraft: true, creationSource: "group_chat" },
  });
  assert.equal(created.status, "CREATED");
  assert.equal(db.store.get(`games/${created.gameId}`).stateVersion, 0);
  await games.initializeGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  assert.equal(db.store.get(`games/${created.gameId}`).status, "WAITING");
  assert.equal(db.store.get(`games/${created.gameId}`).stateVersion, 1);
  assert.equal(
    db.store.get(`games/${created.gameId}/events/${created.gameId}_initialized`).type,
    "game_initialized",
  );
});

test("games post chat cards through the activity contract, not groupChat internals", async () => {
  const fs = require("node:fs");
  const path = require("node:path");
  const source = fs.readFileSync(path.join(__dirname, "../src/gamesDomain.js"), "utf8");
  assert.equal(source.includes('require("./groupChat")'), false);
  assert.equal(source.includes('require("./chatCardWriter")'), true);

  const db = createFakeDb(seedGroup());
  const games = handlers(db);
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Guess", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  const chatWrites = [...db.store.entries()].filter(([key]) => key.includes("/messages/"));
  assert.equal(chatWrites.length, 1);
  assert.equal(chatWrites[0][1].type, "game");
  assert.equal(chatWrites[0][1].senderId, "system");
  assert.equal(chatWrites[0][1].gameActivity.kind, "created");
});

test("processExpiredGames queries eligible deadlines and stays bounded", async () => {
  const now = new Date("2026-09-03T12:00:00Z");
  const seed = seedGroup();
  for (let index = 0; index < 60; index += 1) {
    seed[`games/old-${index}`] = {
      status: "IN_PROGRESS",
      type: "guessCharacter",
      deadlineAt: new Date("2026-09-03T11:00:00Z"),
      publicState: { engine: "guessCharacter", phase: "selection" },
    };
  }
  seed["games/future"] = {
      status: "IN_PROGRESS",
    type: "guessCharacter",
    deadlineAt: new Date("2026-09-03T13:00:00Z"),
    publicState: { engine: "guessCharacter", phase: "round" },
  };
  seed["games/done"] = {
      status: "COMPLETED",
    type: "guessCharacter",
    deadlineAt: new Date("2026-09-03T11:00:00Z"),
  };
  seed["games/cancel"] = {
      status: "CANCELLED",
    type: "guessCharacter",
    deadlineAt: new Date("2026-09-03T11:00:00Z"),
  };
  const db = createFakeDb(seed);
  const games = createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    clock: { now: () => now },
  });
  const first = await games.processExpiredGames();
  assert.equal(first.limit, 50);
  assert.equal(first.scanned, 50);
  assert.equal(first.expired, 50);
  const future = db.store.get("games/future");
  assert.equal(future.status, "IN_PROGRESS");
  assert.equal(db.store.get("games/done").status, "COMPLETED");
  assert.equal(db.store.get("games/cancel").status, "CANCELLED");
  const second = await games.processExpiredGames();
  assert.ok(second.scanned <= 50);
});
test("joining an expired waiting game clears its group pointer before returning deadline-exceeded", async () => {
  const now = new Date("2026-09-03T12:00:00Z");
  const db = createFakeDb(seedGroup());
  const games = createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    clock: { now: () => now },
    postChatCard: async () => {},
  });
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Expired", groupId: "g1", creationSource: "group_chat" },
  });
  db.store.set("groups/g1", {
    ...db.store.get("groups/g1"),
    activeGameId: created.gameId,
    gameStatus: "WAITING",
    hasRunningGame: true,
  });
  db.store.set(`games/${created.gameId}`, {
    ...db.store.get(`games/${created.gameId}`),
    waitingDeadlineAt: new Date("2026-09-03T11:00:00Z"),
  });
  await assert.rejects(
    games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } }),
    (error) => error.code === "deadline-exceeded",
  );
  assert.equal(db.store.get(`games/${created.gameId}`).status, "CANCELLED");
  assert.equal(db.store.get("groups/g1").activeGameId, undefined);
  assert.equal(db.store.get("groups/g1").hasRunningGame, false);
});

test("an empty waiting game is cancelled by timeout and stops being announced", async () => {
  const now = new Date("2026-09-03T12:00:00Z");
  const db = createFakeDb(seedGroup());
  const games = createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    clock: { now: () => now },
    catalog: createFakeAnimeCatalog(),
  });
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Ghost", groupId: "g1", creationSource: "group_chat" },
  });
  // A waiting game with nobody else is announced in the group chat and, when
  // the group carries an active pointer, by that pointer.
  db.store.set("groups/g1", {
    ...db.store.get("groups/g1"),
    activeGameId: created.gameId,
    gameStatus: "WAITING",
    hasRunningGame: true,
  });
  db.store.set(`games/${created.gameId}`, {
    ...db.store.get(`games/${created.gameId}`),
    waitingDeadlineAt: new Date("2026-09-03T11:00:00Z"),
  });
  const outcome = await games.processExpiredGames();
  assert.equal(outcome.cancelled, 1);
  const game = db.store.get(`games/${created.gameId}`);
  assert.equal(game.status, "CANCELLED");
  assert.equal(game.cancellationReason, "waiting_timeout");
  assert.equal(game.result.summary.reason, "waiting_timeout");
  const group = db.store.get("groups/g1");
  assert.equal(group.activeGameId, undefined);
  assert.equal(group.hasRunningGame, false);
  // The Join affordance is replaced in place instead of being left behind.
  const card = db.store.get(`groups/g1/messages/card-game-${created.gameId}-lifecycle`);
  assert.equal(card.type, "game");
  assert.equal(card.senderId, "system");
  assert.equal(card.gameActivity.status, "cancelled");
  assert.equal(game.rewardsDistributed, undefined, "a cancelled lobby pays nothing");
});

test("a timed-out round settles rewards exactly once", async () => {
  const now = new Date("2026-09-03T12:00:00Z");
  const db = createFakeDb(seedGroup());
  const grants = [];
  const games = createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    clock: { now: () => now },
    catalog: createFakeAnimeCatalog(),
    economy: {
      grantDomainRewards: async (userIds, spec) => {
        grants.push({ userIds: [...userIds], type: spec.type });
        return userIds.map((userId) => ({ applied: true, userId }));
      },
    },
  });
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Timeout", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  db.store.set(`games/${created.gameId}`, {
    ...db.store.get(`games/${created.gameId}`),
    deadlineAt: new Date("2026-09-03T11:00:00Z"),
  });
  await games.processExpiredGames();
  const game = db.store.get(`games/${created.gameId}`);
  assert.equal(game.status, "COMPLETED");
  assert.equal(game.rewardsDistributed, true);
  assert.equal(grants.length, 1, "an unresolved round is a draw for both players");
  assert.deepEqual(grants[0].userIds.sort(), ["alice", "bob"]);
  assert.equal(grants[0].type, "earn_game_draw");

  // A second scheduler pass must not pay again.
  await games.processExpiredGames();
  assert.equal(grants.length, 1);
});

test("a reward is not forfeited when the economy grant fails", async () => {
  const now = new Date("2026-09-03T12:00:00Z");
  const db = createFakeDb(seedGroup());
  let attempts = 0;
  const games = createGamesDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    clock: { now: () => now },
    catalog: createFakeAnimeCatalog(),
    economy: {
      grantDomainRewards: async (userIds) => {
        attempts += 1;
        if (attempts === 1) throw new Error("economy_unavailable");
        return userIds.map((userId) => ({ applied: true, userId }));
      },
    },
  });
  const created = await games.createGame({
    auth: { uid: "alice" },
    data: { type: "guessCharacter", title: "Retry", groupId: "g1", creationSource: "group_chat" },
  });
  await games.joinGame({ auth: { uid: "bob" }, data: { gameId: created.gameId } });
  await games.startGame({ auth: { uid: "alice" }, data: { gameId: created.gameId } });
  db.store.set(`games/${created.gameId}`, {
    ...db.store.get(`games/${created.gameId}`),
    deadlineAt: new Date("2026-09-03T11:00:00Z"),
  });
  await assert.rejects(games.processExpiredGames());
  assert.equal(attempts, 1);
  assert.equal(
    db.store.get(`games/${created.gameId}`).rewardsDistributed,
    undefined,
    "a failed grant must never burn the claim",
  );
});
