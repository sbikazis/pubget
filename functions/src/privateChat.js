"use strict";

// Private 1:1 chat callables.
//
// Reused from PROMPT 07 (groupChat.js): validString, validateMessage,
// MEDIA_TYPES, USER_MESSAGE_TYPES, message field layout, aggregate delivery
// receipts (deliveredBy/readBy + deliveredCount/readCount, batches of 50),
// media readiness check (status === ready, uploader owns the asset).
// Reused from PROMPT 05 (socialGraph.js): pairId / respectId length-prefixed
// identifiers, legacy `_` fallback with participant matching, FAN_THRESHOLD,
// block status on friendships.
// New here: Mutual-Fan-or-Friend gate on start (Master Spec §10.1: private chat
// requires a mutual fan relationship — I gave them 5+ AND they gave me 5+),
// whoCanMessageMe (related|friends), Block re-checked on every send,
// deterministic chatId = pairId(uid, other).

const {
  FAN_THRESHOLD,
  legacyPairId,
  legacyRespectId,
  matchesLegacyFriendship,
  matchesLegacyRespect,
  pairId,
  respectId,
  validUid,
} = require("./socialGraph");
const {
  EDIT_WINDOW_MS,
  MEDIA_TYPES,
  REPORT_REASONS,
  USER_MESSAGE_TYPES,
  expectedMediaType,
  mediaDimensions,
  replyPreviewFrom,
  timestampDate,
  validString,
  validateMessage,
} = require("./groupChat");

const { enqueueModerationCase } = require("./moderationQueue");
const { queueChatMediaCleanup } = require("./chatMediaCleanup");

const WHO_CAN_MESSAGE = new Set(["related", "friends"]);
const CHAT_ID_MAX = 320;

function requireAuth(request, HttpsError) {
  if (!request || !request.auth || !validUid(request.auth.uid)) {
    throw new HttpsError("unauthenticated", "Authentication is required.");
  }
  return request.auth.uid;
}

function chatRef(db, chatId) {
  return db.collection("privateChats").doc(chatId);
}

function messageRef(db, chatId, messageId) {
  return chatRef(db, chatId).collection("messages").doc(messageId);
}

function mediaRef(db, chatId, mediaId) {
  return chatRef(db, chatId).collection("media").doc(mediaId);
}

function messageIds(request, HttpsError) {
  const chatId = request.data && request.data.chatId;
  const messageId = request.data && request.data.messageId;
  if (!validString(chatId, CHAT_ID_MAX) || !validString(messageId, 128)) {
    throw new HttpsError("invalid-argument", "chatId and messageId are required.");
  }
  return { chatId: chatId.trim(), messageId: messageId.trim() };
}

function requireMessageIdBatch(request, HttpsError) {
  const chatId = request.data && request.data.chatId;
  const ids = request.data && request.data.messageIds;
  if (!validString(chatId, CHAT_ID_MAX) || !Array.isArray(ids) ||
      ids.length < 1 || ids.length > 50 ||
      ids.some((id) => !validString(id, 128))) {
    throw new HttpsError("invalid-argument", "Provide between 1 and 50 messageIds.");
  }
  return { chatId: chatId.trim(), messageIds: ids.map((id) => id.trim()) };
}

function participantIdsOf(data) {
  if (Array.isArray(data.participantIds) && data.participantIds.length === 2) {
    return data.participantIds;
  }
  return [data.userA, data.userB].filter(Boolean);
}

function isParticipant(data, uid) {
  return data.userA === uid || data.userB === uid ||
    participantIdsOf(data).includes(uid);
}

function otherParticipant(data, uid) {
  if (data.userA === uid) return data.userB;
  if (data.userB === uid) return data.userA;
  return participantIdsOf(data).find((id) => id !== uid);
}

function displayNameOf(user, uid) {
  if (user && validString(user.username, 80)) return user.username.trim();
  if (user && validString(user.displayName, 80)) return user.displayName.trim();
  return uid;
}

