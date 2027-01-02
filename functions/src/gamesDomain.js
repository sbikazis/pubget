"use strict";

// Games domain (PUBGET REBIRTH — PROMPT 1) — reusable game infrastructure only.
//
// Architecture: UI → Provider → Repository → this engine → Firestore.
// Game-specific rules (Mafia roles, guess scoring, etc.) do NOT belong here.
// Chat documents are never constructed here. Create/complete emit a
// toGameActivity contract; chatCardWriter posts the system card.
//
// The Games domain is fully decoupled from Events. Games are created ONLY
// from a group chat (creationSource: "group_chat"), server-authoritatively
// timed, scored and rewarded, and follow the lifecycle:
//
//   CREATED → WAITING → STARTING → IN_PROGRESS → (COMPLETED | CANCELLED)
//
// There is no pause/resume and no admin force-completion; completion is an
// engine-owned operation so rewards cannot be manufactured.

const { ROLE_PERMISSIONS, normalizeRole } = require("./groupsDomain");
const { hasPermission } = require("./pubgetRanks");
const { engineFor } = require("./gameEngines");
const {
  secretRef,
  isExpired,
  rejectStale,
  resolveCharacter,
  resolveAnime,
  resolveAnimeByText,
  loadAnimePool,
  animeIdFromPayload,
  animeTextFromPayload,
  characterIdFromPayload,
} = require("./gameEngines/helpers");
const { postFromActivity } = require("./chatCardWriter");

const TITLE_MAX = 80;
const DESCRIPTION_MAX = 500;
const GAME_ID_MAX = 128;
const ACTION_TYPE_MAX = 64;
const PAYLOAD_JSON_MAX = 8192;
const RECIPIENT_CAP = 200;
const DAILY_CREATION_LIMIT = 2;
const WAITING_ROOM_TIMEOUT_SECONDS = 15 * 60;

const GAME_TYPES = ["guessCharacter", "animeChain", "emojiAnimeGuess"];

const GAME_TYPE_REGISTRY = {
  guessCharacter: {
    name: "Guess the Character",
    version: 1,
    implemented: true,
    genericCreate: true,
    capabilities: {
      usesRounds: false, usesScoring: true, minPlayers: 2, maxPlayers: 2,
      minRounds: 1, maxRounds: 1,
      defaultRounds: 1, defaultTimer: 20,
      minTimerSeconds: 10, maxTimerSeconds: 60,
    },
  },
  animeChain: {
    name: "Anime Chain",
    version: 1,
    implemented: true,
    genericCreate: true,
    capabilities: {
      usesRounds: true, usesScoring: true, minPlayers: 2, maxPlayers: 2,
      defaultRounds: 8, defaultTimer: 25,
      minTimerSeconds: 12, maxTimerSeconds: 60,
    },
  },
  emojiAnimeGuess: {
    name: "Emoji Anime Guess",
    version: 1,
    implemented: true,
    genericCreate: true,
    capabilities: {
      usesRounds: true, usesScoring: true, minPlayers: 2, maxPlayers: 4,
      minRounds: 1, maxRounds: 3,
      minTimerSeconds: 12, maxTimerSeconds: 45,
      defaultRounds: 1, defaultTimer: 25,
    },
  },
};

const STATUSES = [
  "CREATED", "WAITING", "STARTING", "IN_PROGRESS", "COMPLETED", "CANCELLED",
];

const TRANSITIONS = {
  CREATED: new Set(["WAITING", "CANCELLED"]),
  WAITING: new Set(["STARTING", "CANCELLED"]),
  STARTING: new Set(["IN_PROGRESS", "CANCELLED"]),
  IN_PROGRESS: new Set(["COMPLETED", "CANCELLED"]),
  COMPLETED: new Set(),
  CANCELLED: new Set(),
};

const TERMINAL = new Set(["COMPLETED", "CANCELLED"]);

const EVENT_SCHEMA_VERSION = 1;

function validString(value, max) {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= max;
}

function validIdempotencyKey(value) {
  return typeof value === "string" && /^[A-Za-z0-9_-]{1,128}$/.test(value.trim());
}

function requireAuth(request, HttpsError) {
  if (!request || !request.auth || !validString(request.auth.uid, 128)) {
    throw new HttpsError("unauthenticated", "Authentication is required.");
  }
  return request.auth.uid;
}

function gameRef(db, gameId) {
  return db.collection("games").doc(gameId);
}

function creationLimitRef(db, uid, dayKey) {
  return db.collection("gameCreationLimits").doc(`${uid}_${dayKey}`);
}

function dayKeyOf(date) {
  return date.toISOString().slice(0, 10);
}

function participantRef(db, gameId, uid) {
  return gameRef(db, gameId).collection("participants").doc(uid);
}

function actionRef(db, gameId, actionId) {
  return gameRef(db, gameId).collection("actions").doc(actionId);
}

function eventRef(db, gameId, eventId) {
  return gameRef(db, gameId).collection("events").doc(eventId);
}

function groupRef(db, groupId) {
  return db.collection("groups").doc(groupId);
}

function memberRef(db, groupId, uid) {
  return groupRef(db, groupId).collection("members").doc(uid);
}

function roleRef(db, groupId, role) {
  return groupRef(db, groupId).collection("roles").doc(role);
}

function canTransition(from, to) {
  return STATUSES.includes(from) && STATUSES.includes(to) &&
    TRANSITIONS[from] && TRANSITIONS[from].has(to);
}

function assertTransition(from, to, HttpsError) {
  if (!canTransition(from, to)) {
    throw new HttpsError(
      "failed-precondition",
      `Cannot move a game from ${from} to ${to}.`,
    );
  }
}

function searchNameOf(title) {
  return title.trim().toLowerCase();
}

function displayNameOf(user, uid) {
  if (user && validString(user.username, 80)) return user.username.trim();
  if (user && validString(user.displayName, 80)) return user.displayName.trim();
  return uid;
}

function clampInt(value, fallback, min, max) {
  const n = Number.isInteger(value) ? value : Number.parseInt(value, 10);
  if (!Number.isFinite(n)) return fallback;
  return Math.min(max, Math.max(min, n));
}

