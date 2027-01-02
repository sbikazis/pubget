import { describe, expect, test, vi } from "vitest";
import { FieldValue } from "./firestoreGateway";
import chatCardsModule from "./chatCardWorker.js";
import winModule from "./mafiaWinWorker.js";
import schedulerModule from "./phaseSchedulerWorker.js";
import disconnectModule from "./mafiaDisconnectWorker.js";
import characterArtModule from "../../functions/src/characterArt.js";
import guessCharacterModule from "../../functions/src/gameEngines/guessCharacter.js";

const chatCards = chatCardsModule as any;
const { winnerFromAliveTeams } = winModule as any;
const { createMafiaPhaseScheduler } = schedulerModule as any;
const { createMafiaDisconnectHandler } = disconnectModule as any;
const { publicArtwork } = characterArtModule as any;
const { applyAction: applyGuessAction } = guessCharacterModule as any;

describe("Worker game system", () => {
  test("game activity maps to a real chat card", () => {
    const card = chatCards.cardFromActivity({
      groupId: "g1",
      gameId: "gm1",
      eventType: "game_created",
      actor: "alice",
      metadata: { title: "Anime Chain" },
    });
    expect(card).toMatchObject({
      groupId: "g1",
      type: "game",
      messageId: "card-game-gm1-lifecycle",
    });
    expect(card.text).toContain("Anime Chain");
    expect(chatCards.adminChatCardDocument(card).senderId).toBe("system");
  });

  test("Mafia win check follows the parity contract", () => {
    expect(winnerFromAliveTeams(["mafias", "citizens"])).toBe("mafias");
    expect(winnerFromAliveTeams(["citizens", "citizens"])).toBe("citizens");
    expect(winnerFromAliveTeams([])).toBeNull();
  });

  test("phase scheduler runs from injected dependencies", async () => {
    const query = {
      where: () => query,
      get: vi.fn(async () => ({ docs: [] })),
    };
    const db = {
      collection: () => query,
      runTransaction: async (callback: any) =>
        callback({ get: async () => ({ exists: false }), update: vi.fn() }),
    };
    const scheduler = createMafiaPhaseScheduler({
      db,
      FieldValue,
      Timestamp: { fromMillis: (value: number) => value, now: () => Date.now() },
      resolveNight: vi.fn(),
      resolveVotes: vi.fn(),
      checkWinCondition: vi.fn(),
      postFromActivity: vi.fn(),
    });

    await expect(scheduler.processPhaseTransitions()).resolves.toBeUndefined();
    expect(query.get).toHaveBeenCalled();
  });

  test("arrayUnion is available for phase history transforms", () => {
    expect(FieldValue.arrayUnion("a", "b")).toMatchObject({
      op: "arrayUnion",
      operand: ["a", "b"],
    });
  });

  test("stale Mafia players become inactive and trigger a win check", async () => {
    const updated: Array<{ ref: unknown; data: Record<string, unknown> }> = [];
    const players = [
      {
        id: "alice",
        ref: { path: "mafia_games/g1/players/alice" },
        data: () => ({ lastSeenAt: { toMillis: () => 0 } }),
      },
      {
        id: "bob",
        ref: { path: "mafia_games/g1/players/bob" },
        data: () => ({ hasLeft: true }),
      },
    ];
    const gameRef = {
      collection: () => ({ get: async () => ({ docs: players }) }),
      get: async () => ({ data: () => ({ status: "NIGHT" }) }),
    };
    const batch = {
      update: (ref: unknown, data: Record<string, unknown>) =>
        updated.push({ ref, data }),
      commit: vi.fn(async () => undefined),
    };
    const db = {
      collection: () => ({
        where: () => ({ get: async () => ({ docs: [{ id: "g1", ref: gameRef }] }) }),
      }),
      batch: () => batch,
    };
    const checkWinCondition = vi.fn(async () => undefined);
    const handler = createMafiaDisconnectHandler({
      db,
      FieldValue,
      Timestamp: { fromMillis: (value: number) => value },
      checkWinCondition,
    });

    await handler.markDisconnectedPlayers();

    expect(batch.commit).toHaveBeenCalledTimes(1);
    expect(updated).toHaveLength(1);
    expect(updated[0].data).toMatchObject({ isDisconnected: true });
    expect(checkWinCondition).toHaveBeenCalledWith("g1", { status: "NIGHT" });
  });

  test("Guess Character artwork is opaque and leaks no character id", () => {
    const artwork = publicArtwork("luffy");
    expect(artwork.assetId).toMatch(/^pgart_[a-f0-9]{12}$/);
    expect(JSON.stringify(artwork).toLowerCase()).not.toContain("luffy");
    expect(publicArtwork("not-a-character")).toBeNull();
  });

  test("Guess Character publishes artwork for the opponent when both secrets are locked", async () => {
    let published: Record<string, any> | undefined;
    const transaction = {
      set: vi.fn(),
      update: (_ref: unknown, data: Record<string, any>) => {
        published = data;
      },
    };
    const docRef = {
      collection: () => ({ doc: () => ({ path: "secret" }) }),
      path: "games/g1",
    };
    const game = {
      status: "IN_PROGRESS",
      stateVersion: 1,
      deadlineAt: new Date(Date.now() + 60_000),
      publicState: {
        engine: "guessCharacter",
        phase: "selection",
        players: { alice: { selected: true }, bob: { selected: false } },
      },
    };
    class TestError extends Error {
      constructor(readonly code: string, message: string) {
        super(message);
      }
    }

    await applyGuessAction({
      transaction,
      gameRef: docRef,
      FieldValue,
      game,
      uid: "bob",
      action: {
        actionType: "select",
        payload: { characterId: "luffy", stateVersion: 1 },
      },
      now: new Date(),
      HttpsError: TestError,
      secretSnap: {
        exists: true,
        data: () => ({ selections: { alice: "zoro" } }),
      },
      resolvedCharacter: { id: "luffy" },
      db: {},
      gameId: "g1",
    });

    expect(published?.publicState.phase).toBe("ask");
    expect(published?.publicState.prompt.artwork.assetId).toMatch(
      /^pgart_[a-f0-9]{12}$/,
    );
    expect(JSON.stringify(published?.publicState.prompt).toLowerCase())
      .not.toContain("luffy");
  });
});
