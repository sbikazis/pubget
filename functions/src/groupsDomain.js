"use strict";

const {
  ROLES,
  ROLE_POSITIONS,
  ROLE_PERMISSIONS,
  SEAT_CONFIG,
  normalizeRole,
  roleDefinition,
  isApexOwner,
  hasPermission,
  canAssignRole,
  computeAutoSeatAssignments,
  manualSeatsRemaining,
  manualSeatFullMessage,
  assignmentCeiling,
} = require("./pubgetRanks");

const GROUP_TYPES = ["public", "animeRoleplay", "openRoleplay"];
const ROLEPLAY_GROUP_TYPES = new Set(["animeRoleplay", "openRoleplay"]);
const JOIN_POLICIES = ["open", "approval", "inviteOnly"];
const CHARACTER_CATALOG = {
  hero: "The Hero",
  rival: "The Rival",
  mentor: "The Mentor",
  trickster: "The Trickster",
};
const GROUP_PROMOTE_COST = 120;
const GROUP_PROMOTE_DAYS = 7;

function validString(value, max) {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= max;
}

function authUid(request, HttpsError) {
  if (!request || !request.auth || !validString(request.auth.uid, 128)) {
    throw new HttpsError("unauthenticated", "Authentication is required.");
  }
  return request.auth.uid;
}

function optionalUrl(value, max) {
  if (value === undefined || value === null || value === "") return true;
  if (typeof value !== "string" || value.length > max) return false;
  const trimmed = value.trim();
  return /^https?:\/\//i.test(trimmed) && !/\s/.test(trimmed);
}

