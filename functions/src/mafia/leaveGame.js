// Authoritative leave handling for games once the waiting lobby is locked.
function defaultDependencies() {
  const admin = require("firebase-admin");
  const { HttpsError } = require("firebase-functions/v2/https");
  const { checkWinCondition } = require("./winConditionChecker");
  return {
    db: admin.firestore(),
    FieldValue: admin.firestore.FieldValue,
    HttpsError,
    checkWinCondition,
  };
}

const { roleLabel } = require("./roleLabels");
const { postFromActivity } = require("../chatCardWriter");
const { toMafiaActivity } = require("./mafiaActivity");
const {
  leaveTransition,
  validGameId,
  activeLeavePlayerUpdate,
  waitingLeavePlayerUpdate,
} = require("./leaveTransition");

// Master Spec 13.7: an elimination writes the public event, reveals the role and
// opens a short last-words window. The role value itself is read from the
// private subcollection on the server and written to the public document, which
// is what makes the reveal safe under the rules.
async function recordElimination(tx, {
  db, FieldValue, gameRef, playersRef, gameId, game, uid, cause,
}) {
  const privateRef = playersRef.doc(uid).collection("private").doc("data");
  const privateSnap = await tx.get(privateRef);
  const role = privateSnap.exists && privateSnap.data() && privateSnap.data().role
    ? privateSnap.data().role
    : null;
  const playerSnap = await tx.get(playersRef.doc(uid));
  const username = playerSnap.exists && typeof playerSnap.data().username === "string"
    ? playerSnap.data().username.trim().slice(0, 80)
    : "A player";
  const label = roleLabel(role);
  tx.set(gameRef.collection("events").doc(`eliminated-${cause}-${uid}`), {
    type: "PlayerEliminated",
    message: `${username} left the game. They were ${label}.`,
    createdAt: FieldValue.serverTimestamp(),
    payload: {
      playerId: uid,
      cause,
      role: role || null,
      dayNumber: game.currentDay || 0,
      nightNumber: game.currentNight || 0,
    },
  });
  if (typeof game.groupId === "string" && game.groupId) {
    const card = require("../chatCardWriter").cardFromActivity(
      require("./mafiaActivity").toMafiaActivity(
        {
          type: "PlayerEliminated",
          actorId: "system",
          payload: { playerId: uid, cause, role: role || null },
        },
        { id: gameId, groupId: game.groupId, type: "mafia" },
      ),
    );
    if (card) {
      tx.set(
        db.collection("groups").doc(game.groupId)
          .collection("messages").doc(card.messageId),
        { ...card, senderId: "system", createdAt: FieldValue.serverTimestamp() },
      );
    }
  }
}

/**
 * Dependency-injected leave callable. Firebase Functions passes Admin SDK
 * dependencies; the Worker passes its Firestore gateway. The protocol is the
 * same in both deployments.
 */
function createMafiaLeaveGame(dependencies = {}) {
  const {
    db, FieldValue, HttpsError, checkWinCondition,
  } = dependencies;
  if (!db || !FieldValue || !HttpsError) {
    throw new Error("createMafiaLeaveGame requires db, FieldValue and HttpsError.");
  }
  const checkWin = typeof checkWinCondition === "function"
    ? checkWinCondition
    : async () => undefined;

  async function leaveMafiaGame(request) {
    if (!request.auth) {
      throw new HttpsError("unauthenticated", "Authentication is required.");
    }
    const suppliedGameId = request.data && request.data.gameId;
    if (!validGameId(suppliedGameId)) {
      throw new HttpsError(
        "invalid-argument",
        "gameId must be a non-empty string of at most 128 characters.",
      );
    }

    const gameId = suppliedGameId.trim();
    const uid = request.auth.uid;
    const gameRef = db.collection("mafia_games").doc(gameId);
    const playersRef = gameRef.collection("players");
    const playerRef = playersRef.doc(uid);
    let outcome;
    let cancelledGroupId = null;

    await db.runTransaction(async (tx) => {
      const gameSnap = await tx.get(gameRef);
      if (!gameSnap.exists) {
        outcome = "missing";
        return;
      }
      const game = gameSnap.data() || {};
      const playerSnap = await tx.get(playerRef);
      const transition = leaveTransition(
        game.status,
        playerSnap.exists ? playerSnap.data() : null,
        game.playersCount,
        game.minPlayers,
      );
      if (transition.kind === "already-left") {
        outcome = playerSnap.exists ? "already-left" : "missing-player";
        return;
      }
      if (transition.kind === "unsupported") {
        throw new HttpsError("failed-precondition", "This game can no longer be left.");
      }

      if (transition.kind === "active-left") {
        tx.update(playerRef, activeLeavePlayerUpdate(FieldValue));
        const currentCount = Number.isInteger(game.playersCount) ? game.playersCount : 0;
        tx.update(gameRef, { playersCount: Math.max(0, currentCount - 1) });
        await recordElimination(tx, {
          db, FieldValue, gameRef, playersRef, gameId, game, uid, cause: "leave",
        });
        outcome = "left-active";
        return;
      }

      if (transition.kind === "waiting-left") {
        tx.update(playerRef, waitingLeavePlayerUpdate(FieldValue));
        tx.update(gameRef, { playersCount: transition.nextCount });
        outcome = "left-waiting";
        return;
      }

      // Match the existing starting-game cancellation behavior and clear a
      // marker only if it still identifies this exact game.
      cancelledGroupId = typeof game.groupId === "string" ? game.groupId : null;
      tx.update(gameRef, {
        playersCount: transition.nextCount,
        status: "CANCELLED",
        currentPhase: "CANCELLED",
        roleAssignmentClaim: FieldValue.delete(),
      });
      if (typeof game.groupId === "string" && game.groupId) {
        const groupRef = db.collection("groups").doc(game.groupId);
        const groupSnap = await tx.get(groupRef);
        if (groupSnap.exists && groupSnap.data().activeGameId === gameId) {
          tx.update(groupRef, {
            activeGameId: FieldValue.delete(),
            gameStatus: FieldValue.delete(),
            hasRunningGame: false,
          });
        }
      }
      outcome = "cancelled-starting";
    });

    if (outcome === "cancelled-starting" && cancelledGroupId) {
      await postFromActivity(
        db,
        FieldValue,
        toMafiaActivity(
          { type: "GameCancelled", actorId: "system", payload: { reason: "host_left" } },
          { id: gameId, groupId: cancelledGroupId, type: "mafia" },
        ),
      );
    }

    // Re-read after the leave transaction. This prevents a stale pre-leave
    // snapshot from delaying resolution after a team balance changes.
    if (outcome === "left-active") {
      const freshGame = await gameRef.get();
      if (freshGame.exists) {
        await checkWin(gameId, freshGame.data());
      }
    }
    return { ok: true, outcome };
  }

  return { leaveMafiaGame };
}

let cachedDefault;
function getDefault() {
  if (!cachedDefault) cachedDefault = createMafiaLeaveGame(defaultDependencies());
  return cachedDefault;
}

module.exports = {
  createMafiaLeaveGame,
  leaveMafiaGame: (...args) => getDefault().leaveMafiaGame(...args),
  leaveTransition,
  validGameId,
  activeLeavePlayerUpdate,
};
