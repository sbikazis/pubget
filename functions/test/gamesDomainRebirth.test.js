"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  GAME_TYPE_REGISTRY,
  STATUSES,
  TRANSITIONS,
  canTransition,
  normalizeConfiguration,
} = require("../src/gamesDomain");

test("rebirth exposes only the three generic games and fixed cardinalities", () => {
  assert.deepEqual(STATUSES, [
    "CREATED", "WAITING", "STARTING", "IN_PROGRESS", "COMPLETED", "CANCELLED",
  ]);
  assert.equal(GAME_TYPE_REGISTRY.mafia, undefined);
  assert.deepEqual(
    Object.fromEntries(Object.entries(GAME_TYPE_REGISTRY).map(([type, spec]) => [
      type, [spec.capabilities.minPlayers, spec.capabilities.maxPlayers],
    ])),
    {
      guessCharacter: [2, 2],
      animeChain: [2, 2],
      emojiAnimeGuess: [2, 4],
    },
  );
  assert.deepEqual(
    normalizeConfiguration({ minPlayers: 1, maxPlayers: 99 }, GAME_TYPE_REGISTRY.emojiAnimeGuess)
      .minPlayers,
    2,
  );
  const emojiDefaults = normalizeConfiguration({}, GAME_TYPE_REGISTRY.emojiAnimeGuess);
  assert.equal(emojiDefaults.roundCount, 1, "Emoji Guess starts with one turn per player by default");
  assert.equal(
    normalizeConfiguration({ roundCount: 3 }, GAME_TYPE_REGISTRY.emojiAnimeGuess).roundCount,
    3,
  );
  assert.equal(
    normalizeConfiguration({ roundCount: 10 }, GAME_TYPE_REGISTRY.emojiAnimeGuess).roundCount,
    3,
    "Emoji Guess cannot exceed its three configured turns per player",
  );
  assert.equal(
    normalizeConfiguration({ roundCount: 1 }, GAME_TYPE_REGISTRY.animeChain).roundCount,
    3,
    "Anime Chain retains its own minimum chain length",
  );
  assert.equal(GAME_TYPE_REGISTRY.guessCharacter.capabilities.usesRounds, false);
  assert.equal(
    normalizeConfiguration({}, GAME_TYPE_REGISTRY.guessCharacter).roundCount,
    1,
  );
  assert.equal(
    normalizeConfiguration({ timerSeconds: 10 }, GAME_TYPE_REGISTRY.animeChain).timerSeconds,
    12,
  );
  assert.equal(
    normalizeConfiguration({ timerSeconds: 60 }, GAME_TYPE_REGISTRY.emojiAnimeGuess).timerSeconds,
    45,
  );
});

test("rebirth state machine has no pause/resume or force-complete transitions", () => {
  assert.equal(canTransition("CREATED", "WAITING"), true);
  assert.equal(canTransition("WAITING", "STARTING"), true);
  assert.equal(canTransition("STARTING", "IN_PROGRESS"), true);
  assert.equal(canTransition("IN_PROGRESS", "COMPLETED"), true);
  assert.equal(canTransition("IN_PROGRESS", "CANCELLED"), true);
  assert.equal(canTransition("IN_PROGRESS", "WAITING"), false);
  assert.equal(canTransition("IN_PROGRESS", "PAUSED"), false);
  assert.equal(canTransition("COMPLETED", "IN_PROGRESS"), false);
  assert.equal(TRANSITIONS.COMPLETED.size, 0);
  assert.equal(TRANSITIONS.CANCELLED.size, 0);
});