// Keep the legacy callable in step with the Worker: group images may be
// legacy http(s) URLs or an R2 key owned by the caller.
function ownedImageReference(value, uid, max) {
  if (value === undefined || value === null || value === "") return true;
  if (typeof value !== "string" || value.length > max) return false;
  const reference = value.trim();
  if (/^https?:\/\//i.test(reference) && !/\s/.test(reference)) return true;
  if (!uid) return false;
  const parts = reference.split("/");
  return parts.length === 3 && parts[0] === "images" && parts[1] === uid &&
    /^[A-Za-z0-9_-]{1,80}\.(?:jpg|jpeg|png|webp|gif)$/.test(parts[2]);
}

function parseCharacter(raw, HttpsError) {
  if (raw === undefined || raw === null || raw === "") return null;
  if (!raw.character && raw.characterKey === undefined) return null;
  const source = raw.character && typeof raw.character === "object" ? raw.character : raw;
  const key = typeof raw.characterKey === "string" ? raw.characterKey : source.key;
  const name = source && source.name;
  const avatarUrl = source && source.avatarUrl;
  if (!validString(key, 128) || !validString(name, 80) ||
      (avatarUrl !== undefined && avatarUrl !== null &&
       (typeof avatarUrl !== "string" || avatarUrl.length > 500))) {
    throw new HttpsError("invalid-argument", "Character details are invalid.");
  }
  return {
    key: key.trim(),
    name: name.trim(),
    avatarUrl: typeof avatarUrl === "string" ? avatarUrl.trim() : "",
  };
}

function parseInvitedBy(value) {
  if (value === undefined || value === null || value === "") return null;
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length === 0 || trimmed.length > 80 ? null : trimmed;
}

function groupInput(request, HttpsError, uid = "") {
  const data = request.data || {};
  if (!validString(data.name, 80) || typeof data.description !== "string" ||
      data.description.length > 500 || !GROUP_TYPES.includes(data.type) ||
      !JOIN_POLICIES.includes(data.joinPolicy) ||
      typeof data.isSearchable !== "boolean" || typeof data.rules !== "string" ||
      data.rules.length > 4000 ||
      (data.animeId !== null && data.animeId !== undefined &&
       !validString(data.animeId, 128)) ||
      !ownedImageReference(data.imageUrl, uid, 500) ||
      !ownedImageReference(data.coverUrl, uid, 500) ||
      !optionalUrl(data.chatBackgroundUrl, 500) ||
      (data.welcomeMessage !== undefined && data.welcomeMessage !== null &&
       (typeof data.welcomeMessage !== "string" ||
        data.welcomeMessage.length > 500))) {
    throw new HttpsError("invalid-argument", "Group details are invalid.");
  }
  if (data.type === "animeRoleplay" && !validString(data.animeId, 128)) {
    throw new HttpsError("invalid-argument", "Anime roleplay groups require an animeId.");
  }
  const character = parseCharacter(data, HttpsError);
  if (ROLEPLAY_GROUP_TYPES.has(data.type) && !character) {
    throw new HttpsError("invalid-argument", "Roleplay groups require a founder character.");
  }
  if (data.type === "public" && character) {
    throw new HttpsError("invalid-argument", "Public groups cannot reserve a character.");
  }
  const normalized = Object.assign({}, data, { character });
  if (typeof normalized.welcomeMessage === "string") {
    normalized.welcomeMessage = normalized.welcomeMessage.trim();
    if (normalized.welcomeMessage.length === 0) normalized.welcomeMessage = null;
  } else {
    normalized.welcomeMessage = null;
  }
  if (typeof normalized.chatBackgroundUrl === "string") {
    normalized.chatBackgroundUrl = normalized.chatBackgroundUrl.trim();
  } else {
    normalized.chatBackgroundUrl = null;
  }
  return normalized;
}

function groupPath(db, groupId) {
  return db.collection("groups").doc(groupId);
}

function memberPath(db, groupId, uid) {
  return groupPath(db, groupId).collection("members").doc(uid);
}

function writeWelcomeSystemMessage(transaction, groupRef, text, FieldValue) {
  transaction.set(groupRef.collection("messages").doc(), {
    type: "system",
    text,
    senderId: "system",
    senderName: "Pubget",
    senderRole: "system",
    createdAt: FieldValue.serverTimestamp(),
  });
}

function rolePath(db, groupId, role) {
  return groupPath(db, groupId).collection("roles").doc(role);
}


function entitledMaxMembers(userData) {
  const custom = Number(userData && userData.customMaxMembersLimit) || 0;
  if (!Number.isFinite(custom) || custom <= 0) return 100;
  return Math.min(Math.max(Math.trunc(custom), 2), 500);
}

// The founder may ask for a smaller group than their plan allows, never a
// larger one. An absent or nonsensical request means "whatever I am entitled
// to", so the wizard cannot talk the server into a bigger group.
function resolveMaxMembers(userData, requested) {
  const ceiling = entitledMaxMembers(userData);
  const wanted = Number(requested);
  if (!Number.isFinite(wanted)) return ceiling;
  return Math.min(Math.max(Math.trunc(wanted), 2), ceiling);
}


function groupMemberData(uid, role, FieldValue, extras) {
  const extra = extras || {};
  const normalized = normalizeRole(role);
  return {
    uid,
    role: normalized,
    rankV2: normalized,
    customRoleId: null,
    roleplayCharacter: extra.character || null,
    invitedBy: extra.invitedBy || null,
    joinedAt: FieldValue.serverTimestamp(),
    inviteCount: 0,
    effectiveInviteCount: 0,
    isManualRole: extra.isManualRole === true,
    seatSource: extra.seatSource || null,
    lastActiveAt: FieldValue.serverTimestamp(),
  };
}

function permissionFor(member, role, permission, group) {
  return hasPermission(member, role, permission, group);
}

function memberRank(member) {
  return normalizeRole((member && (member.rankV2 || member.role)) || "ronin");
}

function createGroupsDomain({ db, FieldValue, HttpsError, randomUUID, achievements, catalog }) {
  async function evaluateAchievementSafely(event) {
    if (!achievements || typeof achievements.evaluate !== "function") return;
    try {
      await achievements.evaluate(event);
    } catch (error) {
      // Achievement evaluation is enrichment; it must not turn a committed
      // group mutation into an apparent failure that a client may retry.
      console.error("Group achievement evaluation failed", error);
    }
  }

  function requireGroupId(request) {
    const groupId = request.data && request.data.groupId;
    if (!validString(groupId, 128)) {
      throw new HttpsError("invalid-argument", "groupId is invalid.");
    }
    return groupId.trim();
  }

  async function assertAccountActive(transaction, uid) {
    const account = await transaction.get(db.collection("users").doc(uid));
    const data = account.exists ? account.data() || {} : {};
    if (data.moderationState !== "restricted") return;
    const expiry = data.restrictedUntil;
    const expiryMs = expiry && typeof expiry.toMillis === "function"
      ? expiry.toMillis()
      : expiry instanceof Date ? expiry.getTime()
        : typeof expiry === "number" ? expiry : NaN;
    if (!Number.isFinite(expiryMs) || expiryMs > Date.now()) {
      throw new HttpsError("permission-denied", "This account is currently restricted.");
    }
  }

  async function actorContext(transaction, groupId, uid) {
    const [group, member, ban] = await Promise.all([
      transaction.get(groupPath(db, groupId)),
      transaction.get(memberPath(db, groupId, uid)),
      transaction.get(groupPath(db, groupId).collection("bans").doc(uid)),
    ]);
    if (!group.exists) throw new HttpsError("not-found", "Group not found.");
    if ((group.data() || {}).deletionPending === true) {
      throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
    }
    if (ban.exists) {
      throw new HttpsError("permission-denied", "You are banned from this group.");
    }
    if (!member.exists) {
      throw new HttpsError("permission-denied", "You are not a group member.");
    }
    await assertAccountActive(transaction, uid);
    return { group, member, data: member.data() || {} };
  }

  async function canonicalRoleplayCharacter(groupType, animeId, candidate) {
    if (!ROLEPLAY_GROUP_TYPES.has(groupType)) {
      throw new HttpsError(
        "invalid-argument",
        "This group does not use roleplay characters.",
      );
    }
    if (!catalog || typeof catalog.getCharacter !== "function") {
      throw new HttpsError("unavailable", "The character catalog is unavailable.");
    }

    let canonical;
    try {
      canonical = await catalog.getCharacter(candidate.key);
    } catch (_) {
      throw new HttpsError("unavailable", "The character catalog is temporarily unavailable.");
    }
    if (!canonical || canonical.id !== candidate.key ||
        !validString(canonical.name, 80)) {
      throw new HttpsError("invalid-argument", "The selected character is not in the catalog.");
    }

    if (groupType === "animeRoleplay") {
      if (!validString(animeId, 128) ||
          typeof catalog.familyCharacters !== "function") {
        throw new HttpsError("failed-precondition", "The linked anime roster is unavailable.");
      }
      let found = false;
      try {
        for (let page = 1; page <= 4; page += 1) {
          const roster = await catalog.familyCharacters(animeId, {
            page,
            limit: 25,
            query: canonical.name,
          });
          if ((roster.items || []).some((item) => item.id === canonical.id)) {
            found = true;
            break;
          }
          if (!roster.hasNextPage || !roster.items || roster.items.length === 0) {
            break;
          }
        }
      } catch (_) {
        throw new HttpsError("unavailable", "The linked anime roster is temporarily unavailable.");
      }
      if (!found) {
        throw new HttpsError(
          "invalid-argument",
          "The selected character does not belong to this anime.",
        );
      }
    }

    return {
      key: canonical.id,
      name: canonical.name.trim(),
      avatarUrl: typeof canonical.imageUrl === "string"
        ? canonical.imageUrl.trim()
        : "",
    };
  }

  async function createGroup(request) {
    const uid = authUid(request, HttpsError);
    const data = groupInput(request, HttpsError, uid);
    if (data.character) {
      data.character = await resolveCanonicalRoleplayCharacter(
        { type: data.type, animeId: data.animeId },
        data.character.key,
      );
    }
    const idempotencyKey = typeof data.idempotencyKey === "string" &&
      validString(data.idempotencyKey, 80) ? data.idempotencyKey.trim() : null;
    const lockRef = idempotencyKey ?
      db.collection("users").doc(uid).collection("groupCreateKeys").doc(idempotencyKey) :
      null;
    if (lockRef) {
      const priorLock = await lockRef.get();
      if (priorLock.exists) {
        const priorGroupId = (priorLock.data() || {}).groupId;
        if (!validString(priorGroupId, 128)) {
          throw new HttpsError(
            "failed-precondition",
            "The previous group creation record is invalid. Contact support.",
          );
        }
        const priorGroup = await groupPath(db, priorGroupId).get();
        if (!priorGroup.exists || !priorGroup.data()) {
          throw new HttpsError(
            "failed-precondition",
            "The previous group creation could not be recovered. Start a new group draft.",
          );
        }
        return { ok: true, groupId: priorGroupId, group: priorGroup.data() };
      }
    }
    if (data.character) {
      data.character = await canonicalRoleplayCharacter(
        data.type,
        data.animeId,
        data.character,
      );
    }
    let groupRef = db.collection("groups").doc();
    let reused = false;
    await db.runTransaction(async (transaction) => {
      if (lockRef) {
        const lock = await transaction.get(lockRef);
        if (lock.exists) {
          const lockedGroupId = (lock.data() || {}).groupId;
          if (!validString(lockedGroupId, 128)) {
            throw new HttpsError(
              "failed-precondition",
              "The previous group creation record is invalid. Contact support.",
            );
          }
          groupRef = db.collection("groups").doc(lockedGroupId);
          reused = true;
          return;
        }
      }
      await assertAccountActive(transaction, uid);
      const userSnap = await transaction.get(db.collection("users").doc(uid));
      const maxMembers = resolveMaxMembers(
        userSnap.exists ? userSnap.data() : {},
        data.maxMembers,
      );
      const memberRef = memberPath(db, groupRef.id, uid);
      transaction.create(groupRef, {
        name: data.name.trim(),
        searchName: data.name.trim().toLowerCase(),
        description: data.description.trim(),
        imageUrl: typeof data.imageUrl === "string" && ownedImageReference(data.imageUrl, uid, 500)
          ? data.imageUrl.trim() : "",
        coverUrl: typeof data.coverUrl === "string" && ownedImageReference(data.coverUrl, uid, 500)
          ? data.coverUrl.trim() : "",
        type: data.type,
        animeId: data.animeId || null,
        founderId: uid,
        migrationVersion: 2,
        membersCount: 1,
        maxMembers,
        joinPolicy: data.joinPolicy,
        isSearchable: data.isSearchable,
        createdAt: FieldValue.serverTimestamp(),
        chatBackgroundUrl: data.chatBackgroundUrl || null,
        welcomeMessage: data.welcomeMessage || null,
        rules: data.rules.trim(),
        activityScore: 0,
        risingEligible: false,
      });
      transaction.create(
        memberRef,
        Object.assign(
          groupMemberData(uid, "mikado", FieldValue, { character: data.character }),
          { rankV2: "mikado", isManualRole: true, seatSource: "manual" },
        ),
      );
      if (data.character) {
        transaction.create(
          groupRef.collection("characters").doc(data.character.key),
          {
            reservedByUid: uid,
            reservedAt: FieldValue.serverTimestamp(),
            name: data.character.name,
            avatarUrl: data.character.avatarUrl,
          },
        );
      }
      for (const role of ROLES) {
        transaction.create(rolePath(db, groupRef.id, role), roleDefinition(role));
      }
      if (lockRef) {
        transaction.create(lockRef, {
          groupId: groupRef.id,
          createdAt: FieldValue.serverTimestamp(),
        });
      }
    });
    const created = await groupRef.get();
    if (!created.exists || !created.data()) {
      throw new HttpsError(
        "failed-precondition",
        "The earlier group creation could not be recovered. Start a new group draft.",
      );
    }
    if (!reused) {
      await evaluateAchievementSafely({
        type: "group_created",
        userId: uid,
        source: "group",
        metadata: { groupId: groupRef.id },
      });
    }
    return { ok: true, groupId: groupRef.id, group: created.data() };
  }

  async function joinGroup(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const inviteId = request.data && request.data.inviteId;
    const preflightGroup = await groupPath(db, groupId).get();
    if (!preflightGroup.exists) throw new HttpsError("not-found", "Group not found.");
    const preflightData = preflightGroup.data() || {};
    const preflightMember = await memberPath(db, groupId, uid).get();
    const preflightBan = await groupPath(db, groupId).collection("bans").doc(uid).get();
    if (preflightBan.exists) {
      throw new HttpsError("permission-denied", "You are banned from this group.");
    }
    if (preflightMember.exists) return { ok: true };
    let canonicalCharacter = null;
    if (!preflightMember.exists) {
      const parsedCharacter = parseCharacter(request.data || {}, HttpsError);
      if (ROLEPLAY_GROUP_TYPES.has(preflightData.type)) {
        if (!parsedCharacter) {
          throw new HttpsError("invalid-argument", "A roleplay character is required.");
        }
        canonicalCharacter = await resolveCanonicalRoleplayCharacter(
          preflightData,
          parsedCharacter.key,
        );
      } else if (parsedCharacter) {
        throw new HttpsError("invalid-argument", "This group does not use characters.");
      }
    }
    let joinedNow = false;
    await db.runTransaction(async (transaction) => {
      joinedNow = false;
      const groupRef = groupPath(db, groupId);
      const memberRef = memberPath(db, groupId, uid);
      const group = await transaction.get(groupRef);
      if (!group.exists) throw new HttpsError("not-found", "Group not found.");
      const [member, ban] = await Promise.all([
        transaction.get(memberRef),
        transaction.get(groupRef.collection("bans").doc(uid)),
      ]);
      await assertAccountActive(transaction, uid);
      const data = group.data() || {};
      if (data.deletionPending === true) {
        throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
      }
      if (data.type !== preflightData.type || data.animeId !== preflightData.animeId) {
        throw new HttpsError("aborted", "The roleplay group changed. Refresh and try again.");
      }
      if (ban.exists) throw new HttpsError("permission-denied", "You are banned from this group.");
      if (member.exists) return;
      if (data.joinPolicy === "approval") {
        throw new HttpsError("failed-precondition", "This group requires a join request.");
      }
      if (data.joinPolicy === "inviteOnly") {
        if (!validString(inviteId, 128)) {
          throw new HttpsError("permission-denied", "An invitation is required.");
        }
        const invite = await transaction.get(groupRef.collection("invites").doc(inviteId));
        const inviteData = invite.exists ? invite.data() : {};
        if (!invite.exists || inviteData.usedAt || inviteData.toUid !== uid ||
            !inviteData.expiresAt ||
            inviteData.expiresAt.toMillis() <= Date.now()) {
          throw new HttpsError("permission-denied", "This invitation is not valid.");
        }
      }
      if (data.joinPolicy !== "inviteOnly" && inviteId !== undefined) {
        throw new HttpsError(
          "invalid-argument",
          "Invitations can only be redeemed for invite-only groups.",
        );
      }
      if ((data.membersCount || 0) >= (data.maxMembers || 0)) {
        throw new HttpsError("resource-exhausted", "This group is full.");
      }
      const character = canonicalCharacter;
      if (ROLEPLAY_GROUP_TYPES.has(data.type) && !character) {
        throw new HttpsError("invalid-argument", "A roleplay character is required.");
      }
      if (!ROLEPLAY_GROUP_TYPES.has(data.type) && character) {
        throw new HttpsError("invalid-argument", "This group does not use characters.");
      }
      let characterRef = null;
      if (character) {
        characterRef = groupRef.collection("characters").doc(character.key);
        const reserved = await transaction.get(characterRef);
        if (reserved.exists && reserved.data().reservedByUid !== uid) {
          throw new HttpsError("already-exists", "This character is already reserved.");
        }
      }
      transaction.create(
        memberRef,
        groupMemberData(uid, "ronin", FieldValue, {
          character,
          invitedBy: parseInvitedBy((request.data || {}).invitedBy),
        }),
      );
      if (characterRef && character) {
        transaction.set(characterRef, {
          reservedByUid: uid,
          reservedAt: FieldValue.serverTimestamp(),
          name: character.name,
          avatarUrl: character.avatarUrl,
        });
      }
      transaction.update(groupRef, {
        membersCount: (data.membersCount || 0) + 1,
      });
      if (typeof data.welcomeMessage === "string" && data.welcomeMessage.trim()) {
        writeWelcomeSystemMessage(
          transaction,
          groupRef,
          data.welcomeMessage.trim(),
          FieldValue,
        );
      }
      if (inviteId) {
        transaction.update(groupRef.collection("invites").doc(inviteId), {
          usedAt: FieldValue.serverTimestamp(),
          usedByUid: uid,
        });
      }
      joinedNow = true;
    });
    if (joinedNow) {
      await evaluateAchievementSafely({
        type: "group_joined",
        userId: uid,
        source: "group",
        metadata: { groupId },
      });
    }
    return { ok: true };
  }

  async function createInvite(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const toUid = request.data && request.data.toUid;
    if (!validString(toUid, 128) || toUid === uid) {
      throw new HttpsError("invalid-argument", "A valid recipient is required.");
    }
    const inviteRef = groupPath(db, groupId).collection("invites").doc();
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const [role, target, ban] = await Promise.all([
        transaction.get(rolePath(db, groupId, memberRank(context.data))),
        transaction.get(memberPath(db, groupId, toUid)),
        transaction.get(groupPath(db, groupId).collection("bans").doc(toUid)),
      ]);
      if (!permissionFor(context.data, role.data(), "invite") ||
          target.exists || ban.exists) {
        throw new HttpsError("permission-denied", "This invitation is not allowed.");
      }
      transaction.create(inviteRef, {
        invitedByUid: uid,
        toUid,
        createdAt: FieldValue.serverTimestamp(),
        expiresAt: new Date(Date.now() + 7 * 24 * 60 * 60 * 1000),
        usedAt: null,
        usedByUid: null,
        rankAppliedAt: null,
      });
    });
    return { ok: true, inviteId: inviteRef.id };
  }

  async function requestToJoin(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const preflightGroup = await groupPath(db, groupId).get();
    if (!preflightGroup.exists) throw new HttpsError("not-found", "Group not found.");
    const preflightData = preflightGroup.data() || {};
    const preflightMember = await memberPath(db, groupId, uid).get();
    const preflightBan = await groupPath(db, groupId).collection("bans").doc(uid).get();
    if (preflightBan.exists) {
      throw new HttpsError("permission-denied", "You are banned from this group.");
    }
    const existingRequest = await groupPath(db, groupId)
      .collection("requests").doc(uid).get();
    if (preflightMember.exists ||
        (preflightData.joinPolicy === "approval" &&
         existingRequest.exists && existingRequest.data().status === "pending")) {
      return { ok: true };
    }
    let canonicalCharacter = null;
    if (!preflightMember.exists) {
      const parsedCharacter = parseCharacter(request.data || {}, HttpsError);
      if (ROLEPLAY_GROUP_TYPES.has(preflightData.type)) {
        if (!parsedCharacter) {
          throw new HttpsError("invalid-argument", "A roleplay character is required.");
        }
        canonicalCharacter = await resolveCanonicalRoleplayCharacter(
          preflightData,
          parsedCharacter.key,
        );
      } else if (parsedCharacter) {
        throw new HttpsError("invalid-argument", "This group does not use characters.");
      }
    }
    await db.runTransaction(async (transaction) => {
      const groupRef = groupPath(db, groupId);
      const [group, member, ban, existing] = await Promise.all([
        transaction.get(groupRef),
        transaction.get(memberPath(db, groupId, uid)),
        transaction.get(groupRef.collection("bans").doc(uid)),
        transaction.get(groupRef.collection("requests").doc(uid)),
      ]);
      if (!group.exists) throw new HttpsError("not-found", "Group not found.");
      await assertAccountActive(transaction, uid);
      if ((group.data() || {}).deletionPending === true) {
        throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
      }
      if (ban.exists) throw new HttpsError("permission-denied", "You are banned from this group.");
      if (member.exists) return;
      if (group.data().joinPolicy !== "approval") {
        throw new HttpsError("failed-precondition", "This group accepts direct joins.");
      }
      if (existing.exists && existing.data().status === "pending") return;
      const groupData = group.data() || {};
      if (groupData.type !== preflightData.type ||
          groupData.animeId !== preflightData.animeId) {
        throw new HttpsError("aborted", "The roleplay group changed. Refresh and try again.");
      }
      if (ROLEPLAY_GROUP_TYPES.has(groupData.type) && !canonicalCharacter) {
        throw new HttpsError("invalid-argument", "A roleplay character is required.");
      }
      if (!ROLEPLAY_GROUP_TYPES.has(groupData.type) && canonicalCharacter) {
        throw new HttpsError("invalid-argument", "This group does not use characters.");
      }
      const character = canonicalCharacter;
      if (character) {
        const reserved = await transaction.get(
          groupRef.collection("characters").doc(character.key),
        );
        if (reserved.exists && reserved.data().reservedByUid !== uid) {
          throw new HttpsError("already-exists", "This character is already reserved.");
        }
      }
      transaction.set(groupRef.collection("requests").doc(uid), {
        uid,
        status: "pending",
        requestedAt: FieldValue.serverTimestamp(),
        invitedBy: parseInvitedBy((request.data || {}).invitedBy),
        characterReason: typeof (request.data || {}).characterReason === "string" ?
          request.data.characterReason.trim().slice(0, 500) : "",
        roleplayCharacter: character,
      });
    });
    return { ok: true };
  }

  async function leaveGroup(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      if ((context.group.data() || {}).founderId === uid) {
        throw new HttpsError("failed-precondition", "Transfer ownership or disband before leaving.");
      }
      const data = context.group.data() || {};
      const characterKey = context.data.roleplayCharacter &&
        context.data.roleplayCharacter.key;
      const characterRef = characterKey ?
        groupPath(db, groupId).collection("characters").doc(characterKey) : null;
      const characterReservation = characterRef
        ? await transaction.get(characterRef)
        : null;
      transaction.delete(memberPath(db, groupId, uid));
      // A stale member pointer must not delete a character reservation that
      // has since been assigned to another member.
      if (characterReservation && characterReservation.exists &&
          characterReservation.data().reservedByUid === uid) {
        transaction.delete(characterRef);
      }
      transaction.update(groupPath(db, groupId), {
        membersCount: Math.max(1, (data.membersCount || 1) - 1),
      });
    });
    await applyAutoSeatRecalculation(db, FieldValue, groupId);
    return { ok: true };
  }

  async function requestContext(request, requirePermission) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const targetUid = request.data && request.data.uid;
    if (!validString(targetUid, 128)) {
      throw new HttpsError("invalid-argument", "uid is invalid.");
    }
    return { uid, groupId, targetUid, requirePermission };
  }

  async function acceptJoinRequest(request) {
    const { uid, groupId, targetUid } = await requestContext(request, "manageRequests");
    let acceptedNow = false;
    const preflightGroup = await groupPath(db, groupId).get();
    if (!preflightGroup.exists) throw new HttpsError("not-found", "Group not found.");
    const preflightRequest = await groupPath(db, groupId)
      .collection("requests").doc(targetUid).get();
    if (!preflightRequest.exists) {
      throw new HttpsError("not-found", "Join request not found.");
    }
    const preflightData = preflightGroup.data() || {};
    const requestedCharacter = preflightRequest.data().roleplayCharacter || null;
    let canonicalCharacter = null;
    if (ROLEPLAY_GROUP_TYPES.has(preflightData.type)) {
      if (!requestedCharacter || !validString(requestedCharacter.key, 128)) {
        throw new HttpsError("failed-precondition", "The join request has no valid character.");
      }
      canonicalCharacter = await resolveCanonicalRoleplayCharacter(
        preflightData,
        requestedCharacter.key,
      );
    } else if (requestedCharacter) {
      throw new HttpsError("failed-precondition", "This group does not use characters.");
    }
    await db.runTransaction(async (transaction) => {
      acceptedNow = false;
      const context = await actorContext(transaction, groupId, uid);
      const role = await transaction.get(rolePath(db, groupId, memberRank(context.data)));
      if (!permissionFor(context.data, role.data(), "manageRequests")) {
        throw new HttpsError("permission-denied", "You cannot manage join requests.");
      }
      const groupRef = groupPath(db, groupId);
      const requestRef = groupRef.collection("requests").doc(targetUid);
      const memberRef = memberPath(db, groupId, targetUid);
      const [joinRequest, member, ban] = await Promise.all([
        transaction.get(requestRef),
        transaction.get(memberRef),
        transaction.get(groupRef.collection("bans").doc(targetUid)),
      ]);
      const data = context.group.data() || {};
      if (!joinRequest.exists) {
        throw new HttpsError("not-found", "Join request not found.");
      }
      const requestData = joinRequest.data() || {};
      if (requestData.status === "accepted") {
        if (member.exists) return;
        throw new HttpsError(
          "failed-precondition",
          "The accepted request has no matching group membership.",
        );
      }
      if (requestData.status !== "pending") {
        throw new HttpsError("not-found", "Join request not found.");
      }
      if (ban.exists) {
        throw new HttpsError("permission-denied", "This user is banned.");
      }
      if (member.exists) {
        transaction.delete(requestRef);
        return;
      }
      if ((data.membersCount || 0) >= (data.maxMembers || 0)) {
        throw new HttpsError("resource-exhausted", "This group is full.");
      }
      if (data.type !== preflightData.type || data.animeId !== preflightData.animeId) {
        throw new HttpsError("aborted", "The roleplay group changed. Refresh and try again.");
      }
      const character = canonicalCharacter;
      if (character) {
        const characterRef = groupRef.collection("characters").doc(character.key);
        const reserved = await transaction.get(characterRef);
        if (reserved.exists && reserved.data().reservedByUid !== targetUid) {
          throw new HttpsError("already-exists", "This character is already reserved.");
        }
        transaction.set(characterRef, {
          reservedByUid: targetUid,
          reservedAt: FieldValue.serverTimestamp(),
          name: character.name,
          avatarUrl: character.avatarUrl,
        });
      }
      transaction.create(
        memberRef,
        groupMemberData(targetUid, "ronin", FieldValue, {
          character,
          invitedBy: requestData.invitedBy || null,
        }),
      );
      transaction.update(groupRef, { membersCount: (data.membersCount || 0) + 1 });
      if (typeof data.welcomeMessage === "string" && data.welcomeMessage.trim()) {
        writeWelcomeSystemMessage(
          transaction,
          groupRef,
          data.welcomeMessage.trim(),
          FieldValue,
        );
      }
      transaction.update(requestRef, {
        status: "accepted",
        decidedAt: FieldValue.serverTimestamp(),
        decidedBy: uid,
      });
      acceptedNow = true;
    });
    if (acceptedNow) {
      await evaluateAchievementSafely({
        type: "group_joined",
        userId: targetUid,
        source: "group",
        metadata: { groupId, acceptedBy: uid },
      });
    }
    return { ok: true };
  }

  async function rejectJoinRequest(request) {
    const { uid, groupId, targetUid } = await requestContext(request, "manageRequests");
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const role = await transaction.get(rolePath(db, groupId, memberRank(context.data)));
      if (!permissionFor(context.data, role.data(), "manageRequests")) {
        throw new HttpsError("permission-denied", "You cannot manage join requests.");
      }
      const requestRef = groupPath(db, groupId)
        .collection("requests")
        .doc(targetUid);
      const request = await transaction.get(requestRef);
      if (!request.exists) {
        throw new HttpsError("not-found", "Join request not found.");
      }
      const requestData = request.data() || {};
      if (requestData.status === "rejected") return;
      if (requestData.status !== "pending") {
        throw new HttpsError(
          "failed-precondition",
          "Only pending join requests can be rejected.",
        );
      }
      transaction.update(requestRef, {
        status: "rejected",
        decidedAt: FieldValue.serverTimestamp(),
        decidedBy: uid,
      });
    });
    return { ok: true };
  }

  async function warnMember(request) {
    const { uid, groupId, targetUid } = await requestContext(request, "manageMembers");
    const type = String((request.data && request.data.type) || "").trim();
    const details = String((request.data && request.data.details) || "").trim();
    const allowedTypes = new Set([
      "harassment",
      "abuse",
      "groupRules",
      "inappropriateContent",
      "chatMisuse",
      "toxicBehavior",
      "other",
    ]);
    if (!allowedTypes.has(type) || details.length < 4 || details.length > 2000) {
      throw new HttpsError("invalid-argument", "Warning type and details are required.");
    }
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const actorRole = await transaction.get(rolePath(db, groupId, memberRank(context.data)));
      const targetRef = memberPath(db, groupId, targetUid);
      const target = await transaction.get(targetRef);
      const actorRank = memberRank(context.data);
      const targetRank = memberRank(target.exists ? target.data() : {});
      if (!permissionFor(context.data, actorRole.data(), "moderateChat", context.group.data()) ||
          !target.exists || targetRank === "mikado" ||
          targetUid === uid ||
          ROLE_POSITIONS[actorRank] <= ROLE_POSITIONS[targetRank]) {
        throw new HttpsError("permission-denied", "You cannot warn this member.");
      }
      const warningRef = groupPath(db, groupId).collection("warnings").doc();
      transaction.set(warningRef, {
        targetUid,
        byUid: uid,
        type,
        details,
        createdAt: FieldValue.serverTimestamp(),
      });
      transaction.set(groupPath(db, groupId).collection("rankAudit").doc(), {
        type: "warning",
        from: targetRank,
        to: targetRank,
        targetUid,
        byUid: uid,
        reason: `${type}: ${details}`,
        at: FieldValue.serverTimestamp(),
      });
      const warningsCount = Number((target.data() || {}).warningsCount || 0) + 1;
      transaction.update(targetRef, {
        warningsCount,
        lastActiveAt: FieldValue.serverTimestamp(),
      });
      const groupName = (context.group.data() || {}).name || "المجموعة";
      transaction.set(
        db.collection("users").doc(targetUid).collection("notifications").doc(),
        buildInboxNotification({
          type: "member_warning",
          actorId: uid,
          targetId: targetUid,
          action: "open_group",
          destination: `/group?groupId=${groupId}`,
          groupKey: groupId,
          groupId,
          title: "تحذير من إدارة المجموعة",
          body: `تلقيت تحذيراً في ${groupName}`,
          metadata: {
            title: "تحذير من إدارة المجموعة",
            body: `تلقيت تحذيراً في ${groupName}`,
            warningType: type,
            details,
            groupId,
            groupName,
          },
        }),
      );
    });
    return { ok: true };
  }

  function buildInboxNotification({
    type, actorId, targetId, action, destination, groupKey, groupId, title, body, metadata,
  }) {
    return {
      type,
      actorId: actorId || null,
      targetId: targetId || "",
      action: action || "",
      destination: destination || "/home",
      groupKey: groupKey || groupId || null,
      groupId: groupId || null,
      title: title || "",
      body: body || "",
      metadata: Object.assign({ title, body }, metadata || {}),
      createdAt: FieldValue.serverTimestamp(),
      readAt: null,
    };
  }

  async function changeRole(request) {
    const { uid, groupId, targetUid } = await requestContext(request, "manageRoles");
    const desired = normalizeRole(request.data && request.data.role);
    if (!ROLES.includes(desired) || desired === "mikado") {
      throw new HttpsError("invalid-argument", "This role cannot be assigned.");
    }
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const membersSnap = await transaction.get(
        groupPath(db, groupId).collection("members"),
      );
      const [actorRole, target] = await Promise.all([
        transaction.get(rolePath(db, groupId, memberRank(context.data))),
        transaction.get(memberPath(db, groupId, targetUid)),
      ]);
      const actor = memberRank(context.data);
      const targetData = target.exists ? (target.data() || {}) : {};
      const targetRank = memberRank(targetData);
      if (!permissionFor(context.data, actorRole.data(), "manageRoles", context.group.data()) ||
          !target.exists || targetRank === "mikado" ||
          targetUid === uid ||
          !canAssignRole(actor, targetRank, desired)) {
        throw new HttpsError("permission-denied", "You cannot change this role.");
      }
      const members = membersSnap.docs.map((doc) =>
        Object.assign({ uid: doc.id }, doc.data() || {}));
      if (desired === "shogun") {
        const existingShogun = members.some((m) =>
          m.uid !== targetUid && memberRank(m) === "shogun");
        if (existingShogun) {
          throw new HttpsError("failed-precondition", "SHŌGUN seat is already filled.");
        }
      }
      const manualHolders = members.filter((m) => {
        if (m.uid === targetUid) return false;
        return memberRank(m) === desired && m.isManualRole === true;
      }).length;
      if (manualSeatsRemaining(desired, manualHolders) <= 0) {
        throw new HttpsError("failed-precondition", manualSeatFullMessage(desired));
      }
      transaction.update(memberPath(db, groupId, targetUid), {
        role: desired,
        rankV2: desired,
        isManualRole: true,
        seatSource: "manual",
        rankChangedAt: FieldValue.serverTimestamp(),
        lastActiveAt: FieldValue.serverTimestamp(),
      });
      transaction.set(groupPath(db, groupId).collection("rankAudit").doc(), {
        type: "manual_assign",
        from: targetRank,
        to: desired,
        targetUid,
        byUid: uid,
        at: FieldValue.serverTimestamp(),
      });
      const promote = ROLE_POSITIONS[desired] > ROLE_POSITIONS[targetRank];
      const label = rankLabel(desired);
      const groupName = (context.group.data() || {}).name || "المجموعة";
      transaction.set(
        db.collection("users").doc(targetUid).collection("notifications").doc(),
        buildInboxNotification({
          type: promote ? "rank_promoted" : "rank_demoted",
          actorId: uid,
          targetId: targetUid,
          action: "open_group",
          destination: `/group?groupId=${groupId}`,
          groupKey: groupId,
          groupId,
          title: promote ? `تمت ترقيتك إلى ${label}` : `تم تخفيض رتبتك إلى ${label}`,
          body: promote
            ? `تمت ترقيتك إلى ${label} في مجموعة ${groupName}.`
            : `تم تخفيض رتبتك إلى ${label} في مجموعة ${groupName}.`,
          metadata: {
            title: promote ? `تمت ترقيتك إلى ${label}` : `تم تخفيض رتبتك إلى ${label}`,
            body: promote
              ? `تمت ترقيتك إلى ${label} في مجموعة ${groupName}.`
              : `تم تخفيض رتبتك إلى ${label} في مجموعة ${groupName}.`,
            from: targetRank,
            to: desired,
            groupId,
            groupName,
          },
        }),
      );
      if (promote) {
        transaction.set(groupPath(db, groupId).collection("messages").doc(), {
          type: "system",
          text: `🏯 أصبح الآن ${label}`,
          senderId: "system",
          senderName: "Pubget",
          senderRole: "system",
          createdAt: FieldValue.serverTimestamp(),
        });
      }
    });
    await applyAutoSeatRecalculation(db, FieldValue, groupId);
    return { ok: true };
  }

  async function updateRolePermissions(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const roleName = request.data && request.data.role;
    const permissions = request.data && request.data.permissions;
    const allowedPermissions = new Set(Object.values(ROLE_PERMISSIONS).flat());
    const normalizedRole = normalizeRole(roleName);
    if (!ROLES.includes(normalizedRole) || normalizedRole === "mikado" ||
        !Array.isArray(permissions) ||
        permissions.some((permission) => !allowedPermissions.has(permission)) ||
        new Set(permissions).size !== permissions.length) {
      throw new HttpsError("invalid-argument", "Role permissions are invalid.");
    }
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      if ((context.group.data() || {}).founderId !== uid &&
          memberRank(context.data) !== "mikado") {
        throw new HttpsError("permission-denied", "Only MIKADO can edit roles.");
      }
      transaction.update(rolePath(db, groupId, normalizedRole), { permissions });
    });
    return { ok: true };
  }

  async function removeMember(request, ban) {
    const { uid, groupId, targetUid } = await requestContext(request, "manageMembers");
    if (uid === targetUid) throw new HttpsError("invalid-argument", "You cannot target yourself.");
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const actorRole = await transaction.get(rolePath(db, groupId, memberRank(context.data)));
      const targetRef = memberPath(db, groupId, targetUid);
      const target = await transaction.get(targetRef);
      const targetRank = memberRank(target.exists ? target.data() : {});
      if (!permissionFor(context.data, actorRole.data(), "kickBan", context.group.data()) ||
          !target.exists || targetRank === "mikado" ||
          ROLE_POSITIONS[memberRank(context.data)] <= ROLE_POSITIONS[targetRank]) {
        throw new HttpsError("permission-denied", "You cannot remove this member.");
      }
      const group = context.group.data() || {};
      const characterKey = target.data().roleplayCharacter &&
        target.data().roleplayCharacter.key;
      const characterRef = characterKey ?
        groupPath(db, groupId).collection("characters").doc(characterKey) : null;
      const characterReservation = characterRef
        ? await transaction.get(characterRef)
        : null;
      transaction.delete(targetRef);
      if (characterReservation && characterReservation.exists &&
          characterReservation.data().reservedByUid === targetUid) {
        transaction.delete(characterRef);
      }
      transaction.update(groupPath(db, groupId), {
        membersCount: Math.max(1, (group.membersCount || 1) - 1),
      });
      if (ban) {
        transaction.set(groupPath(db, groupId).collection("bans").doc(targetUid), {
          uid: targetUid,
          bannedByUid: uid,
          lastRole: targetRank,
          createdAt: FieldValue.serverTimestamp(),
        });
      }
    });
    await applyAutoSeatRecalculation(db, FieldValue, groupId);
    return { ok: true };
  }

  async function transferOwnership(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const targetUid = request.data && request.data.uid;
    const confirmationToken = request.data && request.data.confirmationToken;
    if (!validString(targetUid, 128) || !validString(confirmationToken, 128) ||
        uid === targetUid) {
      throw new HttpsError("invalid-argument", "Double confirmation and a target are required.");
    }
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const targetRef = memberPath(db, groupId, targetUid);
      const confirmationRef = groupPath(db, groupId)
        .collection("transferConfirmations").doc(uid);
      const [target, confirmation] = await Promise.all([
        transaction.get(targetRef),
        transaction.get(confirmationRef),
      ]);
      if ((context.group.data() || {}).founderId !== uid || !target.exists) {
        throw new HttpsError("permission-denied", "Only the founder can transfer ownership.");
      }
      const confirmationData = confirmation.exists ? confirmation.data() : {};
      if (!confirmation.exists || confirmationData.token !== confirmationToken ||
          confirmationData.targetUid !== targetUid ||
          !confirmationData.expiresAt ||
          confirmationData.expiresAt.toMillis() <= Date.now()) {
        throw new HttpsError("failed-precondition", "Ownership confirmation expired.");
      }
      const membersSnap = await transaction.get(
        groupPath(db, groupId).collection("members"),
      );
      const hasShogun = membersSnap.docs.some((doc) => {
        if (doc.id === uid || doc.id === targetUid) return false;
        return memberRank(doc.data()) === "shogun";
      });
      const demoteTo = hasShogun ? "daimyo" : "shogun";
      transaction.update(memberPath(db, groupId, uid), {
        role: demoteTo,
        rankV2: demoteTo,
        isManualRole: true,
        seatSource: "manual",
      });
      transaction.update(targetRef, {
        role: "mikado",
        rankV2: "mikado",
        isManualRole: true,
        seatSource: "manual",
      });
      transaction.update(groupPath(db, groupId), { founderId: targetUid });
      transaction.set(groupPath(db, groupId).collection("rankAudit").doc(), {
        type: "ownership_transfer",
        fromUid: uid,
        toUid: targetUid,
        formerMikadoRank: demoteTo,
        at: FieldValue.serverTimestamp(),
      });
      transaction.delete(confirmationRef);
    });
    return { ok: true };
  }

  async function prepareOwnershipTransfer(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const targetUid = request.data && request.data.uid;
    if (!validString(targetUid, 128) || uid === targetUid) {
      throw new HttpsError("invalid-argument", "A valid new founder is required.");
    }
    const token = randomUUID();
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const target = await transaction.get(memberPath(db, groupId, targetUid));
      if ((context.group.data() || {}).founderId !== uid || !target.exists) {
        throw new HttpsError("permission-denied", "Only the founder can transfer ownership.");
      }
      transaction.set(
        groupPath(db, groupId).collection("transferConfirmations").doc(uid),
        {
          token,
          targetUid,
          expiresAt: new Date(Date.now() + 5 * 60 * 1000),
        },
      );
    });
    return { ok: true, confirmationToken: token };
  }

  async function updateGroupSettings(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const data = request.data || {};
    const updates = {};
    if (data.name !== undefined) {
      if (!validString(data.name, 80)) {
        throw new HttpsError("invalid-argument", "Group name is invalid.");
      }
      updates.name = data.name.trim();
      updates.searchName = data.name.trim().toLowerCase();
    }
    if (data.description !== undefined) {
      if (typeof data.description !== "string" || data.description.length > 500) {
        throw new HttpsError("invalid-argument", "Group description is invalid.");
      }
      updates.description = data.description.trim();
    }
    if (data.rules !== undefined) {
      if (typeof data.rules !== "string" || data.rules.length > 4000) {
        throw new HttpsError("invalid-argument", "Group rules are invalid.");
      }
      updates.rules = data.rules.trim();
    }
    if (data.joinPolicy !== undefined) {
      if (!JOIN_POLICIES.includes(data.joinPolicy)) {
        throw new HttpsError("invalid-argument", "joinPolicy is invalid.");
      }
      updates.joinPolicy = data.joinPolicy;
    }
    if (data.isSearchable !== undefined) {
      if (typeof data.isSearchable !== "boolean") {
        throw new HttpsError("invalid-argument", "isSearchable must be a boolean.");
      }
      updates.isSearchable = data.isSearchable;
    }
    if (Object.keys(updates).length === 0) {
      throw new HttpsError("invalid-argument", "No supported settings were provided.");
    }
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const role = await transaction.get(rolePath(db, groupId, memberRank(context.data)));
      if (!permissionFor(context.data, role.data(), "manageSettings", context.group.data())) {
        throw new HttpsError("permission-denied", "You cannot manage group settings.");
      }
      transaction.update(groupPath(db, groupId), updates);
    });
    return { ok: true };
  }

  async function unbanMember(request) {
    const { uid, groupId, targetUid } = await requestContext(request, "manageMembers");
    await db.runTransaction(async (transaction) => {
      const context = await actorContext(transaction, groupId, uid);
      const actorRole = await transaction.get(rolePath(db, groupId, memberRank(context.data)));
      const banRef = groupPath(db, groupId).collection("bans").doc(targetUid);
      const ban = await transaction.get(banRef);
      if (!permissionFor(context.data, actorRole.data(), "unban", context.group.data())) {
        throw new HttpsError("permission-denied", "You cannot unban members.");
      }
      if (!ban.exists) return;
      transaction.delete(banRef);
    });
    return { ok: true };
  }

  async function resolveCanonicalRoleplayCharacter(groupData, characterKey) {
    if (!catalog || typeof catalog.getCharacter !== "function") {
      throw new HttpsError("unavailable", "The character catalog is temporarily unavailable.");
    }
    const canonical = await catalog.getCharacter(characterKey);
    if (!canonical || !validString(canonical.id, 128) ||
        !validString(canonical.name, 80)) {
      throw new HttpsError("not-found", "Character not found in the canonical catalog.");
    }
    if (groupData.type === "animeRoleplay") {
      const animeId = typeof groupData.animeId === "string" ? groupData.animeId : "";
      if (!animeId || typeof catalog.animeFamily !== "function") {
        throw new HttpsError("failed-precondition", "The linked anime catalog is unavailable.");
      }
      const family = await catalog.animeFamily(animeId);
      const allowedAnimeIds = new Set([
        family && family.rootId,
        ...((family && family.entryIds) || []),
      ].filter(Boolean));
      const appearances = Array.isArray(canonical.animeIds) ? canonical.animeIds : [];
      if (!appearances.some((id) => allowedAnimeIds.has(id))) {
        throw new HttpsError(
          "invalid-argument",
          "This character does not belong to the group's linked anime.",
        );
      }
    }
    return {
      key: canonical.id,
      name: canonical.name,
      avatarUrl: typeof canonical.imageUrl === "string" ? canonical.imageUrl : "",
    };
  }

  async function reserveRoleplayCharacter(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const raw = request.data || {};
    const characterKey = typeof raw.characterKey === "string"
      ? raw.characterKey.trim()
      : (raw.character && typeof raw.character.key === "string"
        ? raw.character.key.trim()
        : "");
    if (!validString(characterKey, 128)) {
      throw new HttpsError("invalid-argument", "characterKey is invalid.");
    }
    const preflight = await groupPath(db, groupId).get();
    if (!preflight.exists) throw new HttpsError("not-found", "Group not found.");
    const preflightData = preflight.data() || {};
    const preflightMember = await memberPath(db, groupId, uid).get();
    if (!preflightMember.exists) {
      throw new HttpsError("permission-denied", "You are not a group member.");
    }
    if (preflightData.deletionPending === true) {
      throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
    }
    if (!ROLEPLAY_GROUP_TYPES.has(preflightData.type)) {
      throw new HttpsError(
        "failed-precondition",
        "Characters can only be reserved in roleplay groups.",
      );
    }
    // Idempotent retry: the caller already owns this character.
    const currentKey = preflightMember.data().roleplayCharacter &&
      preflightMember.data().roleplayCharacter.key;
    if (currentKey === characterKey) {
      const currentReservation = await groupPath(db, groupId)
        .collection("characters").doc(characterKey).get();
      if (currentReservation.exists &&
          currentReservation.data().reservedByUid === uid) {
        return { ok: true };
      }
    }
    const character = await resolveCanonicalRoleplayCharacter(preflightData, characterKey);
    await db.runTransaction(async (transaction) => {
      const memberRef = memberPath(db, groupId, uid);
      const characterRef = groupPath(db, groupId).collection("characters").doc(characterKey);
      const [group, member, reserved] = await Promise.all([
        transaction.get(groupPath(db, groupId)),
        transaction.get(memberRef),
        transaction.get(characterRef),
      ]);
      await assertAccountActive(transaction, uid);
      if (!group.exists || !member.exists) {
        throw new HttpsError("permission-denied", "You must be a member to reserve a character.");
      }
      const groupData = group.data() || {};
      if (groupData.deletionPending === true) {
        throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
      }
      if (groupData.type !== preflightData.type ||
          groupData.animeId !== preflightData.animeId ||
          !ROLEPLAY_GROUP_TYPES.has(groupData.type)) {
        throw new HttpsError("aborted", "The roleplay group changed. Refresh and try again.");
      }
      if (reserved.exists && reserved.data().reservedByUid !== uid) {
        throw new HttpsError("already-exists", "This character is already reserved.");
      }
      const previousKey = member.data().roleplayCharacter &&
        member.data().roleplayCharacter.key;
      const previousRef = previousKey && previousKey !== characterKey
        ? groupPath(db, groupId).collection("characters").doc(previousKey)
        : null;
      const previousReservation = previousRef
        ? await transaction.get(previousRef)
        : null;
      if (previousRef && previousReservation.exists &&
          previousReservation.data().reservedByUid === uid) {
        transaction.delete(previousRef);
      }
      transaction.set(characterRef, {
        reservedByUid: uid,
        reservedAt: FieldValue.serverTimestamp(),
        name: character.name,
        avatarUrl: typeof character.avatarUrl === "string" ? character.avatarUrl : "",
      });
      transaction.update(memberRef, { roleplayCharacter: character });
    });
    return { ok: true, character };
  }

  async function releaseRoleplayCharacter(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const characterKey = request.data && request.data.characterKey;
    if (!validString(characterKey, 128)) {
      throw new HttpsError("invalid-argument", "characterKey is invalid.");
    }
    await db.runTransaction(async (transaction) => {
      const groupRef = groupPath(db, groupId);
      const characterRef = groupRef.collection("characters").doc(characterKey);
      const memberRef = memberPath(db, groupId, uid);
      const [group, character, member] = await Promise.all([
        transaction.get(groupRef),
        transaction.get(characterRef),
        transaction.get(memberRef),
      ]);
      await assertAccountActive(transaction, uid);
      if (!group.exists) throw new HttpsError("not-found", "Group not found.");
      if ((group.data() || {}).deletionPending === true) {
        throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
      }
      if (!member.exists) {
        throw new HttpsError("permission-denied", "You are not a group member.");
      }
      const currentKey = member.data().roleplayCharacter &&
        member.data().roleplayCharacter.key;
      if (currentKey !== characterKey) return;
      if (character.exists && character.data().reservedByUid === uid) {
        transaction.delete(characterRef);
      }
      // Repair a stale member pointer even if its reservation document was
      // already removed; never delete a reservation now owned by somebody else.
      transaction.update(memberRef, { roleplayCharacter: null });
    });
    return { ok: true };
  }

  async function recalculateInviteRanks(event) {
    const before = event.data && event.data.before ? event.data.before.data() : null;
    const invite = event.data && event.data.after ? event.data.after.data() : null;
    if (!invite || !before || !event.params ||
        before.usedAt || !invite.usedAt || !invite.usedByUid ||
        invite.rankAppliedAt || invite.usedByUid !== invite.toUid ||
        !validString(invite.invitedByUid, 128)) return null;
    const groupId = event.params.groupId;
    const uid = invite.invitedByUid;
    await db.runTransaction(async (transaction) => {
      const memberRef = memberPath(db, groupId, uid);
      const inviteRef = groupPath(db, groupId).collection("invites")
        .doc(event.params.inviteId);
      const [member, currentInvite] = await Promise.all([
        transaction.get(memberRef),
        transaction.get(inviteRef),
      ]);
      if (!member.exists || !currentInvite.exists ||
          currentInvite.data().rankAppliedAt || !currentInvite.data().usedAt) return;
      const count = (member.data().inviteCount || 0) + 1;
      transaction.update(memberRef, { inviteCount: count });
      transaction.update(inviteRef, {
        rankAppliedAt: FieldValue.serverTimestamp(),
      });
    });
    await applyAutoSeatRecalculation(db, FieldValue, groupId);
    return null;
  }

  async function onMemberMembershipChanged(event) {
    if (!event || !event.params || !event.params.groupId) return null;
    const before = event.data && event.data.before && event.data.before.exists
      ? event.data.before.data()
      : null;
    const after = event.data && event.data.after && event.data.after.exists
      ? event.data.after.data()
      : null;
    // Create or delete always recalculates.
    if (!before || !after) {
      await applyAutoSeatRecalculation(db, FieldValue, event.params.groupId);
      return null;
    }
    // Ignore seat-engine self writes (role/rankV2/seatSource/effectiveInviteCount).
    const relevantChanged =
      before.invitedBy !== after.invitedBy ||
      before.isManualRole !== after.isManualRole ||
      (before.inviteCount || 0) !== (after.inviteCount || 0);
    if (!relevantChanged) return null;
    await applyAutoSeatRecalculation(db, FieldValue, event.params.groupId);
    return null;
  }

  async function promoteGroup(request) {
    const uid = authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const nowMs = Date.now();
    const durationMs = GROUP_PROMOTE_DAYS * 24 * 60 * 60 * 1000;
    const result = await db.runTransaction(async (transaction) => {
      const groupRef = groupPath(db, groupId);
      const userRef = db.collection("users").doc(uid);
      const [groupSnap, userSnap] = await Promise.all([
        transaction.get(groupRef),
        transaction.get(userRef),
      ]);
      if (!groupSnap.exists) {
        throw new HttpsError("not-found", "Group not found.");
      }
      const group = groupSnap.data() || {};
      const founderId = group.founderId || group.createdBy;
      if (founderId !== uid) {
        throw new HttpsError(
          "permission-denied",
          "Only the founder can promote this group.",
        );
      }
      if (!userSnap.exists) {
        throw new HttpsError("not-found", "User not found.");
      }
      const user = userSnap.data() || {};
      const coins = Number(user.coinsBalance || 0);
      if (!Number.isFinite(coins) || coins < GROUP_PROMOTE_COST) {
        throw new HttpsError(
          "failed-precondition",
          "You do not have enough coins.",
        );
      }
      const currentExpiry = group.promotionExpiresAt &&
        typeof group.promotionExpiresAt.toMillis === "function"
        ? group.promotionExpiresAt.toMillis()
        : (group.promotionExpiresAt instanceof Date
          ? group.promotionExpiresAt.getTime()
          : (typeof group.promotionExpiresAt === "number"
            ? group.promotionExpiresAt
            : 0));
      const base = Math.max(nowMs, currentExpiry || 0);
      const expiresAt = new Date(base + durationMs);
      transaction.update(userRef, {
        coinsBalance: coins - GROUP_PROMOTE_COST,
        economyUpdatedAt: FieldValue.serverTimestamp(),
      });
      transaction.update(groupRef, {
        isPromoted: true,
        promotionExpiresAt: expiresAt,
        updatedAt: FieldValue.serverTimestamp(),
      });
      transaction.create(groupRef.collection("promotions").doc(), {
        founderId: uid,
        cost: GROUP_PROMOTE_COST,
        days: GROUP_PROMOTE_DAYS,
        createdAt: FieldValue.serverTimestamp(),
        expiresAt,
      });
      return { expiresAt: expiresAt.toISOString() };
    });
    return {
      ok: true,
      cost: GROUP_PROMOTE_COST,
      days: GROUP_PROMOTE_DAYS,
      promotionExpiresAt: result.expiresAt,
    };
  }

  // Master Spec 7.3: the anime a roleplay group is bound to is chosen from the
  // whole catalog, and the cast from the whole work. Both answers come from the
  // canonical server repository, so a phone that cannot reach an upstream
  // provider still resolves a real title and a real roster from cache.
  async function browseAnimeCatalog(request) {    authUid(request, HttpsError);
    if (!catalog) {
      throw new HttpsError("unavailable", "The anime catalog is temporarily unavailable.");
    }
    const input = request.data || {};
    const page = Math.min(20, Math.max(1, Number(input.page) || 1));
    const limit = Math.min(25, Math.max(1, Number(input.limit) || 25));
    const query = typeof input.query === "string" ? input.query.trim() : "";
    if (query) {
      const items = await catalog.searchAnime(query, { page, limit });
      return {
        items: items.map(catalog.animeToPublicSearchItem).filter(Boolean),
        page,
        hasNextPage: items.length === limit,
      };
    }
    const items = await catalog.browseAnime({
      kind: input.kind,
      page,
      limit,
      year: input.year,
      season: input.season,
      genre: input.genre,
      type: input.type,
    });
    return {
      items: items.map(catalog.animeToPublicSearchItem).filter(Boolean),
      page,
      hasNextPage: items.length === limit,
    };
  }

  // The roleplay roster. A linked anime answers with its whole family of
  // seasons, so a character who only shows up in a later season is still
  // selectable; an open group answers with the character catalog itself.
  async function requireRoleplayGroupMember(groupId, uid) {
    const groupRef = groupPath(db, groupId);
    const [group, member] = await Promise.all([
      groupRef.get(),
      memberPath(db, groupId, uid).get(),
    ]);
    if (!group.exists) throw new HttpsError("not-found", "Group not found.");
    if ((group.data() || {}).deletionPending === true) {
      throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
    }
    if (!member.exists) {
      throw new HttpsError("permission-denied", "You are not a group member.");
    }
    if (!ROLEPLAY_GROUP_TYPES.has((group.data() || {}).type)) {
      throw new HttpsError("failed-precondition", "This is not a roleplay group.");
    }
    return group.data() || {};
  }

  async function browseRoleplayCharacters(request) {
    const uid = authUid(request, HttpsError);
    if (!catalog) {
      throw new HttpsError("unavailable", "The character catalog is temporarily unavailable.");
    }
    const input = request.data || {};
    const groupId = typeof input.groupId === "string" ? input.groupId.trim() : "";
    if (groupId && !validString(groupId, 128)) {
      throw new HttpsError("invalid-argument", "groupId is invalid.");
    }
    const page = Math.min(20, Math.max(1, Number(input.page) || 1));
    const limit = Math.min(25, Math.max(1, Number(input.limit) || 25));
    const query = typeof input.query === "string" ? input.query.trim() : "";
    const animeId = typeof input.animeId === "string" ? input.animeId.trim() : "";
    if (groupId) {
      const groupData = await requireRoleplayGroupMember(groupId, uid);
      if (groupData.type === "animeRoleplay" && animeId !== groupData.animeId) {
        throw new HttpsError(
          "failed-precondition",
          "Character search must stay within the group's linked anime.",
        );
      }
      if (groupData.type === "openRoleplay" && animeId) {
        throw new HttpsError(
          "failed-precondition",
          "Open roleplay groups use the open character catalog.",
        );
      }
    }
    if (animeId) {
      return catalog.familyCharacters(animeId, { page, limit, query });
    }
    return catalog.searchRoleplayCharacters({ query, page, limit });
  }

  // The characters already taken in a group, so a picker can lock them without
  // revealing who holds them.
  async function reservedCharacterKeys(request) {
    authUid(request, HttpsError);
    const groupId = requireGroupId(request);
    const group = await groupPath(db, groupId).get();
    if (!group.exists) throw new HttpsError("not-found", "Group not found.");
    const data = group.data() || {};
    if (data.deletionPending === true) {
      throw new HttpsError("failed-precondition", "Group cleanup is in progress.");
    }
    if (!ROLEPLAY_GROUP_TYPES.has(data.type)) {
      throw new HttpsError("failed-precondition", "This is not a roleplay group.");
    }
    // The join picker needs to know which catalog IDs are unavailable before
    // the caller becomes a member. Return IDs only, never owner UIDs or profiles.
    const snapshot = await groupPath(db, groupId).collection("characters").get();
    return { reservedKeys: snapshot.docs.map((doc) => doc.id) };
  }

  // What the signed-in account may create. The wizard renders the member limit
  // from this answer, so the field can never offer a number the server would
  // silently reduce.
  async function createGroupEntitlements(request) {
    const uid = authUid(request, HttpsError);
    const snapshot = await db.collection("users").doc(uid).get();
    const userData = snapshot.exists ? snapshot.data() : {};
    return {
      maxMembers: entitledMaxMembers(userData),
      canCreateGroups: userData.groupsCreatedToday === undefined ||
        Number(userData.groupsCreatedToday) < 5,
    };
  }

  return {
    acceptJoinRequest,
    banMember: (request) => removeMember(request, true),
    browseAnimeCatalog,
    browseRoleplayCharacters,
    createGroupEntitlements,
    reservedCharacterKeys,
    changeRole,
    createInvite,
    createGroup,
    joinGroup,
    kickMember: (request) => removeMember(request, false),
    leaveGroup,
    prepareOwnershipTransfer,
    recalculateInviteRanks,
    onMemberMembershipChanged,
    rejectJoinRequest,
    releaseRoleplayCharacter,
    requestToJoin,
    reserveRoleplayCharacter,
    transferOwnership,
    unbanMember,
    updateGroupSettings,
    updateRolePermissions,
    promoteGroup,
    warnMember,
  };
}