function assertAccountActive(snapshot, HttpsError) {
  const data = snapshot && snapshot.exists ? snapshot.data() || {} : {};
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

async function requireUsers(transaction, db, userIds, HttpsError) {
  const snapshots = await Promise.all(
    userIds.map((uid) => transaction.get(db.collection("users").doc(uid))),
  );
  if (snapshots.some((snapshot) => !snapshot.exists)) {
    throw new HttpsError("not-found", "One of the profiles no longer exists.");
  }
  snapshots.forEach((snapshot) => assertAccountActive(snapshot, HttpsError));
  return snapshots;
}

async function readFriendship(transaction, db, uid, otherUserId) {
  const [userA, userB] = [uid, otherUserId].sort();
  const [relation, legacy] = await Promise.all([
    transaction.get(db.collection("friendships").doc(pairId(uid, otherUserId))),
    transaction.get(
      db.collection("friendships").doc(legacyPairId(uid, otherUserId)),
    ),
  ]);
  const matchingLegacy = legacy.exists &&
      matchesLegacyFriendship(legacy.data(), userA, userB)
    ? legacy
    : null;
  return relation.exists ? relation : matchingLegacy;
}

async function respectValue(transaction, db, fromUserId, toUserId) {
  const [canonical, legacy] = await Promise.all([
    transaction.get(
      db.collection("respects").doc(respectId(fromUserId, toUserId)),
    ),
    transaction.get(
      db.collection("respects").doc(legacyRespectId(fromUserId, toUserId)),
    ),
  ]);
  if (canonical.exists && Number.isInteger(canonical.data().value)) {
    return canonical.data().value;
  }
  const matchingLegacy = legacy.exists &&
      matchesLegacyRespect(legacy.data(), fromUserId, toUserId)
    ? legacy
    : null;
  if (matchingLegacy && Number.isInteger(matchingLegacy.data().value)) {
    return matchingLegacy.data().value;
  }
  return 0;
}

async function isFanMutual(transaction, db, uid, otherUserId) {
  const [forward, reverse] = await Promise.all([
    respectValue(transaction, db, uid, otherUserId),
    respectValue(transaction, db, otherUserId, uid),
  ]);
  return forward >= FAN_THRESHOLD && reverse >= FAN_THRESHOLD;
}

async function relationshipState(transaction, db, uid, otherUserId) {
  const friendship = await readFriendship(transaction, db, uid, otherUserId);
  const status = friendship && friendship.exists
    ? friendship.data().status
    : null;
  const blocked = status === "blocked";
  const friend = status === "accepted";
  const fan = await isFanMutual(transaction, db, uid, otherUserId);
  return { friendship, blocked, friend, fan };
}

function assertNotBlocked(state, HttpsError) {
  if (state.blocked) {
    throw new HttpsError(
      "permission-denied",
      "Messaging is unavailable for a blocked relationship.",
    );
  }
}

function messagingPolicy(recipient) {
  return recipient && WHO_CAN_MESSAGE.has(recipient.whoCanMessageMe)
    ? recipient.whoCanMessageMe
    : "related";
}

function assertMessagingPolicy(state, recipient, HttpsError) {
  if (messagingPolicy(recipient) === "friends" && !state.friend) {
    throw new HttpsError(
      "permission-denied",
      "This user only accepts messages from Friends.",
    );
  }
}

function assertCanStartChat(state, recipient, HttpsError) {
  assertNotBlocked(state, HttpsError);
  if (!state.friend && !state.fan) {
    throw new HttpsError(
      "permission-denied",
      "A Mutual Fan or Friend relationship is required to start a private chat.",
    );
  }
  assertMessagingPolicy(state, recipient, HttpsError);
}

function assertCanSend(state, recipient, HttpsError) {
  assertNotBlocked(state, HttpsError);
  assertMessagingPolicy(state, recipient, HttpsError);
}

async function requireParticipantChat(transaction, db, chatId, uid, HttpsError) {
  const [snapshot, account] = await Promise.all([
    transaction.get(chatRef(db, chatId)),
    transaction.get(db.collection("users").doc(uid)),
  ]);
  if (!snapshot.exists) {
    throw new HttpsError("not-found", "Chat not found.");
  }
  assertAccountActive(account, HttpsError);
  const data = snapshot.data() || {};
  if (!isParticipant(data, uid)) {
    throw new HttpsError("permission-denied", "You are not a participant.");
  }
  return { snapshot, data };
}

function previewText(data) {
  return data.type === "text"
    ? data.text.trim().slice(0, 80)
    : `[${data.type}]`;
}

function createPrivateChat({ db, FieldValue, HttpsError }) {
  async function startPrivateChat(request) {
    const uid = requireAuth(request, HttpsError);
    const otherUserId = request.data && request.data.otherUserId;
    if (!validUid(otherUserId)) {
      throw new HttpsError("invalid-argument", "otherUserId is invalid.");
    }
    if (uid === otherUserId.trim()) {
      throw new HttpsError("invalid-argument", "You cannot message yourself.");
    }
    const targetId = otherUserId.trim();
    const chatId = pairId(uid, targetId);
    const [userA, userB] = [uid, targetId].sort();
    const ref = chatRef(db, chatId);
    let created = false;

    await db.runTransaction(async (transaction) => {
      const users = await requireUsers(transaction, db, [uid, targetId], HttpsError);
      const state = await relationshipState(transaction, db, uid, targetId);
      const recipient = users[1].data() || {};
      assertCanStartChat(state, recipient, HttpsError);
      const existing = await transaction.get(ref);
      if (existing.exists) {
        const hiddenFor = (existing.data() || {}).hiddenFor || {};
        if (hiddenFor[uid]) {
          transaction.update(ref, { [`hiddenFor.${uid}`]: FieldValue.delete() });
        }
        return;
      }
      const caller = users[0].data() || {};
      transaction.create(ref, {
        participantIds: [userA, userB],
        userA,
        userB,
        lastMessageAt: FieldValue.serverTimestamp(),
        lastMessageText: "",
        lastMessageSenderId: "",
        createdAt: FieldValue.serverTimestamp(),
        hiddenFor: {},
        participants: {
          [uid]: {
            displayName: displayNameOf(caller, uid),
            avatarUrl: typeof caller.avatarUrl === "string" ? caller.avatarUrl : "",
            lastReadAt: FieldValue.serverTimestamp(),
          },
          [targetId]: {
            displayName: displayNameOf(recipient, targetId),
            avatarUrl: typeof recipient.avatarUrl === "string"
              ? recipient.avatarUrl
              : "",
            lastReadAt: null,
          },
        },
      });
      created = true;
    });
    return { ok: true, chatId, created };
  }

  async function sendPrivateMessage(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageId } = messageIds(request, HttpsError);
    const data = request.data || {};
    validateMessage(data, HttpsError);
    const ref = messageRef(db, chatId, messageId);
    let response;
    await db.runTransaction(async (transaction) => {
      // A retry after a committed send must be acknowledged even if the
      // relationship or recipient policy changed after the response was lost.
      // The authenticated sender check prevents cross-user message disclosure;
      // this branch performs no write and cannot bypass policy for new sends.
      const existing = await transaction.get(ref);
      if (existing.exists) {
        if (existing.data().senderId !== uid) {
          throw new HttpsError("already-exists", "messageId is already in use.");
        }
        response = existing.data();
        return;
      }

      const { data: chat } = await requireParticipantChat(
        transaction, db, chatId, uid, HttpsError,
      );
      const otherUserId = otherParticipant(chat, uid);
      if (!validUid(otherUserId)) {
        throw new HttpsError("failed-precondition", "Chat participants are invalid.");
      }
      const state = await relationshipState(transaction, db, uid, otherUserId);
      const users = await requireUsers(
        transaction, db, [uid, otherUserId], HttpsError,
      );
      assertCanSend(state, users[1].data() || {}, HttpsError);
      let replyPreview = null;
      if (data.replyToMessageId !== undefined && data.replyToMessageId !== null) {
        if (!validString(data.replyToMessageId, 128)) {
          throw new HttpsError("invalid-argument", "replyToMessageId is invalid.");
        }
        const reply = await transaction.get(
          messageRef(db, chatId, data.replyToMessageId),
        );
        if (!reply.exists) {
          throw new HttpsError("not-found", "Reply target not found.");
        }
        // Without this the recipient got a reply bubble with an empty quote.
        replyPreview = replyPreviewFrom(reply.data());
      }
      let media = null;
      if (MEDIA_TYPES.has(data.type)) {
        const mediaSnapshot = await transaction.get(
          mediaRef(db, chatId, data.mediaId),
        );
        media = mediaSnapshot.exists ? mediaSnapshot.data() : null;
        const expectedType = expectedMediaType(data.type);
        if (!media || media.status !== "ready" ||
            media.uploaderId !== uid || media.mediaType !== expectedType ||
            !validString(media.originalPath, 1024)) {
          throw new HttpsError(
            "failed-precondition",
            "Media must finish processing and belong to the sender.",
          );
        }
        // Images need a medium rendition for the bubble and a thumbnail;
        // videos need a thumbnail; audio (private voice notes) has neither.
        if (expectedType === "image" &&
            (!validString(media.thumbnailPath, 1024) ||
             !validString(media.mediumPath, 1024))) {
          throw new HttpsError(
            "failed-precondition",
            "Media must finish processing and belong to the sender.",
          );
        }
      }
      const sender = users[0].data() || {};
      const message = {
        senderId: uid,
        senderName: displayNameOf(sender, uid),
        senderAvatar: typeof sender.avatarUrl === "string" ? sender.avatarUrl : "",
        senderRole: "",
        type: data.type,
        text: data.type === "text" ? data.text.trim()
          : data.type === "file" ? (media.fileName || "File") : null,
        mediaId: MEDIA_TYPES.has(data.type) ? data.mediaId : null,
        mediaUrl: media ? (media.mediumPath || media.originalPath) : null,
        thumbnailUrl: media ? media.thumbnailPath : null,
        mediaWidth: mediaDimensions(media).width,
        mediaHeight: mediaDimensions(media).height,
        replyToMessageId: data.replyToMessageId || null,
        replyPreview,
        createdAt: FieldValue.serverTimestamp(),
        editedAt: null,
        deletedAt: null,
        pinnedAt: null,
        reactions: {},
        reactionUsers: {},
        recipientCount: 1,
        deliveredCount: 0,
        readCount: 0,
        deliveredBy: {},
        readBy: {},
      };
      transaction.create(ref, message);
      const chatUpdate = {
        lastMessageAt: FieldValue.serverTimestamp(),
        lastMessageText: previewText(data),
        lastMessageId: messageId,
        lastMessageSenderId: uid,
        [`hiddenFor.${uid}`]: FieldValue.delete(),
        [`hiddenFor.${otherUserId}`]: FieldValue.delete(),
      };
      transaction.update(chatRef(db, chatId), chatUpdate);
      response = message;
    });
    const createdAt = timestampDate(response && response.createdAt);
    return {
      ok: true,
      messageId,
      message: {
        ...response,
        // Preserve the persisted server timestamp on retries. A newly-created
        // serverTimestamp sentinel may not resolve until the transaction commits.
        createdAt: createdAt ? createdAt.toISOString() : new Date().toISOString(),
      },
    };
  }

  async function deleteMessage(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageId } = messageIds(request, HttpsError);
    const ref = messageRef(db, chatId, messageId);
    await db.runTransaction(async (transaction) => {
      // Firestore requires every read before any write, so the chat snapshot is
      // taken up front and reused after the message is tombstoned.
      const { data: chatData } = await requireParticipantChat(
        transaction, db, chatId, uid, HttpsError,
      );
      const message = await transaction.get(ref);
      if (!message.exists) throw new HttpsError("not-found", "Message not found.");
      const current = message.data() || {};
      if (current.senderId !== uid) {
        throw new HttpsError("permission-denied", "You cannot delete this message.");
      }
      if (current.deletedAt) return;
      const mediaSnapshot = current.mediaId
        ? await transaction.get(mediaRef(db, chatId, current.mediaId))
        : null;
      const media = mediaSnapshot?.exists ? mediaSnapshot.data() || {} : null;
      if (media) {
        queueChatMediaCleanup({
          transaction, db, FieldValue,
          scopeType: "privateChats", scopeId: chatId,
          mediaId: current.mediaId, media,
        });
      }
      transaction.update(ref, {
        text: null,
        mediaId: null,
        mediaUrl: null,
        thumbnailUrl: null,
        mediaWidth: null,
        mediaHeight: null,
        deletedAt: FieldValue.serverTimestamp(),
      });
      // Keep the conversation list preview truthful: deleting the newest
      // message used to leave the old text in the chat row.
      if (chatData.lastMessageId === messageId) {
        transaction.update(chatRef(db, chatId), {
          lastMessageText: "[deleted]",
        });
      }
    });
    return { ok: true };
  }

  async function editMessage(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageId } = messageIds(request, HttpsError);
    const text = request.data && request.data.text;
    if (!validString(text, 4000)) {
      throw new HttpsError("invalid-argument", "Text must be between 1 and 4000 characters.");
    }
    const ref = messageRef(db, chatId, messageId);
    await db.runTransaction(async (transaction) => {
      // Reads first: Firestore rejects a read after a write in a transaction.
      const { data: chatData } = await requireParticipantChat(
        transaction, db, chatId, uid, HttpsError,
      );
      const message = await transaction.get(ref);
      if (!message.exists) throw new HttpsError("not-found", "Message not found.");
      const current = message.data() || {};
      if (current.senderId !== uid || current.type !== "text" || current.deletedAt) {
        throw new HttpsError("permission-denied", "This message cannot be edited.");
      }
      const createdAt = timestampDate(current.createdAt);
      if (!createdAt || Date.now() - createdAt.getTime() > EDIT_WINDOW_MS) {
        throw new HttpsError(
          "failed-precondition",
          "Messages can only be edited within 15 minutes.",
        );
      }
      transaction.update(ref, {
        text: text.trim(),
        editedAt: FieldValue.serverTimestamp(),
      });
      // Keep the conversation list preview truthful.
      if (chatData.lastMessageId === messageId) {
        transaction.update(chatRef(db, chatId), {
          lastMessageText: text.trim().slice(0, 80),
        });
      }
    });
    // Read back after the commit so the client gets the server's `editedAt`
    // and the original `createdAt`, which keeps message ordering stable.
    const current = await ref.get();
    return { ok: true, message: current.data() };
  }

  async function pinMessage(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageId } = messageIds(request, HttpsError);
    const pinned = request.data ? request.data.pinned === true : false;
    await db.runTransaction(async (transaction) => {
      await requireParticipantChat(transaction, db, chatId, uid, HttpsError);
      const ref = messageRef(db, chatId, messageId);
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists || (snapshot.data() || {}).deletedAt) {
        throw new HttpsError("not-found", "Message not found.");
      }
      // A 1:1 has no moderator, so the sender is the only one who may pin.
      if (snapshot.data().senderId !== uid) {
        throw new HttpsError(
          "permission-denied",
          "You can only pin messages you sent.",
        );
      }
      transaction.update(ref, {
        pinnedAt: pinned ? FieldValue.serverTimestamp() : null,
      });
    });
    return { ok: true };
  }

  async function addReaction(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageId } = messageIds(request, HttpsError);
    const reaction = request.data && request.data.reaction;
    if (!validString(reaction, 16)) {
      throw new HttpsError("invalid-argument", "Reaction is invalid.");
    }
    await db.runTransaction(async (transaction) => {
      await requireParticipantChat(transaction, db, chatId, uid, HttpsError);
      const ref = messageRef(db, chatId, messageId);
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists || (snapshot.data() || {}).deletedAt) {
        throw new HttpsError("not-found", "Message not found.");
      }
      const message = snapshot.data() || {};
      const reactionUsers = { ...(message.reactionUsers || {}) };
      const users = { ...(reactionUsers[reaction] || {}) };
      const reactions = { ...(message.reactions || {}) };
      if (users[uid]) {
        delete users[uid];
      } else {
        users[uid] = true;
      }
      reactionUsers[reaction] = users;
      reactions[reaction] = Object.keys(users).length;
      transaction.update(ref, { reactions, reactionUsers });
    });
    return { ok: true };
  }

  async function reportMessage(request) {
    const reporterId = requireAuth(request, HttpsError);
    const chatId = request.data && request.data.chatId;
    const messageId = request.data && request.data.messageId;
    const reason = REPORT_REASONS.includes(request.data && request.data.reason)
      ? request.data.reason
      : null;
    const details = typeof (request.data && request.data.details) === "string"
      ? request.data.details.trim().slice(0, 500)
      : "";
    if (!validString(chatId, CHAT_ID_MAX) || !validString(messageId, 128) || !reason) {
      throw new HttpsError(
        "invalid-argument",
        "A structured report reason is required.",
      );
    }
    const chatSnap = await chatRef(db, chatId.trim()).get();
    if (!chatSnap.exists) throw new HttpsError("not-found", "Chat not found.");
    const chat = chatSnap.data() || {};
    const participants = Array.isArray(chat.participantIds)
      ? chat.participantIds
      : [chat.userA, chat.userB].filter(Boolean);
    if (!participants.includes(reporterId)) {
      throw new HttpsError("permission-denied", "You are not a chat participant.");
    }
    const messageSnap = await messageRef(db, chatId.trim(), messageId.trim()).get();
    if (!messageSnap.exists) throw new HttpsError("not-found", "Message not found.");
    if (messageSnap.data().deletedAt) {
      throw new HttpsError(
        "failed-precondition",
        "Deleted messages cannot be reported.",
      );
    }
    if (messageSnap.data().senderId === reporterId) {
      throw new HttpsError("failed-precondition", "You cannot report your own message.");
    }
    const reportId = `${messageId.trim()}_${reporterId}`;
    const reportRef = chatRef(db, chatId.trim())
      .collection("messageReports").doc(reportId);
    await db.runTransaction(async (transaction) => {
      const existing = await transaction.get(reportRef);
      if (existing.exists) return;
      transaction.create(reportRef, {
        reporterId,
        messageId: messageId.trim(),
        reason,
        details,
        status: "open",
        createdAt: FieldValue.serverTimestamp(),
      });
    });

    // Phase 10 — private-message reports join the same queue. Without this a
    // report about harassment in DMs was recorded somewhere no moderator could
    // reach, which is the worst place for it to be.
    await enqueueModerationCase({
      db,
      FieldValue,
      type: "privateMessage",
      targetId: messageId.trim(),
      targetParentId: chatId.trim(),
      reporterId,
      creatorId: messageSnap.data().senderId || null,
      reason,
      details: details || null,
      sourcePath: `privateChats/${chatId.trim()}/messageReports/${reportId}`,
    });

    return { ok: true, reportId };
  }

  async function markMessagesRead(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageIds: ids } = requireMessageIdBatch(request, HttpsError);
    await db.runTransaction(async (transaction) => {
      await requireParticipantChat(transaction, db, chatId, uid, HttpsError);
      const refs = ids.map((id) => messageRef(db, chatId, id));
      const snapshots = await Promise.all(refs.map((item) => transaction.get(item)));
      snapshots.forEach((snapshot, index) => {
        if (!snapshot.exists) return;
        const message = snapshot.data() || {};
        if (message.senderId === uid || message.deletedAt) return;
        const deliveredBy = { ...(message.deliveredBy || {}), [uid]: true };
        const readBy = { ...(message.readBy || {}), [uid]: true };
        transaction.update(refs[index], {
          deliveredBy,
          readBy,
          deliveredCount: Object.keys(deliveredBy).length,
          readCount: Object.keys(readBy).length,
        });
      });
      transaction.update(chatRef(db, chatId), {
        [`participants.${uid}.lastReadAt`]: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true };
  }

  async function markMessagesDelivered(request) {
    const uid = requireAuth(request, HttpsError);
    const { chatId, messageIds: ids } = requireMessageIdBatch(request, HttpsError);
    await db.runTransaction(async (transaction) => {
      await requireParticipantChat(transaction, db, chatId, uid, HttpsError);
      const refs = ids.map((id) => messageRef(db, chatId, id));
      const snapshots = await Promise.all(refs.map((item) => transaction.get(item)));
      snapshots.forEach((snapshot, index) => {
        if (!snapshot.exists) return;
        const message = snapshot.data() || {};
        if (message.senderId === uid || message.deletedAt ||
            (message.deliveredBy && message.deliveredBy[uid])) return;
        const deliveredBy = { ...(message.deliveredBy || {}), [uid]: true };
        transaction.update(refs[index], {
          deliveredBy,
          deliveredCount: Object.keys(deliveredBy).length,
        });
      });
    });
    return { ok: true };
  }

  async function deleteChat(request) {
    const uid = requireAuth(request, HttpsError);
    const chatId = request.data && request.data.chatId;
    if (!validString(chatId, CHAT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "chatId is required.");
    }
    await db.runTransaction(async (transaction) => {
      await requireParticipantChat(transaction, db, chatId.trim(), uid, HttpsError);
      transaction.update(chatRef(db, chatId.trim()), {
        [`hiddenFor.${uid}`]: true,
      });
    });
    return { ok: true };
  }

  return {
    startPrivateChat,
    sendPrivateMessage,
    deleteMessage,
    editMessage,
    pinMessage,
    addReaction,
    reportMessage,
    markMessagesRead,
    markMessagesDelivered,
    deleteChat,
  };
}

module.exports = {
  CHAT_ID_MAX,
  createPrivateChat,
  privateChatId: pairId,
};
