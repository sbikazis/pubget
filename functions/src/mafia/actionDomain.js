"use strict";

// Admin-only dependencies are resolved lazily so the same module can be
// imported by the Worker's Firestore gateway, where firebase-admin is absent.
function defaultDependencies() {
  const admin = require("firebase-admin");
  const { HttpsError } = require("firebase-functions/v2/https");
  const { checkWinCondition } = require("./winConditionChecker");
  const db = require("../lazyAdmin").firestore;
  return {
    db,
    FieldValue: admin.firestore.FieldValue,
    Timestamp: admin.firestore.Timestamp,
    HttpsError,
    checkWinCondition,
  };
}

const NIGHT_ROLES = new Set(["mafia", "don", "doctor", "detective"]);
const MAFIA_ROLES = new Set(["mafia", "don"]);

/**
 * Mafia gameplay writes. The dependency injection boundary lets the same
 * domain run unchanged behind Firebase Functions and behind the Worker's
 * Firestore gateway, so the callable contract cannot drift.
 */
function isDeadlineExpired(value, nowMs = Date.now()) {
  if (!value) return false;
  const deadlineMs = typeof value.toMillis === "function"
    ? value.toMillis()
    : value instanceof Date
      ? value.getTime()
      : Number(value);
  return Number.isFinite(deadlineMs) && deadlineMs <= nowMs;
}