// Mafia is an independent domain (Master Spec 13) and is never created here,
// so the games registry below is the single source of truth for the three
// Games of Axis 12.
function normalizeConfiguration(raw, spec) {
  const input = raw && typeof raw === "object" ? raw : {};
  const caps = spec.capabilities || {};
  const extra = input.extra && typeof input.extra === "object" &&
    !Array.isArray(input.extra)
    ? Object.fromEntries(
      Object.entries(input.extra).slice(0, 20).map(([key, value]) => {
        if (typeof key !== "string" || key.length > 32) return null;
        if (typeof value === "string") return [key, value.slice(0, 200)];
        if (typeof value === "number" || typeof value === "boolean") {
          return [key, value];
        }
        return null;
      }).filter(Boolean),
    )
    : {};
  const minCap = caps.minPlayers || 1;
  const maxCap = caps.maxPlayers || 16;
  // Player cardinality is a property of the game, not a client preference.
  // Keeping this server authoritative also prevents a creator from opening a
  // game which its engine cannot actually play.
  const minPlayers = minCap;
  const maxPlayers = maxCap;
  const difficultySource = input.difficulty || extra.difficulty;
  const difficulty = ["easy", "normal", "hard"].includes(difficultySource)
    ? difficultySource
    : "normal";
  return {
    minPlayers,
    maxPlayers,
    usesRounds: input.usesRounds === true || caps.usesRounds === true,
    roundCount: clampInt(
      input.roundCount ?? extra.roundCount,
      caps.defaultRounds ?? 5,
      caps.minRounds ?? 3,
      caps.maxRounds ?? 10,
    ),
    timerSeconds: clampInt(
      input.timerSeconds ?? extra.timerSeconds,
      caps.defaultTimer ?? 20,
      caps.minTimerSeconds ?? 10,
      caps.maxTimerSeconds ?? 60,
    ),
    difficulty,
    extra,
  };
}

function validateActionShape(input, HttpsError) {
  if (!validString(input.actionType, ACTION_TYPE_MAX)) {
    throw new HttpsError("invalid-argument", "actionType is invalid.");
  }
  const payload = input.payload && typeof input.payload === "object" &&
    !Array.isArray(input.payload)
    ? input.payload
    : {};
  let serialized;
  try {
    serialized = JSON.stringify(payload);
  } catch (_) {
    throw new HttpsError("invalid-argument", "Action payload is invalid.");
  }
  if (serialized.length > PAYLOAD_JSON_MAX) {
    throw new HttpsError("invalid-argument", "Action payload is too large.");
  }
  if (input.clientActionId != null &&
      !validIdempotencyKey(input.clientActionId)) {
    throw new HttpsError("invalid-argument", "clientActionId is invalid.");
  }
  if (input.playerId != null && !validString(input.playerId, 128)) {
    throw new HttpsError("invalid-argument", "playerId is invalid.");
  }
  return {
    actionType: input.actionType.trim(),
    payload,
    clientActionId: input.clientActionId ? input.clientActionId.trim() : null,
  };
}

function buildGameEvent({
  eventId, gameId, type, actorId, payload = {}, createdAt,
}) {
  return {
    eventId,
    gameId,
    type,
    actorId,
    payload,
    schemaVersion: EVENT_SCHEMA_VERSION,
    createdAt: createdAt || null,
  };
}

function toGameActivity(event, game) {
  if (!event || !game) return null;
  const payload = event.payload || {};
  return {
    domain: "game",
    gameId: game.id || event.gameId,
    gameType: game.type,
    groupId: game.groupId || null,
    eventType: event.type,
    actor: event.actorId,
    metadata: {
      ...payload,
      title: game.title || payload.title,
      winnerIds: (game.result && game.result.winnerIds) || payload.winnerIds,
      winner: payload.winner,
    },
    timestamp: event.createdAt || null,
  };
}

async function loadPermissions(transaction, db, groupId, uid) {
  if (!groupId) return { member: false, manageGames: false, role: null };
  const [member, group] = await Promise.all([
    transaction.get(memberRef(db, groupId, uid)),
    transaction.get(groupRef(db, groupId)),
  ]);
  if (!group.exists) {
    return { member: false, manageGames: false, role: null, missingGroup: true };
  }
  if (!member.exists) return { member: false, manageGames: false, role: null };
  const data = member.data() || {};
  const groupData = group.data() || {};
  const role = normalizeRole(data.rankV2 || data.role || "ronin");
  const roleSnap = await transaction.get(roleRef(db, groupId, role));
  const roleDoc = roleSnap.exists ? roleSnap.data() : { permissions: ROLE_PERMISSIONS[role] || [] };
  return {
    member: true,
    manageGames: hasPermission(data, roleDoc, "manageGames", groupData),
    role,
  };
}

function notifySafe(builder, payload) {
  if (!builder || typeof builder.build !== "function") return Promise.resolve();
  return builder.build(payload).catch(() => {});
}

async function listCollectionDocs(collectionRef, limit = RECIPIENT_CAP) {
  if (!collectionRef) return [];
  if (typeof collectionRef.limit === "function") {
    const snapshot = await collectionRef.limit(limit).get();
    return snapshot.docs;
  }
  const snapshot = await collectionRef.get();
  return snapshot.docs.slice(0, limit);
}

async function listGroupMemberIds(db, groupId) {
  if (!validString(groupId, 128)) return [];
  const docs = await listCollectionDocs(groupRef(db, groupId).collection("members"));
  return docs.map((doc) => doc.id).filter((id) => validString(id, 128));
}

async function listActiveParticipantIds(db, gameId) {
  if (!validString(gameId, GAME_ID_MAX)) return [];
  const docs = await listCollectionDocs(
    gameRef(db, gameId).collection("participants"),
  );
  return docs
    .filter((doc) => {
      const data = doc.data() || {};
      return data.status !== "left" && !data.leftAt;
    })
    .map((doc) => doc.id)
    .filter((id) => validString(id, 128));
}

function uniqueRecipientIds(ids) {
  return [...new Set((ids || []).filter((id) => validString(id, 128)))]
    .slice(0, RECIPIENT_CAP);
}

function writeEvent(transaction, db, FieldValue, {
  gameId, eventId, type, actorId, payload,
}) {
  const ref = eventId
    ? eventRef(db, gameId, eventId)
    : gameRef(db, gameId).collection("events").doc();
  transaction.create(ref, buildGameEvent({
    eventId: eventId || ref.id,
    gameId,
    type,
    actorId,
    payload,
    createdAt: FieldValue.serverTimestamp(),
  }));
}

