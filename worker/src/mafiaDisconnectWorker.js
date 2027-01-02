"use strict";

// Worker port of functions/src/mafia/disconnectHandler.js. Master Spec §13.8
// requires a vanished client to become DISCONNECTED and then inactive without
// freezing the match. Firebase's onSchedule wrapper cannot deploy on the
// billing-free project, so the Worker's scheduled handler calls this directly.
function createMafiaDisconnectHandler(deps = {}) {
  const { db, FieldValue, Timestamp, checkWinCondition } = deps;
  if (!db || !FieldValue || !Timestamp || typeof checkWinCondition !== "function") {
    throw new Error(
      "createMafiaDisconnectHandler requires db, FieldValue, Timestamp and checkWinCondition.",
    );
  }

  const DISCONNECT_THRESHOLD_SECONDS = 90;
  const RECONNECT_WINDOW_SECONDS = 60;
  const ACTIVE_STATUSES = [
    "WAITING",
    "STARTING",
    "ROLE_REVEAL",
    "NIGHT",
    "DAY",
    "DISCUSSION",
    "VOTING",
    "VOTE_RESULT",
    "RESOLUTION",
  ];

  async function markDisconnectedPlayers() {
    const gamesSnap = await db
      .collection("mafia_games")
      .where("status", "in", ACTIVE_STATUSES)
      .get();

    const thresholdMs = Date.now() - DISCONNECT_THRESHOLD_SECONDS * 1000;

    for (const gameDoc of gamesSnap.docs) {
      const playersSnap = await gameDoc.ref.collection("players").get();
      const batch = db.batch();
      let hasChanges = false;
      const now = Date.now();

      playersSnap.docs.forEach((playerDoc) => {
        const player = playerDoc.data() || {};
        if (player.hasLeft === true || player.inactiveAt) return;
        if (player.isDisconnected === true) {
          const reconnectUntil = player.reconnectUntil?.toMillis?.() || 0;
          if (reconnectUntil > 0 && reconnectUntil <= now) {
            batch.update(playerDoc.ref, {
              isAlive: false,
              canVote: false,
              canSpeak: false,
              canUseAbility: false,
              inactiveAt: FieldValue.serverTimestamp(),
            });
            hasChanges = true;
          }
          return;
        }

        const lastSeenMs = player.lastSeenAt
          ? player.lastSeenAt.toMillis()
          : 0;
        if (lastSeenMs === 0 || lastSeenMs < thresholdMs) {
          batch.update(playerDoc.ref, {
            isDisconnected: true,
            reconnectUntil: Timestamp.fromMillis(
              now + RECONNECT_WINDOW_SECONDS * 1000,
            ),
          });
          hasChanges = true;
        }
      });

      if (hasChanges) {
        await batch.commit();
        const fresh = await gameDoc.ref.get();
        // Inactivity changes aliveness, so §13.5 requires an immediate check.
        await checkWinCondition(gameDoc.id, fresh.data() || {});
      }
    }
  }

  return { markDisconnectedPlayers };
}

module.exports = { createMafiaDisconnectHandler };
