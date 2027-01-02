"use strict";

// Worker port of the Mafia phase scheduler. The Firebase onSchedule wrapper is
// intentionally removed: the Cloudflare Worker's `scheduled` handler calls
// processPhaseTransitions directly with the same injected domain services.
function createMafiaPhaseScheduler(deps) {


const { nextPhase, durationOf, PHASE_MESSAGES } = require("./phaseFlow");
const { toMafiaActivity } = require("./mafiaActivity");


const ACTIVE_LOOP_STATUSES = [
  "ROLE_REVEAL", "NIGHT", "DAY", "DISCUSSION", "VOTING", "RESOLUTION",
];
const CLAIM_LEASE_MS = 5 * 60 * 1000;

async function processPhaseTransitions() {
  const now = deps.Timestamp.now();

  const expiredGames = await deps.db
    .collection("mafia_games")
    .where("status", "in", ACTIVE_LOOP_STATUSES)
    .where("phaseEndsAt", "<=", now)
    .get();

  for (const doc of expiredGames.docs) {
    await advancePhase(doc.id, doc.data());
  }

  const discussionGames = await deps.db.collection("mafia_games")
    .where("status", "==", "DISCUSSION").get();
  for (const doc of discussionGames.docs) {
    const turnEndsAt = doc.data().turnEndsAt;
    if (turnEndsAt?.toMillis?.() <= Date.now()) {
      await advanceDiscussionTurn(doc.id);
    }
  }

  const pendingFinalizations = await deps.db.collection("mafia_games")
    .where("status", "==", "GAME_OVER")
    .where("finalizationState", "==", "pending")
    .limit(50)
    .get();
  for (const doc of pendingFinalizations.docs) {
    await deps.recoverFinishedGame(doc.id, doc.data());
  }
}

async function advanceDiscussionTurn(gameId) {
  const gameRef = deps.db.collection("mafia_games").doc(gameId);
  await deps.db.runTransaction(async (tx) => {
    const gameSnap = await tx.get(gameRef);
    if (!gameSnap.exists) return;
    const game = gameSnap.data() || {};
    if (game.currentPhase !== "DISCUSSION") return;
    const players = await tx.get(gameRef.collection("players"));
    const eligible = new Set(players.docs
      .filter((doc) => doc.data().isAlive === true &&
        doc.data().hasLeft !== true && doc.data().isDisconnected !== true)
      .map((doc) => doc.id));
    const order = (game.speakingOrder || []).filter((id) => eligible.has(id));
    const currentIndex = order.indexOf(game.currentSpeakerId);
    const nextSpeakerId = currentIndex >= 0 ? order[currentIndex + 1] : order[0];
    if (nextSpeakerId && nextSpeakerId !== game.currentSpeakerId) {
      tx.update(gameRef, {
        currentSpeakerId: nextSpeakerId,
        turnStartedAt: deps.FieldValue.serverTimestamp(),
        turnEndsAt: deps.Timestamp.fromMillis(Date.now() + 20_000),
      });
    } else {
      tx.update(gameRef, {
        status: "VOTING",
        currentPhase: "VOTING",
        currentSpeakerId: null,
        voteRound: 1,
        revoteCandidates: null,
        phaseStartedAt: deps.FieldValue.serverTimestamp(),
        phaseEndsAt: deps.Timestamp.fromMillis(Date.now() + 45_000),
        serverStartedAt: deps.FieldValue.serverTimestamp(),
        serverEndsAt: deps.Timestamp.fromMillis(Date.now() + 45_000),
      });
    }
  });
}

async function advancePhase(gameId, gameData) {
  const gameRef = deps.db.collection("mafia_games").doc(gameId);
  const current = gameData.currentPhase || gameData.status;
  const claimId = `${globalThis.crypto?.randomUUID?.() || "scheduler"}:${Date.now()}:${gameId}`;
  const claimed = await deps.db.runTransaction(async (tx) => {
    const snap = await tx.get(gameRef);
    const data = snap.data();
    const claimedBy = data && data.phaseTransitionClaim;
    const expiresAt = claimedBy && claimedBy.expiresAt;
    const leaseExpired = !expiresAt || typeof expiresAt.toMillis !== "function" ||
      expiresAt.toMillis() <= Date.now();
    if (!snap.exists || !data || (data.currentPhase || data.status) !== current ||
        (!data.phaseEndsAt || typeof data.phaseEndsAt.toMillis !== "function" ||
        data.phaseEndsAt.toMillis() > Date.now()) || (claimedBy && !leaseExpired) ||
        ["GAME_OVER", "CANCELLED"].includes(data.status)) return false;
    tx.update(gameRef, {
      phaseTransitionClaim: {
        owner: claimId,
        expiresAt: deps.Timestamp.fromMillis(Date.now() + CLAIM_LEASE_MS),
      },
    });
    return true;
  });
  if (!claimed) return;

  try {
    if (current === "NIGHT") {
      await deps.resolveNight(gameId, gameData);
      await deps.checkWinCondition(gameId, (await gameRef.get()).data());
    }

    if (current === "VOTING") {
      await deps.resolveVotes(gameId, gameData);
      await deps.checkWinCondition(gameId, (await gameRef.get()).data());
    }

    const freshSnap = await gameRef.get();
    const freshData = freshSnap.data();
    if (["GAME_OVER", "CANCELLED"].includes(freshData.status)) {
      await releaseClaim(gameRef, claimId);
      return;
    }

    const afterResolution = await gameRef.get();
    const afterData = afterResolution.data() || {};
    // If resolveVotes set revoteCandidates (tie → re-vote), stay in VOTING.
    if (afterData.currentPhase === "VOTING" &&
        Array.isArray(afterData.revoteCandidates) &&
        afterData.revoteCandidates.length > 0) {
      await releaseClaim(gameRef, claimId);
      return;
    }

    const next = nextPhase(current);
    if (!next) {
      throw new Error(`Refusing unknown Mafia phase transition from "${current}".`);
    }
    const durationSeconds = durationOf(next);
    const endsAtMs = Date.now() + durationSeconds * 1000;
    const phaseEndsAt = deps.Timestamp.fromMillis(endsAtMs);

    const updateData = {
      status: next,
      currentPhase: next,
      phaseEndsAt,
      phaseStartedAt: deps.FieldValue.serverTimestamp(),
      serverStartedAt: deps.FieldValue.serverTimestamp(),
      serverEndsAt: phaseEndsAt,
      phaseHistory: deps.FieldValue.arrayUnion({
        from: current,
        to: next,
        at: new Date(),
      }),
      phaseTransitionClaim: deps.FieldValue.delete(),
    };

    if (next === "NIGHT") {
      updateData.currentNight = deps.FieldValue.increment(1);
      updateData.voteRound = deps.FieldValue.delete();
      updateData.revoteCandidates = deps.FieldValue.delete();
    } else if (next === "DAY") {
      updateData.currentDay = deps.FieldValue.increment(1);
    }
    if (next === "DISCUSSION") {
      const alive = (await gameRef.collection("players").get()).docs
        .filter((doc) => doc.data().isAlive === true && doc.data().hasLeft !== true)
        .map((doc) => doc.id);
      updateData.speakingOrder = alive;
      updateData.currentSpeakerId = alive[0] || null;
      updateData.turnStartedAt = deps.FieldValue.serverTimestamp();
      updateData.turnEndsAt = deps.Timestamp.fromMillis(Date.now() + 20_000);
    }
    if (next === "VOTING") {
      updateData.voteRound = 1;
      updateData.revoteCandidates = deps.FieldValue.delete();
    }

    const ownership = await gameRef.get();
    if (!ownership.exists || ownership.data().phaseTransitionClaim?.owner !== claimId) return;
    const batch = deps.db.batch();
    batch.update(gameRef, updateData);
    batch.set(gameRef.collection("events").doc(`phase-${current}-${gameData.currentNight || gameData.currentDay || 0}`), {
      type: "PhaseChanged",
      message: PHASE_MESSAGES[next] || `The game moved to ${next}.`,
      createdAt: deps.FieldValue.serverTimestamp(),
      payload: { from: current, to: next },
    });

    // Reset canSpeak for all alive non-left players on night start.
    if (next === "NIGHT") {
      const playersSnap = await gameRef.collection("players").get();
      playersSnap.docs.forEach((doc) => {
        const player = doc.data();
        if (player.isAlive === true && player.hasLeft !== true && player.canSpeak === false) {
          batch.update(doc.ref, { canSpeak: true });
        }
      });
    }

    await batch.commit();
    const chatEventType = next === "NIGHT"
      ? "NightStarted"
      : next === "DAY"
        ? "DayStarted"
        : null;
    if (chatEventType && freshData.groupId) {
      try {
        await deps.postFromActivity(
          db,
          deps.FieldValue,
          toMafiaActivity(
            { type: chatEventType, actorId: "system", payload: { phase: next } },
            { id: gameId, groupId: freshData.groupId, type: "mafia" },
          ),
        );
      } catch (_) {
        // Chat cards are projections and never block the game state machine.
      }
    }
  } catch (error) {
    // Permit the scheduled retry only if this invocation still owns the claim.
    await deps.db.runTransaction(async (tx) => {
      const snap = await tx.get(gameRef);
      if (snap.exists && snap.data().phaseTransitionClaim?.owner === claimId) {
        tx.update(gameRef, { phaseTransitionClaim: deps.FieldValue.delete() });
      }
    });
    throw error;
  }
}

async function releaseClaim(gameRef, owner) {
  await deps.db.runTransaction(async (tx) => {
    const snap = await tx.get(gameRef);
    if (snap.exists && snap.data().phaseTransitionClaim?.owner === owner) {
      tx.update(gameRef, { phaseTransitionClaim: deps.FieldValue.delete() });
    }
  });
}

module.exports = { processPhaseTransitions, advancePhase, advanceDiscussionTurn };

  return { processPhaseTransitions, advancePhase, advanceDiscussionTurn };
}

module.exports = { createMafiaPhaseScheduler };
