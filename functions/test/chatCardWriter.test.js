"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { cardFromActivity, postFromActivity } = require("../src/chatCardWriter");
const { writeAdminChatCard, validateMessage } = require("../src/groupChat");
const { GAME_TYPE_REGISTRY } = require("../src/gamesDomain");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function createFakeDb(seed = {}) {
  const store = new Map(Object.entries(seed));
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
          store.set(resolvedPath, { ...data });
        },
        async update(data) {
          store.set(resolvedPath, { ...(store.get(resolvedPath) || {}), ...data });
        },
      };
    },
  });
  return {
    store,
    collection(name) {
      return makeCollection(name);
    },
  };
}

test("activity contract maps lobby, started, and completed cards", () => {
  const created = cardFromActivity({
    domain: "game",
    gameId: "g1",
    gameType: "guessCharacter",
    groupId: "group-1",
    eventType: "game_created",
    metadata: { title: "Guess" },
  });
  assert.equal(created.type, "game");
  assert.match(created.text, /Tap to join/);
  assert.equal(created.extra.gameActivity.kind, "created");

  const finished = cardFromActivity({
    domain: "mafia",
    gameId: "m1",
    gameType: "mafia",
    groupId: "group-1",
    eventType: "GameFinished",
    metadata: { winner: "citizens" },
  });
  assert.equal(finished.extra.gameActivity.kind, "completed");
  assert.match(finished.text, /Town wins/);

  const started = cardFromActivity({
    domain: "game",
    gameId: "g1",
    groupId: "group-1",
    eventType: "game_started",
    metadata: {
      title: "Guess",
      currentPlayers: 2,
      requiredPlayers: 2,
      maxPlayers: 2,
    },
  });
  assert.equal(started.extra.gameActivity.kind, "started");
  assert.equal(started.extra.gameActivity.playerCount, 2);
  assert.equal(started.extra.gameActivity.requiredPlayers, 2);
  assert.equal(started.messageId, created.messageId,
    "starting must replace the original Join card");
  const cancelled = cardFromActivity({
    domain: "game",
    gameId: "g1",
    groupId: "group-1",
    eventType: "game_cancelled",
    metadata: { title: "Guess" },
  });
  assert.equal(cancelled.messageId, created.messageId,
    "cancellation must replace the original Join card");
  const completed = cardFromActivity({
    domain: "game",
    gameId: "g1",
    groupId: "group-1",
    eventType: "game_completed",
    metadata: { title: "Guess", winnerIds: ["alice"] },
  });
  assert.equal(completed.messageId, created.messageId,
    "completion must replace the original Join card");
});

test("MafiaStarted replaces the waiting Join card instead of leaving it actionable", () => {
  const created = cardFromActivity({
    domain: "mafia",
    gameId: "mafia-1",
    gameType: "mafia",
    groupId: "group-1",
    eventType: "GameCreated",
    metadata: { minPlayers: 7, maxPlayers: 15 },
  });
  const started = cardFromActivity({
    domain: "mafia",
    gameId: "mafia-1",
    gameType: "mafia",
    groupId: "group-1",
    eventType: "MafiaStarted",
    metadata: {},
  });
  assert.equal(created.extra.gameActivity.kind, "created");
  assert.match(created.text, /Tap to join/);
  assert.equal(started.extra.gameActivity.kind, "started");
  assert.equal(started.messageId, created.messageId);
  assert.doesNotMatch(started.text, /Tap to join/);
});

test("admin writer posts a system-owned game card clients cannot forge", async () => {
  const db = createFakeDb({ "groups/group-1": { name: "G" } });
  const FieldValue = { serverTimestamp: () => ({ now: true }) };
  const id = await postFromActivity(db, FieldValue, {
    domain: "game",
    gameId: "game-1",
    gameType: "animeChain",
    groupId: "group-1",
    eventType: "game_created",
    metadata: { title: "Chain" },
  });
  assert.equal(id, "card-game-game-1-lifecycle");
  const card = db.store.get("groups/group-1/messages/card-game-game-1-lifecycle");
  assert.equal(card.senderId, "system");
  assert.equal(card.senderRole, "system");
  assert.equal(card.type, "game");
  assert.equal(card.mediaId, "game-1");

  assert.throws(
    () => validateMessage({ type: "game", text: "forged" }, TestHttpsError),
    (error) => error.code === "invalid-argument",
  );
  assert.equal(typeof writeAdminChatCard, "function");
});

test("repeated lifecycle projection updates one chat message in place", async () => {
  const db = createFakeDb({ "groups/group-1": { name: "G" } });
  const FieldValue = { serverTimestamp: () => ({ now: true }) };
  const base = {
    domain: "game",
    gameId: "game-lifecycle",
    gameType: "guessCharacter",
    groupId: "group-1",
    metadata: { title: "Guess" },
  };
  await postFromActivity(db, FieldValue, { ...base, eventType: "game_created" });
  await postFromActivity(db, FieldValue, { ...base, eventType: "game_started" });
  await postFromActivity(db, FieldValue, { ...base, eventType: "game_completed" });
  const cards = [...db.store.keys()].filter((key) =>
    key === "groups/group-1/messages/card-game-game-lifecycle-lifecycle");
  assert.equal(cards.length, 1);
  const card = db.store.get(cards[0]);
  assert.equal(card.gameActivity.kind, "completed");
  assert.equal(card.mediaId, "game-lifecycle");
});

test("registries agree: mafia is excluded from the generic game registry", () => {
  assert.equal(GAME_TYPE_REGISTRY.mafia, undefined);
  assert.equal(GAME_TYPE_REGISTRY.guessCharacter.implemented, true);
  assert.equal(GAME_TYPE_REGISTRY.guessCharacter.genericCreate, true);
  assert.equal(GAME_TYPE_REGISTRY.animeChain.genericCreate, true);
  assert.equal(GAME_TYPE_REGISTRY.emojiAnimeGuess.genericCreate, true);
});