function rankLabel(role) {
  const id = normalizeRole(role);
  return ({
    ronin: "RŌNIN",
    gokenin: "GOKENIN",
    samurai: "SAMURAI",
    hatamoto: "HATAMOTO",
    daimyo: "DAIMYŌ",
    shogun: "SHŌGUN",
    mikado: "MIKADO",
  })[id] || id;
}

function enqueueRankNotification(batch, db, FieldValue, {
  uid, groupId, type, title, body, publicInChat,
}) {
  const ref = db.collection("users").doc(uid).collection("notifications").doc();
  batch.set(ref, {
    type,
    title,
    body,
    groupId,
    createdAt: FieldValue.serverTimestamp(),
    readAt: null,
  });
  if (publicInChat && groupId) {
    const msgRef = db.collection("groups").doc(groupId).collection("messages").doc();
    batch.set(msgRef, {
      type: "system",
      text: body,
      senderId: "system",
      senderName: "Pubget",
      senderRole: "system",
      createdAt: FieldValue.serverTimestamp(),
    });
  }
}

async function applyAutoSeatRecalculation(db, FieldValue, groupId) {
  const groupRef = db.collection("groups").doc(groupId);
  const [membersSnap, bansSnap, groupSnap] = await Promise.all([
    groupRef.collection("members").get(),
    groupRef.collection("bans").get(),
    groupRef.get(),
  ]);
  if (!groupSnap.exists) return;
  const banned = new Set(bansSnap.docs.map((doc) => doc.id));
  const members = membersSnap.docs.map((doc) =>
    Object.assign({ uid: doc.id }, doc.data() || {}));
  const { assignments, vacantAuto, effectiveInvites } =
    computeAutoSeatAssignments(members, banned);

  const batch = db.batch();
  let writes = 0;
  for (const member of members) {
    const rank = memberRank(member);
    if (rank === "mikado" || rank === "shogun" || member.isManualRole === true) {
      const inviteCount = effectiveInvites[member.uid] || 0;
      if ((member.effectiveInviteCount || 0) !== inviteCount) {
        batch.update(groupRef.collection("members").doc(member.uid), {
          effectiveInviteCount: inviteCount,
        });
        writes += 1;
      }
      continue;
    }
    const desired = assignments[member.uid] || "ronin";
    const inviteCount = effectiveInvites[member.uid] || 0;
    if (desired === rank &&
        member.seatSource === (desired === "ronin" ? null : "auto") &&
        (member.effectiveInviteCount || 0) === inviteCount) {
      continue;
    }
    if (desired === rank && (member.effectiveInviteCount || 0) === inviteCount &&
        ((desired === "ronin" && !member.seatSource) ||
         (desired !== "ronin" && member.seatSource === "auto"))) {
      continue;
    }
    const from = rank;
    batch.update(groupRef.collection("members").doc(member.uid), {
      role: desired,
      rankV2: desired,
      seatSource: desired === "ronin" ? null : "auto",
      isManualRole: false,
      effectiveInviteCount: inviteCount,
      rankChangedAt: FieldValue.serverTimestamp(),
    });
    if (from !== desired) {
      const promote = ROLE_POSITIONS[desired] > ROLE_POSITIONS[from];
      batch.set(groupRef.collection("rankAudit").doc(), {
        type: promote ? "auto_promote" : "auto_demote",
        from,
        to: desired,
        targetUid: member.uid,
        byUid: "system",
        at: FieldValue.serverTimestamp(),
      });
      const label = rankLabel(desired);
      enqueueRankNotification(batch, db, FieldValue, {
        uid: member.uid,
        groupId,
        type: promote ? "rank_promoted" : "rank_demoted",
        title: promote ? `أصبحت ${label}` : `رتبتك الآن ${label}`,
        body: promote
          ? `🏯 أصبحت مبروك — رتبتك الجديدة ${label}`
          : `تم تحديث رتبتك إلى ${label}. واصل دعوة الأصدقاء لاستعادة مقعد أعلى.`,
        publicInChat: promote,
      });
    }
    writes += 1;
  }
  batch.set(groupRef.collection("seatState").doc("auto"), {
    vacantAuto,
    updatedAt: FieldValue.serverTimestamp(),
    migrationVersion: 2,
  }, { merge: true });
  writes += 1;
  if (writes > 0) await batch.commit();
}

module.exports = {
  CHARACTER_CATALOG,
  GROUP_PROMOTE_COST,
  GROUP_PROMOTE_DAYS,
  GROUP_TYPES,
  JOIN_POLICIES,
  ROLE_PERMISSIONS,
  ROLES,
  ROLE_POSITIONS,
  SEAT_CONFIG,
  applyAutoSeatRecalculation,
  computeAutoSeatAssignments: require("./pubgetRanks").computeAutoSeatAssignments,
  createGroupsDomain,
  entitledMaxMembers,
  resolveMaxMembers,
  groupInput,
  normalizeRole,
  parseCharacter,
};
