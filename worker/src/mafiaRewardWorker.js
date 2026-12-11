"use strict";

// Worker adapter for Mafia rewards. The reward contract is identical to
// functions/src/mafia/rewardDistributor.js; only the Admin-SDK singletons are
// replaced with the domains the Worker callable factory already owns.
async function distributeRewards(gameId, gameRef, winner, playersSnap, deps = {}) {
  const { economy, achievements, FieldValue } = deps;
  if (!economy || !achievements || !FieldValue) {
    throw new Error("distributeRewards requires economy, achievements and FieldValue.");
  }
  const already = await gameRef.get();
  if (already.exists && already.data()?.rewardsDistributed === true) return;

  const privateSnaps = await Promise.all(
    playersSnap.docs.map((doc) =>
      doc.ref.collection("private").doc("data").get(),
    ),
  );

  const winningUserIds = new Set();
  const losingUserIds = new Set();
  playersSnap.docs.forEach((doc, index) => {
    const player = doc.data() || {};
    if (player.hasLeft === true) return;
    const team = privateSnaps[index].exists
      ? privateSnaps[index].data().team
      : "citizens";
    const userId = player.userId || doc.id;
    if (typeof userId !== "string" || userId.length === 0) return;
    if (team === winner) winningUserIds.add(userId);
    else if (winner && team !== winner) losingUserIds.add(userId);
  });

  await economy.grantDomainRewards([...winningUserIds], {
    type: "earn_mafia_win",
    referenceId: gameId,
    source: "mafia",
  });
  await economy.grantDomainRewards([...losingUserIds], {
    type: "earn_mafia_loss",
    referenceId: gameId,
    source: "mafia",
  });
  await achievements.evaluate({
    type: "game_won",
    userIds: [...winningUserIds],
    source: "mafia",
    metadata: { gameId },
  });
  await achievements.evaluate({
    type: "game_completed",
    userIds: playersSnap.docs.map((doc) => doc.id),
    source: "mafia",
    metadata: { gameId },
  });
  await gameRef.update({
    rewardsDistributed: true,
    rewardsDistributedAt: FieldValue.serverTimestamp(),
    rewards: { winner: 10, loser: 2, currency: "coins" },
  });
}

module.exports = { distributeRewards };