function createGamesDomain({
  db, FieldValue, HttpsError, notificationBuilder, economy, achievements,
  clock, random, postChatCard, catalog,
}) {
  const nowOf = () => (clock && typeof clock.now === "function" ? clock.now() : new Date());
  const rng = typeof random === "function" ? random : Math.random;

  async function emitChatCard(event, game) {
    const activity = toGameActivity(event, game);
    if (!activity) return;
    try {
      if (typeof postChatCard === "function") {
        await postChatCard(activity);
        return;
      }
      await postFromActivity(db, FieldValue, activity);
    } catch (_) {
      // Chat cards must not roll back game mutations.
    }
  }

  async function notifyGame({ kind, gameId, groupId, actorId, title, type }) {
    if (!validString(gameId, GAME_ID_MAX)) return;
    let recipientIds;
    let notificationType;
    let destination;
    let id;
    let body;
    let pushWorthy;
    if (kind === "invite") {
      recipientIds = await listGroupMemberIds(db, groupId);
      recipientIds = uniqueRecipientIds(recipientIds.filter((uid) => uid !== actorId));
      notificationType = "game_invite";
      id = `game-invite-${gameId}`;
      destination = `/game/${gameId}`;
      body = title || "A new game is waiting.";
      pushWorthy = true;
    } else if (kind === "started") {
      recipientIds = uniqueRecipientIds(await listGroupMemberIds(db, groupId));
      notificationType = "game_started";
      id = `game-start-${gameId}`;
      destination = `/game/${gameId}`;
      body = title || "A game just started.";
      pushWorthy = true;
    } else {
      recipientIds = uniqueRecipientIds(await listActiveParticipantIds(db, gameId));
      notificationType = "game_completed";
      id = `game-completed-${gameId}`;
      destination = `/game/${gameId}`;
      body = title || "A game has finished.";
      pushWorthy = false;
    }
    if (recipientIds.length === 0) return;
    await notifySafe(notificationBuilder, {
      id,
      recipientIds,
      type: notificationType,
      actorId: actorId || null,
      targetId: gameId,
      action: kind,
      destination,
      metadata: { groupId: groupId || "", gameType: type || "" },
      title: kind === "invite" ? "Game invite" : (kind === "started" ? "Game started" : "Game completed"),
      body,
      pushWorthy,
    });
  }

  async function activePlayerIds(gameId) {
    return uniqueRecipientIds(await listActiveParticipantIds(db, gameId)).sort();
  }

  // Master Spec 12.1: rewards are server-side and idempotent — once, ever.
  //
  // The Economy ledger is itself idempotent: every grant is keyed by
  // `type_userId_referenceId`, so replaying a grant cannot credit twice. That
  // makes it safe to grant first and mark afterwards, and it is the only
  // ordering that cannot lose a reward: a provider or ledger failure leaves the
  // game unmarked, so a later completion pass still pays. Marking first would
  // burn the claim and silently forfeit the reward.
  async function alreadySettledRewards(gameId) {
    const snapshot = await gameRef(db, gameId).get();
    if (!snapshot.exists) return true;
    return (snapshot.data() || {}).rewardsDistributed === true;
  }

  async function markRewardsSettled(gameId) {
    await db.runTransaction(async (transaction) => {
      const ref = gameRef(db, gameId);
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) return;
      if ((snapshot.data() || {}).rewardsDistributed === true) return;
      transaction.update(ref, {
        rewardsDistributed: true,
        rewardsDistributedAt: FieldValue.serverTimestamp(),
      });
    });
  }

  async function afterComplete(gameId, game, result) {
    if (!game) return;
    if (await alreadySettledRewards(gameId)) return;
    await notifyGame({
      kind: "completed",
      gameId,
      groupId: game.groupId,
      actorId: game.creatorId,
      title: game.title,
      type: game.type,
    });
    const winnerIds = Array.isArray(result && result.winnerIds)
      ? result.winnerIds
      : (Array.isArray(game.result && game.result.winnerIds) ? game.result.winnerIds : []);
    const participants = await activePlayerIds(gameId);
    if (economy && typeof economy.grantDomainRewards === "function") {
      const winnerSet = new Set(winnerIds);
      const participantSet = new Set(participants);
      const losers = participants.filter((id) => !winnerSet.has(id));
      const difficulty = game.configuration?.difficulty || "normal";
      const winType = [
        "easy",
        "normal",
        "hard",
      ].includes(difficulty)
        ? `earn_game_win_${difficulty}`
        : "earn_game_win_normal";
      const rewardMetadata = {
        gameId,
        gameType: game.type || "",
        difficulty,
      };
      if (winnerIds.length === 0) {
        await economy.grantDomainRewards([...participantSet], {
          type: "earn_game_draw",
          referenceId: gameId,
          source: "game",
          metadata: rewardMetadata,
        });
      } else {
        await economy.grantDomainRewards(winnerIds, {
          type: winType,
          referenceId: gameId,
          source: "game",
          metadata: rewardMetadata,
        });
        if (losers.length > 0) {
          await economy.grantDomainRewards(losers, {
            type: "earn_game_loss",
            referenceId: gameId,
            source: "game",
            metadata: rewardMetadata,
          });
        }
      }
    }
    if (achievements && typeof achievements.evaluate === "function") {
      if (winnerIds.length > 0) {
        await achievements.evaluate({
          type: "game_won",
          userIds: winnerIds,
          source: "game",
          metadata: { gameId, gameType: game.type || "" },
        });
      }
      await achievements.evaluate({
        type: "game_completed",
        userIds: participants.length ? participants : winnerIds,
        source: "game",
        metadata: { gameId, winnerIds },
      });
    }
    // Marked only after every grant succeeded, so a failure above leaves the
    // reward owed instead of forfeited.
    await markRewardsSettled(gameId);
    await emitChatCard(
      buildGameEvent({
        eventId: `${gameId}_completed`,
        gameId,
        type: "game_completed",
        actorId: game.creatorId,
        payload: { winnerIds },
      }),
      {
        ...game,
        id: gameId,
        result: { ...(game.result || {}), winnerIds },
      },
    );
  }

  async function resolveSubmission(ctx, payload) {
    const id = animeIdFromPayload(payload);
    if (id) return resolveAnime(ctx, id);
    return resolveAnimeByText(ctx, animeTextFromPayload(payload));
  }

  function needsAnimePool(type) {
    return type === "animeChain" || type === "emojiAnimeGuess";
  }

  async function animePoolFor(type) {
    if (!needsAnimePool(type)) return undefined;
    try {
      return await loadAnimePool({ catalog }, 24);
    } catch (_) {
      // helpers falls back to the offline snapshot when the pool is short.
      return undefined;
    }
  }

  async function initializeEngine(gameId) {
    const playerIds = await activePlayerIds(gameId);
    const snapshot = await gameRef(db, gameId).get();
    if (!snapshot.exists) return;
    const seedPool = await animePoolFor((snapshot.data() || {}).type);
    await db.runTransaction(async (transaction) => {
      const ref = gameRef(db, gameId);
      const currentSnap = await transaction.get(ref);
      if (!currentSnap.exists) return;
      const current = currentSnap.data() || {};
      if (current.status !== "IN_PROGRESS") return;
      if (current.publicState && current.publicState.engine) return;
      const engine = engineFor(current.type);
      if (!engine || typeof engine.initialize !== "function") return;
      engine.initialize({
        transaction,
        db,
        gameRef: ref,
        FieldValue,
        game: current,
        gameId,
        playerIds,
        random: rng,
        now: nowOf(),
        animePool: seedPool,
      });
    });
  }

  // Catalog lookups happen here, before any transaction opens: a Firestore
  // transaction must never wait on an external provider.
  async function resolveActionCatalog(game, action) {
    const type = game && game.type;
    const payload = (action && action.payload) || {};
    const actionType = action && action.actionType;
    if (type === "guessCharacter" &&
        (actionType === "select" || actionType === "guess")) {
      return {
        resolvedCharacter: await resolveCharacter({ catalog },
          characterIdFromPayload(payload)),
      };
    }
    if (type === "emojiAnimeGuess") {
      const submitted = await resolveSubmission({ catalog }, payload);
      return { resolvedAnime: submitted };
    }
    if (type === "animeChain") {
      const submitted = await resolveSubmission({ catalog }, payload);
      const chain = (game.publicState && game.publicState.chain) || [];
      const last = chain[chain.length - 1];
      const previous = last
        ? await resolveAnime({ catalog }, last.animeId)
        : null;
      let chainValid = false;
      if (previous && submitted && catalog &&
          typeof catalog.validateChainSubmission === "function") {
        chainValid = catalog.validateChainSubmission(previous, submitted).ok === true;
      }
      return { resolvedAnime: submitted, resolvedPreviousAnime: previous, chainValid };
    }
    return {};
  }

  async function resolveExpiredGame(gameId) {
    const playerIds = await activePlayerIds(gameId);
    const snapshot = await gameRef(db, gameId).get();
    const timeoutPool = await animePoolFor((snapshot.data() || {}).type);
    let outcome = { completed: false, result: null, game: null };
    await db.runTransaction(async (transaction) => {
      const ref = gameRef(db, gameId);
      const [snapshot, secretSnap] = await Promise.all([
        transaction.get(ref),
        transaction.get(secretRef(ref)),
      ]);
      if (!snapshot.exists) return;
      const current = snapshot.data() || {};
      if (current.status !== "IN_PROGRESS") return;
      if (!isExpired(current.deadlineAt, nowOf())) return;
      const engine = engineFor(current.type);
      if (!engine || typeof engine.onTimeout !== "function") return;
      const result = engine.onTimeout({
        transaction,
        db,
        gameRef: ref,
        FieldValue,
        HttpsError,
        game: current,
        gameId,
        playerIds,
        random: rng,
        now: nowOf(),
        secretSnap,
        animePool: timeoutPool,
      }) || { completed: false };
      outcome = {
        completed: result.completed === true,
        result: result.result || current.result,
        game: current,
      };
    });
    if (outcome.completed) {
      await afterComplete(gameId, outcome.game, outcome.result);
    }
    return outcome;
  }

  async function createGame(request) {
    const uid = requireAuth(request, HttpsError);
    const input = request.data || {};
    const spec = GAME_TYPE_REGISTRY[input.type];
    if (!spec || !GAME_TYPES.includes(input.type)) {
      throw new HttpsError("invalid-argument", "Unknown game type.");
    }
    if (!spec.implemented || spec.genericCreate === false) {
      throw new HttpsError(
        "failed-precondition",
        "This game is not available through createGame.",
      );
    }
    if (!validString(input.title, TITLE_MAX)) {
      throw new HttpsError("invalid-argument", "A valid title is required.");
    }
    if (typeof input.description === "string" && input.description.length > DESCRIPTION_MAX) {
      throw new HttpsError("invalid-argument", "Description is too long.");
    }
    if (!validString(input.groupId, 128)) {
      throw new HttpsError("invalid-argument", "groupId is required.");
    }
    if (input.creationSource !== "group_chat") {
      throw new HttpsError(
        "failed-precondition",
        "Games can only be created from a group chat.",
      );
    }
    const configuration = normalizeConfiguration(input.configuration, spec);
    const asDraft = input.asDraft === true;
    const status = asDraft ? "CREATED" : "WAITING";
    const ref = db.collection("games").doc();
    const title = input.title.trim();
    const nowDate = nowOf();
    const dayKey = dayKeyOf(nowDate);
    const limitRef = creationLimitRef(db, uid, dayKey);
    if (input.requestId != null && !validIdempotencyKey(input.requestId)) {
      throw new HttpsError("invalid-argument", "requestId is invalid.");
    }
    const requestKey = input.requestId == null ? null : input.requestId.trim();
    const requestRef = requestKey
      ? db.collection("game_request_idempotency").doc(`${uid}_${requestKey}`)
      : null;
    const requestFingerprint = JSON.stringify({
      type: input.type,
      title,
      description: typeof input.description === "string" ? input.description.trim() : "",
      groupId: input.groupId.trim(),
      asDraft,
      configuration,
    });
    let replay = null;
    await db.runTransaction(async (transaction) => {
      if (requestRef) {
        const priorRequest = await transaction.get(requestRef);
        if (priorRequest.exists) {
          const prior = priorRequest.data() || {};
          if (prior.requestFingerprint && prior.requestFingerprint !== requestFingerprint) {
            throw new HttpsError(
              "failed-precondition",
              "requestId was already used for a different game creation request.",
            );
          }
          replay = prior;
          return;
        }
      }
      const access = await loadPermissions(transaction, db, input.groupId.trim(), uid);
      if (access.missingGroup) throw new HttpsError("not-found", "Group not found.");
      if (!access.member) {
        throw new HttpsError("permission-denied", "Join the group to create a game.");
      }
      const [user, limitSnapshot] = await Promise.all([
        transaction.get(db.collection("users").doc(uid)),
        transaction.get(limitRef),
      ]);
      const createdCount = limitSnapshot.exists
        ? Number(limitSnapshot.data()?.createdCount || 0)
        : 0;
      if (createdCount >= DAILY_CREATION_LIMIT) {
        throw new HttpsError(
          "resource-exhausted",
          "You can create at most two games per day.",
        );
      }
      const now = FieldValue.serverTimestamp();
      const waitingDeadlineAt = status === "WAITING"
        ? new Date(
          nowDate.getTime() + WAITING_ROOM_TIMEOUT_SECONDS * 1000,
        )
        : null;
      if (limitSnapshot.exists) {
        transaction.update(limitRef, {
          createdCount: createdCount + 1,
          dayKey,
          updatedAt: now,
        });
      } else {
        transaction.create(limitRef, {
          userId: uid,
          dayKey,
          createdCount: 1,
          updatedAt: now,
        });
      }
      if (requestRef) {
        transaction.create(requestRef, {
          userId: uid,
          requestId: requestKey,
          requestFingerprint,
          gameId: ref.id,
          status,
          createdAt: now,
        });
      }
      const created = {
        schemaVersion: 2,
        type: input.type,
        title,
        description: typeof input.description === "string" ? input.description.trim() : "",
        version: spec.version,
        status,
        creatorId: uid,
        groupId: input.groupId.trim(),
        creationSource: "group_chat",
        configuration,
        participantsCount: asDraft ? 0 : 1,
        playerOrder: asDraft ? [] : [uid],
        joinLocked: false,
        result: null,
        currentRoundNumber: null,
        publicState: null,
        currentPhase: status,
        stateVersion: 0,
        deadlineAt: null,
        waitingDeadlineAt,
        createdAt: now,
        updatedAt: now,
        startedAt: null,
        endedAt: null,
        searchName: searchNameOf(title),
      };
      transaction.create(ref, created);
      if (!asDraft) {
        transaction.create(participantRef(db, ref.id, uid), {
          gameId: ref.id,
          userId: uid,
          displayName: displayNameOf(user.exists ? user.data() : {}, uid),
          status: "active",
          joinedAt: now,
          leftAt: null,
          metadata: {},
        });
      }
      writeEvent(transaction, db, FieldValue, {
        gameId: ref.id,
        eventId: `${ref.id}_created`,
        type: "game_created",
        actorId: uid,
        payload: {
          status,
          type: input.type,
          currentPlayers: asDraft ? 0 : 1,
          requiredPlayers: configuration.minPlayers,
          maxPlayers: configuration.maxPlayers,
        },
      });
    });
    if (replay && replay.gameId) return { gameId: replay.gameId, status: replay.status };
    if (!asDraft) {
      await notifyGame({
        kind: "invite",
        gameId: ref.id,
        groupId: input.groupId.trim(),
        actorId: uid,
        title,
        type: input.type,
      });
      await emitChatCard(
        buildGameEvent({
          eventId: `${ref.id}_created`,
          gameId: ref.id,
          type: "game_created",
          actorId: uid,
          payload: {
            status,
            type: input.type,
            currentPlayers: asDraft ? 0 : 1,
            requiredPlayers: configuration.minPlayers,
            maxPlayers: configuration.maxPlayers,
          },
        }),
        {
          id: ref.id,
          type: input.type,
          groupId: input.groupId.trim(),
          title,
        },
      );
    }
    return { gameId: ref.id, status };
  }

  async function initializeGame(request) {
    const uid = requireAuth(request, HttpsError);
    const gameId = request.data && request.data.gameId;
    if (!validString(gameId, GAME_ID_MAX)) {
      throw new HttpsError("invalid-argument", "gameId is required.");
    }
    const ref = gameRef(db, gameId.trim());
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Game not found.");
      const current = snapshot.data() || {};
      if (current.status === "WAITING") return;
      const access = await loadPermissions(transaction, db, current.groupId, uid);
      if (current.creatorId !== uid && !access.manageGames) {
        throw new HttpsError("permission-denied", "You cannot initialize this game.");
      }
      assertTransition(current.status, "WAITING", HttpsError);
      const user = await transaction.get(db.collection("users").doc(uid));
      const person = await transaction.get(participantRef(db, ref.id, uid));
      const now = FieldValue.serverTimestamp();
      transaction.update(ref, {
        status: "WAITING",
        updatedAt: now,
        stateVersion: (Number(current.stateVersion) || 0) + 1,
        participantsCount: person.exists && !person.data().leftAt
          ? current.participantsCount
          : (current.participantsCount || 0) + 1,
      });
      if (!person.exists || person.data().leftAt) {
        transaction.set(participantRef(db, ref.id, uid), {
          gameId: ref.id,
          userId: uid,
          displayName: displayNameOf(user.exists ? user.data() : {}, uid),
          status: "active",
          joinedAt: now,
          leftAt: null,
          metadata: {},
        });
      }
      writeEvent(transaction, db, FieldValue, {
        gameId: ref.id,
        eventId: `${ref.id}_initialized`,
        type: "game_initialized",
        actorId: uid,
        payload: { from: current.status, to: "WAITING" },
      });
    });
    return { ok: true };
  }

  async function joinGame(request) {
    const uid = requireAuth(request, HttpsError);
    const gameId = request.data && request.data.gameId;
    if (!validString(gameId, GAME_ID_MAX)) {
      throw new HttpsError("invalid-argument", "gameId is required.");
    }
    const ref = gameRef(db, gameId.trim());
    const person = participantRef(db, gameId.trim(), uid);
    let expiredGame = null;
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing, user] = await Promise.all([
        transaction.get(ref),
        transaction.get(person),
        transaction.get(db.collection("users").doc(uid)),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Game not found.");
      const current = snapshot.data() || {};
      if (
        current.status === "WAITING" &&
        isExpired(current.waitingDeadlineAt, nowOf())
      ) {
        // Firestore transactions require every read to finish before the first
        // write. Load and conditionally clear the group pointer before updating
        // the game; otherwise an expired join can fail with read-after-write.
        await clearWaitingAnnouncement(transaction, { ...current, id: ref.id },
          "waiting_timeout");
        const now = FieldValue.serverTimestamp();
        transaction.update(ref, {
          status: "CANCELLED",
          currentPhase: "CANCELLED",
          joinLocked: true,
          waitingDeadlineAt: null,
          endedAt: now,
          updatedAt: now,
          stateVersion: (Number(current.stateVersion) || 0) + 1,
          result: {
            kind: current.type,
            winnerIds: [],
            scores: {},
            summary: { reason: "waiting_timeout" },
          },
        });
        writeEvent(transaction, db, FieldValue, {
          gameId: ref.id,
          eventId: `${ref.id}_cancelled`,
          type: "game_cancelled",
          actorId: current.creatorId,
          payload: { reason: "waiting_timeout" },
        });
        expiredGame = { ...current, id: ref.id };
        return;
      }
      const access = await loadPermissions(transaction, db, current.groupId, uid);
      if (!access.member) {
        throw new HttpsError("permission-denied", "Join the group to participate.");
      }
      if (current.joinLocked || current.status === "IN_PROGRESS" || current.status === "STARTING") {
        throw new HttpsError("failed-precondition", "This game has already started.");
      }
      if (current.status !== "WAITING") {
        throw new HttpsError("failed-precondition", "This game is not open to join.");
      }
      if (existing.exists && existing.data().status !== "left" && !existing.data().leftAt) {
        return;
      }
      const maxPlayers = (current.configuration && current.configuration.maxPlayers) || 16;
      // A player who previously left must obey the same capacity check as a
      // first-time join. Re-entry must not create duplicate turn-order entries.
      if ((current.participantsCount || 0) >= maxPlayers) {
        throw new HttpsError("failed-precondition", "This game is full.");
      }
      const now = FieldValue.serverTimestamp();
      transaction.set(person, {
        gameId: ref.id,
        userId: uid,
        displayName: displayNameOf(user.exists ? user.data() : {}, uid),
        status: "active",
        joinedAt: now,
        leftAt: null,
        metadata: {},
      });
      transaction.update(ref, {
        participantsCount: FieldValue.increment(1),
        playerOrder: [...new Set([...(current.playerOrder || []), uid])],
        stateVersion: (Number(current.stateVersion) || 0) + 1,
        updatedAt: now,
      });
      writeEvent(transaction, db, FieldValue, {
        gameId: ref.id,
        type: "player_joined",
        actorId: uid,
        payload: {},
      });
    });
    if (expiredGame) {
      await emitChatCard(
        buildGameEvent({
          eventId: `${expiredGame.id}_cancelled`,
          gameId: expiredGame.id,
          type: "game_cancelled",
          actorId: expiredGame.creatorId,
          payload: { reason: "waiting_timeout" },
        }),
        expiredGame,
      );
      throw new HttpsError(
        "deadline-exceeded",
        "This waiting room has expired.",
      );
    }
    return { ok: true };
  }

  async function leaveGame(request) {
    const uid = requireAuth(request, HttpsError);
    const gameId = request.data && request.data.gameId;
    if (!validString(gameId, GAME_ID_MAX)) {
      throw new HttpsError("invalid-argument", "gameId is required.");
    }
    const ref = gameRef(db, gameId.trim());
    const person = participantRef(db, gameId.trim(), uid);
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing] = await Promise.all([
        transaction.get(ref),
        transaction.get(person),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Game not found.");
      const current = snapshot.data() || {};
      if (TERMINAL.has(current.status)) {
        throw new HttpsError("failed-precondition", "This game is already finished.");
      }
      if (current.status === "STARTING" || current.status === "IN_PROGRESS") {
        throw new HttpsError("failed-precondition", "Players are frozen after the game starts; resign explicitly.");
      }
      if (!existing.exists) {
        throw new HttpsError("permission-denied", "You are not a participant in this game.");
      }
      if (existing.data().status === "left" || existing.data().leftAt) return;
      const now = FieldValue.serverTimestamp();
      transaction.update(person, {
        status: "left",
        leftAt: now,
      });
      transaction.update(ref, {
        participantsCount: FieldValue.increment(-1),
        stateVersion: (Number(current.stateVersion) || 0) + 1,
        updatedAt: now,
      });
      writeEvent(transaction, db, FieldValue, {
        gameId: ref.id,
        type: "player_left",
        actorId: uid,
        payload: {},
      });
    });
    return { ok: true };
  }

  async function mutateStatus(request, {
    target, eventType, extra, fromStatuses, oneShotEvent = true, after,
  }) {
    const uid = requireAuth(request, HttpsError);
    const gameId = request.data && request.data.gameId;
    if (!validString(gameId, GAME_ID_MAX)) {
      throw new HttpsError("invalid-argument", "gameId is required.");
    }
    const ref = gameRef(db, gameId.trim());
    let skipped = false;
    let snapshotData;
    let afterResult;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Game not found.");
      const current = snapshot.data() || {};
      snapshotData = current;
      if (current.status === target) {
        skipped = true;
        return;
      }
      // startGame is deliberately idempotent across the two internal
      // transitions (WAITING -> STARTING -> IN_PROGRESS). A retried request
      // may observe the final state after the first transaction committed.
      if (target === "STARTING" && current.status === "IN_PROGRESS") {
        skipped = true;
        return;
      }
      const access = await loadPermissions(transaction, db, current.groupId, uid);
      if (current.creatorId !== uid && !access.manageGames) {
        throw new HttpsError("permission-denied", "You cannot change this game.");
      }
      if (fromStatuses && !fromStatuses.includes(current.status)) {
        assertTransition(current.status, target, HttpsError);
        throw new HttpsError(
          "failed-precondition",
          `Cannot move a game from ${current.status} to ${target}.`,
        );
      }
      assertTransition(current.status, target, HttpsError);
      if ((target === "STARTING" || target === "IN_PROGRESS") && current.status === "WAITING") {
        const minPlayers = (current.configuration && current.configuration.minPlayers) || 1;
        const maxPlayers = (current.configuration && current.configuration.maxPlayers) || 16;
        if ((current.participantsCount || 0) < minPlayers) {
          throw new HttpsError("failed-precondition", "Not enough players to start.");
        }
        if ((current.participantsCount || 0) > maxPlayers) {
          throw new HttpsError("failed-precondition", "Too many players for this game.");
        }
      }
      if (target === "CANCELLED") {
        // Clear a matching group-level active-game pointer before any writes.
        // The helper is a no-op for groups that do not maintain this pointer.
        await clearWaitingAnnouncement(transaction, { ...current, id: ref.id }, "cancelled");
      }
      const now = FieldValue.serverTimestamp();
      const update = {
        status: target,
        currentPhase: target,
        stateVersion: (current.stateVersion || 0) + 1,
        updatedAt: now,
        ...(typeof extra === "function" ? extra(current, now) : {}),
      };
      transaction.update(ref, update);
      writeEvent(transaction, db, FieldValue, {
        gameId: ref.id,
        eventId: oneShotEvent ? `${ref.id}_${eventType}` : undefined,
        type: eventType,
        actorId: uid,
        payload: { from: current.status, to: target },
      });
      if (typeof after === "function") {
        afterResult = await after(transaction, {
          ref, current: { ...current, ...update }, uid, now, target,
        });
      }
    });
    return { ok: true, skipped, game: snapshotData, afterResult };
  }

  async function startGame(request) {
    const uid = requireAuth(request, HttpsError);
    const gameId = request.data && request.data.gameId;
    if (!validString(gameId, GAME_ID_MAX)) {
      throw new HttpsError("invalid-argument", "gameId is required.");
    }
    const normalizedGameId = gameId.trim();
    const result = await mutateStatus(request, {
      target: "STARTING",
      eventType: "game_started",
      fromStatuses: ["WAITING"],
      extra: (current, now) => ({
        startedAt: current.startedAt || now,
      }),
    });

    // STARTING is a durable intermediate state. If the process died after
    // WAITING -> STARTING but before promotion, a retry must finish the
    // transition rather than treating STARTING as a completed start request.
    // Re-check authority inside the promotion transaction: mutateStatus treats
    // an already-STARTING request as idempotent before its permission branch.
    let promoted = false;
    let gameForNotification = result.game;
    if (result.game && ["WAITING", "STARTING"].includes(result.game.status)) {
      await db.runTransaction(async (transaction) => {
        const ref = gameRef(db, normalizedGameId);
        const snap = await transaction.get(ref);
        if (!snap.exists) throw new HttpsError("not-found", "Game not found.");
        const current = snap.data() || {};
        if (current.status !== "STARTING") return;
        const access = await loadPermissions(transaction, db, current.groupId, uid);
        if (current.creatorId !== uid && !access.manageGames) {
          throw new HttpsError("permission-denied", "You cannot start this game.");
        }
        transaction.update(ref, {
          status: "IN_PROGRESS",
          currentPhase: "IN_PROGRESS",
          joinLocked: true,
          playerOrder: Array.isArray(current.playerOrder)
            ? [...current.playerOrder] : [],
          stateVersion: (Number(current.stateVersion) || 0) + 1,
          updatedAt: FieldValue.serverTimestamp(),
        });
        promoted = true;
        gameForNotification = current;
      });
    }
    if (promoted && gameForNotification) {
      await notifyGame({
        kind: "started",
        gameId: normalizedGameId,
        groupId: gameForNotification.groupId,
        actorId: uid,
        title: gameForNotification.title,
        type: gameForNotification.type,
      });
    }
    await initializeEngine(normalizedGameId);
    return { ok: true, promoted };
  }

  async function pauseGame(request) {
    throw new HttpsError("failed-precondition", "Games cannot be paused.");
  }

  async function resumeGame(request) {
    throw new HttpsError("failed-precondition", "Games cannot be resumed.");
  }

  async function endGame(request) {
    // Completion is exclusively a server/engine operation. In particular, an
    // administrator must not be able to manufacture a result or a reward.
    throw new HttpsError(
      "failed-precondition",
      "Games can only be completed by their engine.",
    );
  }

  async function cancelGame(request) {
    const result = await mutateStatus(request, {
      target: "CANCELLED",
      eventType: "game_cancelled",
      fromStatuses: ["CREATED", "WAITING", "STARTING", "IN_PROGRESS"],
      extra: (current, now) => ({
        endedAt: now,
        currentPhase: "CANCELLED",
        joinLocked: true,
        deadlineAt: null,
        waitingDeadlineAt: null,
        stateVersion: (Number(current.stateVersion) || 0) + 1,
      }),
    });
    if (result.skipped) {
      if (result.game && TERMINAL.has(result.game.status)) {
        throw new HttpsError("failed-precondition", "This game is already finished.");
      }
      return { ok: true, skipped: true };
    }
    const cancelledGameId = request.data.gameId.trim();
    if (result.game && result.game.status !== "CREATED") {
      await emitChatCard(
        buildGameEvent({
          eventId: `${cancelledGameId}_cancelled`,
          gameId: cancelledGameId,
          type: "game_cancelled",
          actorId: request.auth.uid,
          payload: { reason: "cancelled" },
        }),
        { ...result.game, id: cancelledGameId },
      );
    }
    return { ok: true };
  }

  async function submitGameAction(request) {
    const uid = requireAuth(request, HttpsError);
    const input = request.data || {};
    if (!validString(input.gameId, GAME_ID_MAX)) {
      throw new HttpsError("invalid-argument", "gameId is required.");
    }
    if (input.playerId && input.playerId.trim() !== uid) {
      throw new HttpsError("permission-denied", "You cannot submit an action as another player.");
    }
    const action = validateActionShape(input, HttpsError);
    const gameId = input.gameId.trim();
    const ref = gameRef(db, gameId);
    const person = participantRef(db, gameId, uid);
    const actionId = action.clientActionId || db.collection("_").doc().id;
    // Scope client keys to the authenticated actor so two players cannot
    // collide on the same game-level receipt ID.
    const actionDocumentId = action.clientActionId
      ? `${uid}_${action.clientActionId}`
      : actionId;
    const stored = actionRef(db, gameId, actionDocumentId);
    const refSecret = secretRef(ref);
    let completed = null;
    let completedGame = null;
    let replay = false;
    let priorResult = null;
    // Resolve the submitted catalog entity once, before the transaction, so the
    // engine receives a validated real ID and no provider call happens under
    // transaction locks.
    // The catalog is only worth resolving for a caller who may actually play.
    // Anything else is rejected by the authoritative checks inside the
    // transaction below, so a non-participant or a finished game never turns
    // into provider traffic or a misleading `catalog_unavailable` error.
    const [preRead, prePerson, preStored] = await Promise.all([
      ref.get(),
      person.get(),
      stored.get(),
    ]);
    const preGame = preRead.exists ? preRead.data() || {} : {};
    const preParticipant = prePerson.exists ? prePerson.data() || {} : null;
    const mayAct = preRead.exists
      && !preStored.exists
      && preGame.status === "IN_PROGRESS"
      && preParticipant
      && preParticipant.status !== "left"
      && !preParticipant.leftAt
      && action.actionType !== "resign";
    // Rounds that advance on an action need the next title, so the pool is
    // resolved here too — never inside the transaction.
    const actionPool = mayAct ? await animePoolFor(preGame.type) : [];
    const catalogContext = mayAct
      ? { ...(await resolveActionCatalog(preGame, action)), animePool: actionPool }
      : {};
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing, prior, secretSnap] = await Promise.all([
        transaction.get(ref),
        transaction.get(person),
        transaction.get(stored),
        transaction.get(refSecret),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Game not found.");
      const current = snapshot.data() || {};
      const access = await loadPermissions(transaction, db, current.groupId, uid);
      if (!access.member) {
        throw new HttpsError("permission-denied", "Join the group to participate.");
      }
      // Idempotency is checked before terminal-state validation: a retried
      // client request must receive the prior action result even if that
      // action completed the game.
      if (prior.exists) {
        replay = true;
        priorResult = (prior.data() || {}).result || null;
        return;
      }
      if (current.status === "COMPLETED" || current.status === "CANCELLED") {
        throw new HttpsError("failed-precondition", "This game is already finished.");
      }
      if (current.status !== "IN_PROGRESS") {
        throw new HttpsError("failed-precondition", "Actions can only be submitted while the game is active.");
      }
      if (!existing.exists || existing.data().status === "left" || existing.data().leftAt) {
        throw new HttpsError("permission-denied", "You are not a participant in this game.");
      }
      // Enforce optimistic concurrency for every action, including resign,
      // before the action receipt or any game/history document is written.
      rejectStale(action.payload, current, HttpsError);
      const now = FieldValue.serverTimestamp();
      transaction.create(stored, {
        actionId,
        gameId,
        playerId: uid,
        actionType: action.actionType,
        payload: action.payload,
        clientActionId: action.clientActionId,
        schemaVersion: EVENT_SCHEMA_VERSION,
        createdAt: now,
      });
      writeEvent(transaction, db, FieldValue, {
        gameId,
        type: "action_submitted",
        actorId: uid,
        payload: { actionType: action.actionType, actionId },
      });
      if (action.actionType === "resign") {
        const scores = (current.publicState && current.publicState.scores) || {};
        const winnerIds = Object.keys(scores).filter((id) => id !== uid);
        const result = {
          kind: current.type,
          winnerIds,
          scores,
          summary: { reason: "resign", resignedPlayerId: uid },
        };
        transaction.update(ref, {
          status: "COMPLETED",
          currentPhase: "game_over",
          joinLocked: true,
          result,
          endedAt: nowOf(),
          deadlineAt: null,
          stateVersion: (Number(current.stateVersion) || 0) + 1,
          updatedAt: now,
        });
        transaction.set(db.collection("game_history").doc(gameId), {
          gameId,
          type: current.type,
          groupId: current.groupId,
          participants: Object.keys(scores),
          result,
          endedAt: nowOf(),
          createdAt: now,
        });
        transaction.update(stored, { result });
        completed = result;
        completedGame = current;
      } else {
        const engine = engineFor(current.type);
        if (!engine || typeof engine.applyAction !== "function") {
          throw new HttpsError("failed-precondition", "This game engine is unavailable.");
        }
        const outcome = engine.applyAction({
          transaction,
          db,
          gameRef: ref,
          FieldValue,
          HttpsError,
          game: current,
          gameId,
          uid,
          action,
          now: nowOf(),
          secretSnap,
          random: rng,
          ...catalogContext,
        }) || {};
        if (outcome.completed) {
          completed = outcome.result;
          completedGame = current;
        }
        transaction.update(stored, { result: outcome.result || null });
      }
    });
    if (completed && completedGame) {
      await afterComplete(gameId, completedGame, completed);
    }
    return { ok: true, actionId, replay, result: replay ? priorResult : (completed || null) };
  }

  // Real catalog lookups for the pickers. Master Spec 12.2/12.4 require a real
  // Character/Anime ID, so the client searches the same canonical repository
  // the server validates against instead of shipping its own list.
  async function searchAnimeCatalog(request) {
    requireAuth(request, HttpsError);
    const input = request.data || {};
    const query = typeof input.query === "string" ? input.query.trim() : "";
    const limit = Math.min(25, Math.max(1, Number(input.limit) || 12));
    if (!catalog) {
      throw new HttpsError(
        "unavailable",
        "The anime catalog is temporarily unavailable.",
      );
    }
    const items = await catalog.searchAnime(query, { limit });
    return { items: items.map(catalog.animeToPublicSearchItem).filter(Boolean) };
  }

  async function searchCharacterCatalog(request) {
    requireAuth(request, HttpsError);
    const input = request.data || {};
    const query = typeof input.query === "string" ? input.query.trim() : "";
    const animeId = typeof input.animeId === "string" && input.animeId.trim()
      ? input.animeId.trim()
      : null;
    const limit = Math.min(25, Math.max(1, Number(input.limit) || 20));
    if (!catalog) {
      throw new HttpsError(
        "unavailable",
        "The character catalog is temporarily unavailable.",
      );
    }
    if (!query && !animeId) return { items: [] };
    const items = await catalog.searchCharacters(query, { limit, animeId });
    return { items: items.map(catalog.characterToPublicItem).filter(Boolean) };
  }

  // Master Spec 12.1: a waiting room that times out must leave nothing behind.
  // The active announcement in the group chat and the group pointer are part
  // of the same cleanup, otherwise the lobby becomes an orphan.
  async function clearWaitingAnnouncement(transaction, game, reason) {
    if (!game || typeof game.groupId !== "string" || !game.groupId) return;
    const group = groupRef(db, game.groupId);
    const snapshot = await transaction.get(group);
    if (!snapshot.exists) return;
    const data = snapshot.data() || {};
    if (data.activeGameId !== game.id) return;
    transaction.update(group, {
      activeGameId: FieldValue.delete(),
      gameStatus: FieldValue.delete(),
      hasRunningGame: false,
      updatedAt: FieldValue.serverTimestamp(),
    });
  }

  async function cancelExpiredWaitingGame(gameId, reason) {
    let cancelled = null;
    await db.runTransaction(async (transaction) => {
      const ref = gameRef(db, gameId);
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) return;
      const current = snapshot.data() || {};
      if (current.status !== "WAITING") return;
      // clearWaitingAnnouncement reads the group document, so it must run
      // before this transaction's first write (Firestore read-before-write).
      await clearWaitingAnnouncement(transaction, { ...current, id: gameId }, reason);
      const now = FieldValue.serverTimestamp();
      transaction.update(ref, {
        status: "CANCELLED",
        currentPhase: "CANCELLED",
        joinLocked: true,
        waitingDeadlineAt: null,
        endedAt: now,
        updatedAt: now,
        stateVersion: (Number(current.stateVersion) || 0) + 1,
        cancellationReason: reason,
        // No rewards: a cancelled waiting room was never played.
        result: {
          kind: current.type,
          winnerIds: [],
          scores: {},
          summary: { reason },
        },
      });
      writeEvent(transaction, db, FieldValue, {
        gameId,
        eventId: `${gameId}_cancelled`,
        type: "game_cancelled",
        actorId: current.creatorId || null,
        payload: { reason },
      });
      cancelled = { ...current, id: gameId };
    });
    if (cancelled) {
      await emitChatCard(
        buildGameEvent({
          eventId: `${cancelled.id}_cancelled`,
          gameId: cancelled.id,
          type: "game_cancelled",
          actorId: cancelled.creatorId || null,
          payload: { reason },
        }),
        cancelled,
      );
    }
    return cancelled;
  }

  async function processExpiredGames() {
    const now = nowOf();
    const waitingSnapshot = await db.collection("games")
      .where("status", "==", "WAITING")
      .where("waitingDeadlineAt", "<=", now)
      .orderBy("waitingDeadlineAt", "asc")
      .limit(50)
      .get();
    let cancelled = 0;
    for (const doc of (waitingSnapshot.docs || [])) {
      const cancelledGame = await cancelExpiredWaitingGame(doc.id, "waiting_timeout");
      if (cancelledGame) cancelled += 1;
    }
    const progressSnapshot = await db.collection("games")
      .where("status", "==", "IN_PROGRESS")
      .where("deadlineAt", "<=", now)
      .orderBy("deadlineAt", "asc")
      .limit(50)
      .get();
    const docs = progressSnapshot.docs || [];
    for (const doc of docs) {
      await resolveExpiredGame(doc.id);
    }
    return {
      ok: true,
      scanned: docs.length + (waitingSnapshot.docs || []).length,
      expired: docs.length + (waitingSnapshot.docs || []).length,
      cancelled,
      limit: 50,
    };
  }

  return {
    createGame,
    initializeGame,
    joinGame,
    leaveGame,
    startGame,
    pauseGame,
    resumeGame,
    submitGameAction,
    endGame,
    cancelGame,
    searchAnimeCatalog,
    searchCharacterCatalog,
    processExpiredGames,
  };
}

module.exports = {
  GAME_TYPES,
  GAME_TYPE_REGISTRY,
  STATUSES,
  TRANSITIONS,
  EVENT_SCHEMA_VERSION,
  assertTransition,
  canTransition,
  createGamesDomain,
  buildGameEvent,
  toGameActivity,
  validateActionShape,
  normalizeConfiguration,
};