function createMafiaActions(dependencies = {}) {
  const {
    db, FieldValue, Timestamp, HttpsError, checkWinCondition,
  } = dependencies;
  if (!db || !FieldValue || !Timestamp || !HttpsError) {
    throw new Error("createMafiaActions requires db, FieldValue, Timestamp and HttpsError.");
  }
  const checkWin = typeof checkWinCondition === "function"
    ? checkWinCondition
    : async () => undefined;

  function requireUid(request) {
    if (!request?.auth?.uid) {
      throw new HttpsError("unauthenticated", "Authentication is required.");
    }
    return request.auth.uid;
  }

  function string(value, max = 128) {
    return typeof value === "string" && value.trim().length > 0 &&
      value.trim().length <= max;
  }

  function idempotentRef(gameRef, uid, actionId) {
    return gameRef.collection("action_receipts").doc(`${uid}_${actionId}`);
  }

  /**
   * All gameplay writes go through this callable. Firestore rules intentionally
   * reject client-created actions; the scheduler remains the only writer of
   * outcomes.
   */
  async function submitMafiaAction(request) {
    const uid = requireUid(request);
    const data = request.data || {};
    const gameId = data.gameId;
    const actionId = data.actionId;
    const type = data.type;
    const targetId = data.targetId;
    if (!string(gameId) || !string(actionId, 160) || !string(type, 40)) {
      throw new HttpsError("invalid-argument", "gameId, actionId and type are required.");
    }
    const gameRef = db.collection("mafia_games").doc(gameId.trim());
    const result = await db.runTransaction(async (tx) => {
      const gameSnap = await tx.get(gameRef);
      if (!gameSnap.exists) throw new HttpsError("not-found", "Mafia game not found.");
      const game = gameSnap.data() || {};
      if (["GAME_OVER", "CANCELLED"].includes(game.status) ||
          ["GAME_OVER", "CANCELLED"].includes(game.currentPhase)) {
        throw new HttpsError("failed-precondition", "This Mafia game is over.");
      }
      const playerRef = gameRef.collection("players").doc(uid);
      const playerSnap = await tx.get(playerRef);
      if (!playerSnap.exists) {
        throw new HttpsError("permission-denied", "You are not in this game.");
      }
      const player = playerSnap.data() || {};
      const submittingLastWords = type === "last_words";
      if (player.hasLeft === true || (!submittingLastWords && player.isAlive !== true)) {
        throw new HttpsError("failed-precondition", "Spectators cannot change the game.");
      }
      const receiptRef = idempotentRef(gameRef, uid, actionId.trim());
      const receipt = await tx.get(receiptRef);
      if (receipt.exists) {
        return { duplicate: true, result: receipt.data().result || "accepted" };
      }
      const privateRef = playerRef.collection("private").doc("data");
      const privateSnap = await tx.get(privateRef);
      const privateData = privateSnap.exists ? privateSnap.data() || {} : {};
      const phase = game.currentPhase || game.status;
      const resultName = "accepted";

      if (type === "last_words") {
        if (player.isAlive === true || string(player.lastWords, 280)) {
          throw new HttpsError("failed-precondition", "Last words are already closed.");
        }
        if (!string(data.text, 280)) {
          throw new HttpsError("invalid-argument", "Last words must be short.");
        }
        // `canSayLastWords` means "may submit right now", so it closes the
        // moment the words land. The text is the durable record.
        tx.update(playerRef, {
          lastWords: data.text.trim(),
          lastWordsAt: FieldValue.serverTimestamp(),
          canSayLastWords: false,
        });
      } else if (type === "mafia_message") {
        if (!MAFIA_ROLES.has(privateData.role) || !string(data.text, 1000)) {
          throw new HttpsError("permission-denied", "Only Mafia members can use this channel.");
        }
        tx.create(gameRef.collection("mafia_messages").doc(), {
          senderId: uid,
          text: data.text.trim(),
          createdAt: FieldValue.serverTimestamp(),
        });
      } else if (type === "night_action") {
        if (phase !== "NIGHT" || !NIGHT_ROLES.has(privateData.role) ||
            player.canUseAbility === false || isDeadlineExpired(game.phaseEndsAt)) {
          throw new HttpsError("failed-precondition", "This role cannot act now.");
        }
        if (!string(targetId)) throw new HttpsError("invalid-argument", "A target is required.");
        const targetSnap = await tx.get(gameRef.collection("players").doc(targetId));
        const target = targetSnap.exists ? targetSnap.data() || {} : null;
        if (!target || target.isAlive !== true || target.hasLeft === true) {
          throw new HttpsError("invalid-argument", "Choose a living player.");
        }
        if (["mafia", "don"].includes(privateData.role) && targetId === uid) {
          throw new HttpsError("invalid-argument", "You cannot target yourself.");
        }
        if (privateData.role === "doctor" && privateData.lastDoctorTargetId === targetId) {
          throw new HttpsError("invalid-argument", "Doctor cannot protect the same player twice.");
        }
        const actionRef = gameRef.collection("night_actions").doc(`${uid}_n${game.currentNight}`);
        tx.set(actionRef, {
          actionId: actionId.trim(),
          playerId: uid,
          targetId: targetId.trim(),
          nightNumber: game.currentNight,
          role: privateData.role,
          submittedAt: FieldValue.serverTimestamp(),
        });
      } else if (type === "vote") {
        if (phase !== "VOTING" || player.canVote === false ||
            isDeadlineExpired(game.phaseEndsAt)) {
          throw new HttpsError("failed-precondition", "Voting is not open.");
        }
        if (!string(targetId) || targetId === uid) {
          throw new HttpsError("invalid-argument", "Choose another living player.");
        }
        const targetSnap = await tx.get(gameRef.collection("players").doc(targetId));
        if (!targetSnap.exists || targetSnap.data().isAlive !== true) {
          throw new HttpsError("invalid-argument", "Choose a living player.");
        }
        const candidates = Array.isArray(game.revoteCandidates) ? game.revoteCandidates : [];
        if (candidates.length > 0 && !candidates.includes(targetId)) {
          throw new HttpsError("invalid-argument", "The re-vote is only between tied players.");
        }
        const voteRef = gameRef.collection("votes").doc(`${uid}_d${game.currentDay}`);
        tx.set(voteRef, {
          actionId: actionId.trim(),
          voterId: uid,
          targetId: targetId.trim(),
          dayNumber: game.currentDay,
          voteRound: game.voteRound || 1,
          time: FieldValue.serverTimestamp(),
        });
      } else if (type === "end_turn") {
        if (phase !== "DISCUSSION" || game.currentSpeakerId !== uid ||
            isDeadlineExpired(game.turnEndsAt)) {
          throw new HttpsError("failed-precondition", "It is not your speaking turn.");
        }
        const order = Array.isArray(game.speakingOrder) ? game.speakingOrder : [];
        const currentIndex = order.indexOf(uid);
        const nextSpeakerId = currentIndex >= 0 ? order[currentIndex + 1] : null;
        if (nextSpeakerId) {
          tx.update(gameRef, {
            currentSpeakerId: nextSpeakerId,
            turnStartedAt: FieldValue.serverTimestamp(),
            turnEndsAt: Timestamp.fromMillis(Date.now() + 20_000),
          });
        } else {
          tx.update(gameRef, {
            status: "VOTING",
            currentPhase: "VOTING",
            voteRound: 1,
            revoteCandidates: null,
            phaseStartedAt: FieldValue.serverTimestamp(),
            phaseEndsAt: Timestamp.fromMillis(Date.now() + 45_000),
            serverStartedAt: FieldValue.serverTimestamp(),
            serverEndsAt: Timestamp.fromMillis(Date.now() + 45_000),
            currentSpeakerId: null,
          });
        }
      } else {
        throw new HttpsError("invalid-argument", "Unsupported Mafia action.");
      }
      tx.create(receiptRef, {
        actionId: actionId.trim(),
        uid,
        type,
        result: resultName,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { duplicate: false, result: resultName };
    });
    if (result.result === "accepted" && type === "night_action") {
      const fresh = await gameRef.get();
      if (fresh.exists) await checkWin(gameId, fresh.data());
    }
    return { ok: true, ...result };
  }

  async function sendMafiaChat(request) {
    const uid = requireUid(request);
    const { gameId, text } = request.data || {};
    if (!string(gameId) || !string(text, 1000)) {
      throw new HttpsError("invalid-argument", "gameId and text are required.");
    }
    const gameRef = db.collection("mafia_games").doc(gameId.trim());
    await db.runTransaction(async (tx) => {
      const [gameSnap, playerSnap] = await Promise.all([
        tx.get(gameRef),
        tx.get(gameRef.collection("players").doc(uid)),
      ]);
      const game = gameSnap.data() || {};
      const player = playerSnap.data() || {};
      if (!playerSnap.exists || player.isAlive !== true || player.canSpeak === false ||
          !["DAY", "DISCUSSION", "VOTING"].includes(game.currentPhase)) {
        throw new HttpsError("failed-precondition", "Chat is not open for you.");
      }
      tx.create(gameRef.collection("chat").doc(), {
        senderId: uid,
        sender: player.username || uid,
        senderAvatar: player.avatar || "",
        text: text.trim(),
        type: "player",
        time: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true };
  }

  async function heartbeatMafia(request) {
    const uid = requireUid(request);
    const { gameId } = request.data || {};
    if (!string(gameId)) throw new HttpsError("invalid-argument", "gameId is required.");
    const playerRef = db.collection("mafia_games").doc(gameId.trim())
      .collection("players").doc(uid);
    const snap = await playerRef.get();
    if (!snap.exists) {
      throw new HttpsError("not-found", "You are not in this game.");
    }
    // A heartbeat from someone who already left must not clear their
    // disconnect flag and put them back in front of a client as connected.
    const player = snap.data() || {};
    if (player.hasLeft === true) {
      throw new HttpsError("failed-precondition", "You have left this game.");
    }
    if (player.inactiveAt) {
      throw new HttpsError("failed-precondition", "Your reconnect window has expired.");
    }
    await playerRef.update({
      lastSeenAt: FieldValue.serverTimestamp(),
      isDisconnected: false,
      reconnectUntil: FieldValue.delete(),
    });
    return { ok: true };
  }

  return { submitMafiaAction, sendMafiaChat, heartbeatMafia };
}

let cachedDefaultActions;
function getDefaultActions() {
  if (!cachedDefaultActions) cachedDefaultActions = createMafiaActions(defaultDependencies());
  return cachedDefaultActions;
}

module.exports = {
  createMafiaActions,
  isDeadlineExpired,
  submitMafiaAction: (...args) => getDefaultActions().submitMafiaAction(...args),
  sendMafiaChat: (...args) => getDefaultActions().sendMafiaChat(...args),
  heartbeatMafia: (...args) => getDefaultActions().heartbeatMafia(...args),
};
