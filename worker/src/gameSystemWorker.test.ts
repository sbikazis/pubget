import { describe, expect, test, vi } from "vitest";
import { FieldValue } from "./firestoreGateway";
import chatCardsModule from "./chatCardWorker.js";
import winModule from "./mafiaWinWorker.js";
import schedulerModule from "./phaseSchedulerWorker.js";

const chatCards = chatCardsModule as any;
const { winnerFromAliveTeams } = winModule as any;
const { createMafiaPhaseScheduler } = schedulerModule as any;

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
      messageId: "card-game-gm1-created",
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
});
