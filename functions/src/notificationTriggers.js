"use strict";

function createNotificationTriggers({ db, builder }) {
  async function filterConversationMuted(recipientIds, scopeType, scopeId) {
    const now = Date.now();
    const checks = await Promise.all(recipientIds.map(async (uid) => {
      const snapshot = await db.collection("users").doc(uid)
        .collection("mutedChats").doc(`${scopeType}_${scopeId}`)
        .get();
      if (!snapshot.exists) return uid;
      const data = snapshot.data() || {};
      if (data.muted !== true) return uid;
      const until = data.mutedUntil;
      const untilMs = until && typeof until.toMillis === "function"
        ? until.toMillis()
        : until instanceof Date ? until.getTime() : null;
      return untilMs !== null && untilMs <= now ? uid : null;
    }));
    return checks.filter(Boolean);
  }

  async function groupMessage(event) {
    const message = event.data && event.data.data();
    if (!message || !message.senderId || message.type === "system") return;
    const groupId = event.params.groupId;
    const messageId = event.params.messageId;
    const groupRef = db.collection("groups").doc(groupId);
    const [group, members, sender] = await Promise.all([
      groupRef.get(),
      groupRef.collection("members").get(),
      db.collection("users").doc(message.senderId).get(),
    ]);
    if (!group.exists || !sender.exists) return;
    const memberIds = new Set(members.docs.map((doc) => doc.id));
    // A forged or stale message document must not notify users unless its
    // sender is an actual current member of the target group.
    if (!memberIds.has(message.senderId)) return;
    const recipientIds = [...memberIds]
      .filter((uid) => uid !== message.senderId && uid !== "system");
    if (!recipientIds.length) return;
    const allowedRecipients = await filterConversationMuted(
      recipientIds, "groups", groupId,
    );
    if (!allowedRecipients.length) return;
    const senderName = sender.data()?.username || "شخص ما";
    const groupName = group.data()?.name || "مجموعة";
    const body = typeof message.text === "string" && message.text.trim()
      ? `${senderName}: ${message.text.trim().slice(0, 240)}`
      : `${senderName}: رسالة جديدة`;
    return builder.build({
      id: `group_message_${groupId}_${messageId}`,
      recipientIds: allowedRecipients,
      type: "group_message",
      actorId: message.senderId,
      targetId: groupId,
      action: "message_created",
      destination: `/group-chat?groupId=${encodeURIComponent(groupId)}`,
      metadata: { messageId },
      groupKey: `group_message_${groupId}`,
      title: groupName,
      body,
    });
  }

  async function joinRequest(event) {
    const before = event.data && event.data.before && event.data.before.data();
    const request = event.data && event.data.after && event.data.after.data();
    if (!request || request.status !== "pending" ||
        before && before.status === "pending") {
      return;
    }
    const groupId = event.params.groupId;
    const group = await db.collection("groups").doc(groupId).get();
    if (!group.exists) return;
    const ownerId = group.data()?.founderId || group.data()?.ownerId;
    const requesterId = request.userId || request.uid;
    if (!ownerId || !requesterId || requesterId === ownerId) return;
    return builder.build({
      id: `join_request_${event.id}`,
      recipientIds: [ownerId],
      type: "join_request",
      actorId: requesterId,
      targetId: groupId,
      action: "join_requested",
      destination: `/group-requests?groupId=${encodeURIComponent(groupId)}`,
      metadata: { requestId: event.params.requestId },
      groupKey: `join_request_${groupId}`,
      title: group.data()?.name || "مجموعة",
      body: "لديك طلب انضمام جديد",
    });
  }

  async function friendRequest(event) {
    const data = event.data && event.data.data();
    if (!data || data.status !== "pending" || !data.requestedBy) return;
    const participants = [...new Set(
      (Array.isArray(data.userIds) ? data.userIds : [data.userA, data.userB])
        .filter((uid) => typeof uid === "string" && uid.length > 0),
    )];
    // Never trust requestedBy/recipient fields unless they belong to the
    // friendship document's own participant set.
    if (!participants.includes(data.requestedBy)) return;
    const recipientIds = participants.filter((uid) => uid !== data.requestedBy);
    if (!recipientIds.length) return;
    return builder.build({
      id: `friend_request_${event.params.friendshipId}`,
      recipientIds,
      type: "friend_request",
      actorId: data.requestedBy,
      targetId: event.params.friendshipId,
      action: "friend_requested",
      destination: "/friend-requests",
      metadata: {},
      groupKey: `friend_request_${event.params.friendshipId}`,
      body: "لديك طلب صداقة جديد",
    });
  }

  async function joinDecision(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!before || !after || before.status === after.status ||
        !["accepted", "rejected"].includes(after.status)) {
      return;
    }
    const groupId = event.params.groupId;
    const recipientId = after.userId || after.uid || event.params.requestId;
    const group = await db.collection("groups").doc(groupId).get();
    if (!group.exists || !recipientId) return;
    const accepted = after.status === "accepted";
    return builder.build({
      id: `join_decision_${event.id}`,
      recipientIds: [recipientId],
      type: accepted ? "request_accepted" : "request_rejected",
      actorId: after.decidedBy || null,
      targetId: groupId,
      action: accepted ? "join_accepted" : "join_rejected",
      destination: `/group?groupId=${encodeURIComponent(groupId)}`,
      metadata: { requestId: event.params.requestId },
      groupKey: `join_decision_${groupId}`,
      title: group.data()?.name || "مجموعة",
      body: accepted ? "تم قبول طلب انضمامك" : "تم رفض طلب انضمامك",
    });
  }

  async function privateMessage(event) {
    const message = event.data && event.data.data();
    if (!message || !message.senderId || message.deletedAt ||
        message.type === "system") {
      return;
    }
    const chatId = event.params.chatId;
    const messageId = event.params.messageId;
    const chat = await db.collection("privateChats").doc(chatId).get();
    if (!chat.exists) return;
    const data = chat.data() || {};
    const participants = Array.isArray(data.participantIds)
      ? data.participantIds
      : [data.userA, data.userB];
    if (!participants.includes(message.senderId)) return;
    const recipientIds = [...new Set(participants)].filter(
      (uid) => uid && uid !== message.senderId,
    );
    if (!recipientIds.length) return;
    // A message may have been committed just before a block was applied.
    // Re-check the current relationship before notifying either participant;
    // lookup failures propagate so the event is retried instead of leaking a
    // notification across a newly blocked relationship.
    const unblockedRecipients = [];
    for (const recipientId of recipientIds) {
      if (!(await isBlockedPair(message.senderId, recipientId))) {
        unblockedRecipients.push(recipientId);
      }
    }
    if (!unblockedRecipients.length) return;
    const allowedRecipients = await filterConversationMuted(
      unblockedRecipients, "privateChats", chatId,
    );
    if (!allowedRecipients.length) return;
    const sender = await db.collection("users").doc(message.senderId).get();
    const senderName = (sender.exists && sender.data()?.username) ||
      message.senderName ||
      "شخص ما";
    const body = typeof message.text === "string" && message.text.trim()
      ? message.text.trim().slice(0, 240)
      : "رسالة خاصة جديدة";
    return builder.build({
      id: `private_message_${chatId}_${messageId}`,
      recipientIds: allowedRecipients,
      type: "private_message",
      actorId: message.senderId,
      targetId: chatId,
      action: "message_created",
      destination: `/private-chat?chatId=${encodeURIComponent(chatId)}`,
      metadata: { messageId },
      groupKey: `private_message_${chatId}`,
      title: senderName,
      body,
    });
  }

  function friendshipDocumentId(first, second) {
    const [userA, userB] = [first, second].sort();
    return userA.length + ":" + userA + userB.length + ":" + userB;
  }

  async function isBlockedPair(first, second) {
    if (!first || !second || first === second) return false;
    const relation = await db.collection("friendships")
      .doc(friendshipDocumentId(first, second)).get();
    return Boolean(relation.exists && relation.data()?.status === "blocked");
  }

  async function isMuted(recipientId, actorId) {
    const muted = await db.collection("users").doc(recipientId)
      .collection("kirariMutedCreators").doc(actorId).get();
    return Boolean(muted.exists);
  }

  async function respectReceived(event) {
    const after = event.data && event.data.after && event.data.after.data();
    const before = event.data && event.data.before && event.data.before.data();
    if (!after || !after.toUserId || !after.fromUserId ||
        after.fromUserId === after.toUserId ||
        !(Number(after.value) > 0) ||
        (before && before.value === after.value)) return;
    if (await isBlockedPair(after.fromUserId, after.toUserId)) return;
    return builder.build({
      id: "respect_received_" + event.params.respectId + "_" + event.id,
      recipientIds: [after.toUserId],
      type: "respect_received",
      actorId: after.fromUserId,
      targetId: after.toUserId,
      action: "respect_received",
      destination: "/profile?uid=" + encodeURIComponent(after.fromUserId),
      metadata: { value: after.value },
      groupKey: "respect_received_" + after.toUserId,
      pushWorthy: true,
      body: "تلقيت Respect جديدًا",
    });
  }

  async function friendAccepted(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!before || !after || before.status === after.status ||
        after.status !== "accepted" || !after.requestedBy) {
      return;
    }
    const participants = after.userIds || [after.userA, after.userB];
    const accepterId = participants.find((uid) =>
      uid && uid !== after.requestedBy);
    if (!accepterId) return;
    return builder.build({
      id: `friend_accepted_${event.params.friendshipId}`,
      recipientIds: [after.requestedBy],
      type: "friend_accepted",
      actorId: accepterId,
      targetId: event.params.friendshipId,
      action: "friend_accepted",
      destination: `/profile?uid=${encodeURIComponent(accepterId)}`,
      metadata: {},
      groupKey: `friend_accepted_${event.params.friendshipId}`,
      pushWorthy: true,
      title: "Pubget",
      body: "تم قبول طلب الصداقة",
    });
  }

  async function filterKirariMentionRecipients(candidateIds, actorId, creatorId) {
    const ids = [...new Set((Array.isArray(candidateIds) ? candidateIds : [])
      .filter((uid) => typeof uid === "string" && uid.length > 0 &&
        uid !== actorId && uid !== creatorId))];
    const checks = await Promise.all(ids.map(async (uid) => {
      const [blockedAuthor, mutedAuthor, blockedCreator, mutedCreator] = await Promise.all([
        isBlockedPair(uid, actorId),
        isMuted(uid, actorId),
        creatorId && creatorId !== actorId
          ? isBlockedPair(uid, creatorId) : Promise.resolve(false),
        creatorId && creatorId !== actorId
          ? isMuted(uid, creatorId) : Promise.resolve(false),
      ]);
      return !blockedAuthor && !mutedAuthor && !blockedCreator && !mutedCreator
        ? uid : null;
    }));
    return checks.filter(Boolean);
  }

  async function kirariPublished(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!after || after.status !== "published" ||
        after.moderationStatus !== "approved" ||
        (before && before.status === "published" &&
          before.moderationStatus === "approved")) return;
    const reelId = event.params.reelId;
    const creatorId = after.creatorId;
    if (!creatorId) return;
    const followerQuery = db.collection("respects")
      .where("toUserId", "==", creatorId)
      .where("value", ">=", 5);
    let followerPage = await followerQuery.limit(200).get();
    const followerDocs = [...(followerPage.docs || [])];
    while ((followerPage.docs || []).length === 200) {
      followerPage = await followerQuery
        .startAfter(followerPage.docs[followerPage.docs.length - 1])
        .limit(200).get();
      followerDocs.push(...(followerPage.docs || []));
    }
    let recipientIds = [...new Set(followerDocs
      .map((doc) => doc.data()?.fromUserId)
      .filter((uid) => uid && uid !== creatorId))];
    if (recipientIds.length) {
      const [muted, creatorBlocksA, creatorBlocksB] = await Promise.all([
        db.collectionGroup("kirariMutedCreators").where("creatorId", "==", creatorId).get(),
        db.collection("friendships").where("userA", "==", creatorId).get(),
        db.collection("friendships").where("userB", "==", creatorId).get(),
      ]);
      const excluded = new Set([
        ...(muted.docs || []).map((doc) => doc.ref.parent.parent?.id).filter(Boolean),
        ...(creatorBlocksA.docs || []).filter((doc) => doc.data()?.status === "blocked").map((doc) => doc.data()?.userB),
        ...(creatorBlocksB.docs || []).filter((doc) => doc.data()?.status === "blocked").map((doc) => doc.data()?.userA),
      ]);
      recipientIds = recipientIds.filter((uid) => !excluded.has(uid));
      const blockedByRecipient = await Promise.all(recipientIds.map(async (fanId) => {
        const [userA, userB] = [creatorId, fanId].sort();
        const pairId = userA.length + ":" + userA + userB.length + ":" + userB;
        const pair = await db.collection("friendships").doc(pairId).get();
        return pair.exists && pair.data()?.status === "blocked" ? fanId : null;
      }));
      const blockedIds = new Set(blockedByRecipient.filter(Boolean));
      recipientIds = recipientIds.filter((uid) => !blockedIds.has(uid));
      if (recipientIds.length) {
        await builder.build({
          id: "kirari_published_" + reelId, recipientIds, type: "kirari_published",
          actorId: creatorId, targetId: reelId, action: "reel_published",
          destination: "/reel/" + encodeURIComponent(reelId),
          metadata: { audioId: after.audioId || null }, groupKey: "kirari_creator_" + creatorId,
          pushWorthy: false, title: "Kirari", body: String(after.caption || "New video").slice(0, 180),
        });
      }
    }
    const mentionRecipients = (await filterKirariMentionRecipients(
      after.mentions, creatorId, creatorId,
    )).filter((uid) => !recipientIds.includes(uid));
    if (mentionRecipients.length) {
      return builder.build({
        id: "kirari_reel_mention_" + reelId,
        recipientIds: mentionRecipients,
        type: "kirari_mention",
        actorId: creatorId,
        targetId: reelId,
        action: "reel_mention",
        destination: "/reel/" + encodeURIComponent(reelId),
        metadata: { reelId },
        groupKey: null,
        pushWorthy: false,
        title: "Kirari mention",
        body: "A creator mentioned you in a video.",
      });
    }
  }

  async function kirariComment(event) {
    const comment = event.data && event.data.data();
    if (!comment || comment.status !== "published" || !comment.authorId) return;
    const reelId = event.params.reelId;
    const reel = await db.collection("kirari").doc(reelId).get();
    if (!reel.exists || reel.data()?.status !== "published" ||
        reel.data()?.moderationStatus !== "approved") return;
    const creatorId = reel.data()?.creatorId;
    const recipients = new Set();
    if (creatorId) recipients.add(creatorId);
    if (comment.parentId) {
      const parent = await db.collection("kirari").doc(reelId)
        .collection("comments").doc(comment.parentId).get();
      if (parent.exists && parent.data()?.status === "published" &&
          parent.data()?.authorId) recipients.add(parent.data().authorId);
    }
    recipients.delete(comment.authorId);
    const allowed = [];
    for (const recipientId of recipients) {
      const [blockedAuthor, mutedAuthor, blockedCreator] = await Promise.all([
        isBlockedPair(recipientId, comment.authorId),
        isMuted(recipientId, comment.authorId),
        creatorId && creatorId !== comment.authorId
          ? isBlockedPair(recipientId, creatorId) : Promise.resolve(false),
      ]);
      if (!blockedAuthor && !mutedAuthor && !blockedCreator) allowed.push(recipientId);
    }
    if (allowed.length) {
      await builder.build({
        id: "kirari_comment_" + event.params.commentId,
        recipientIds: allowed,
        type: comment.parentId ? "kirari_comment_reply" : "kirari_comment",
        actorId: comment.authorId, targetId: reelId,
        action: comment.parentId ? "comment_replied" : "comment_created",
        destination: "/reel/" + encodeURIComponent(reelId),
        metadata: { commentId: event.params.commentId, parentId: comment.parentId || null },
        groupKey: "kirari_comments_" + reelId,
        pushWorthy: false, title: comment.parentId ? "New reply" : "New comment",
        body: comment.stickerKey
          ? "Sent a sticker"
          : String(comment.text || "Someone commented on your video").slice(0, 180),
      });
    }
    const mentionRecipients = (await filterKirariMentionRecipients(
      comment.mentions, comment.authorId, creatorId,
    )).filter((uid) => !allowed.includes(uid));
    if (mentionRecipients.length) {
      return builder.build({
        id: "kirari_comment_mention_" + event.params.commentId,
        recipientIds: mentionRecipients,
        type: "kirari_mention",
        actorId: comment.authorId,
        targetId: reelId,
        action: "comment_mention",
        destination: "/reel/" + encodeURIComponent(reelId),
        metadata: { reelId, commentId: event.params.commentId },
        groupKey: null,
        pushWorthy: false,
        title: "Kirari mention",
        body: "Someone mentioned you in a comment.",
      });
    }
  }

  async function kirariLike(event) {
    const actionData = event.data && event.data.data();
    if (!actionData || actionData.kind !== "like" || !actionData.uid) return;
    const reelId = event.params.reelId;
    const reel = await db.collection("kirari").doc(reelId).get();
    if (!reel.exists || reel.data()?.status !== "published" ||
        reel.data()?.moderationStatus !== "approved") return;
    const creatorId = reel.data()?.creatorId;
    const actorId = actionData.uid;
    if (!creatorId || creatorId === actorId) return;
    const [blocked, muted] = await Promise.all([
      isBlockedPair(creatorId, actorId),
      isMuted(creatorId, actorId),
    ]);
    if (blocked || muted) return;
    return builder.build({
      id: "kirari_like_" + reelId + "_" + event.id,
      recipientIds: [creatorId],
      type: "kirari_like",
      actorId,
      targetId: reelId,
      action: "reel_liked",
      destination: "/reel/" + encodeURIComponent(reelId),
      metadata: { actionId: event.params.actionId },
      groupKey: "kirari_likes_" + reelId,
      pushWorthy: false,
      title: "Kirari",
      body: "Someone liked your video",
    });
  }

  async function kirariCommentLike(event) {
    const reel = await db.collection("kirari").doc(event.params.reelId).get();
    if (!reel.exists || reel.data()?.status !== "published" ||
        reel.data()?.moderationStatus !== "approved") return;
    const comment = await db.collection("kirari").doc(event.params.reelId)
      .collection("comments").doc(event.params.commentId).get();
    if (!comment.exists || comment.data()?.status !== "published") return;
    const recipientId = comment.data()?.authorId;
    const actorId = event.params.uid;
    if (!recipientId || !actorId || recipientId === actorId) return;
    const [blocked, muted] = await Promise.all([
      isBlockedPair(recipientId, actorId),
      isMuted(recipientId, actorId),
    ]);
    if (blocked || muted) return;
    return builder.build({
      id: "kirari_comment_like_" + event.params.reelId + "_" +
        event.params.commentId + "_" + event.id,
      recipientIds: [recipientId],
      type: "kirari_comment_like",
      actorId,
      targetId: event.params.reelId,
      action: "comment_liked",
      destination: "/reel/" + encodeURIComponent(event.params.reelId),
      metadata: { commentId: event.params.commentId },
      groupKey: "kirari_comment_likes_" + event.params.commentId,
      pushWorthy: false,
      title: "Kirari",
      body: "Someone liked your comment",
    });
  }

  async function kirariAppealResolved(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!before || before.status !== "pending" ||
        !after || !["approved", "rejected"].includes(after.status) ||
        !after.uid || !after.reelId || !event.id) return;
    return builder.build({
      id: `kirari_appeal_${event.params.appealId}_${event.id}`,
      recipientIds: [after.uid],
      type: after.status === "approved"
        ? "kirari_appeal_approved" : "kirari_appeal_rejected",
      actorId: after.resolvedBy || null,
      targetId: after.reelId,
      action: "appeal_resolved",
      destination: "/reel/" + encodeURIComponent(after.reelId),
      metadata: {
        reelId: after.reelId,
        decision: after.status,
        reviewNote: String(after.reviewNote || "").slice(0, 500),
      },
      groupKey: null,
      pushWorthy: false,
      title: "Kirari moderation update",
      body: after.status === "approved"
        ? "Your appeal was approved."
        : "Your appeal was reviewed.",
    });
  }

  async function kirariModerationChanged(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!before || !after || !event.id || !after.creatorId ||
        before.moderationStatus === after.moderationStatus ||
        after.moderationResolutionSource === "appeal") return;
    const state = after.moderationStatus;
    if (!["review_pending", "approved", "rejected", "restricted", "removed"].includes(state)) return;
    return builder.build({
      id: `kirari_moderation_${event.params.reelId}_${event.id}`,
      recipientIds: [after.creatorId],
      type: "kirari_moderation_update",
      actorId: after.moderationReviewedBy || after.moderatedBy || null,
      targetId: event.params.reelId,
      action: "moderation_status_changed",
      destination: "/notifications",
      metadata: {
        reelId: event.params.reelId,
        moderationStatus: state,
        reason: String(after.moderationReason || "").slice(0, 500),
      },
      groupKey: null,
      pushWorthy: false,
      title: "Kirari moderation update",
      body: state === "review_pending"
        ? "Your video is awaiting moderation review."
        : state === "approved"
          ? "Your video was approved."
          : state === "restricted"
            ? "Your video has restricted visibility."
            : state === "removed"
              ? "Your video was removed after moderation review."
              : "Your video did not pass moderation review.",
    });
  }

  async function kirariCommentModerationChanged(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!before || !after || !event.id || !after.authorId ||
        (before.status === after.status &&
          before.moderationStatus === after.moderationStatus)) return;
    const state = after.moderationStatus || after.status;
    if (!["review_pending", "rejected", "restricted", "removed"].includes(state)) return;
    return builder.build({
      id: `kirari_comment_moderation_${event.params.reelId}_${event.params.commentId}_${event.id}`,
      recipientIds: [after.authorId],
      type: "kirari_moderation_update",
      actorId: after.moderatedBy || after.reviewedBy || null,
      targetId: event.params.reelId,
      action: "moderation_status_changed",
      destination: "/notifications",
      metadata: {
        reelId: event.params.reelId,
        commentId: event.params.commentId,
        moderationStatus: state,
      },
      groupKey: null,
      pushWorthy: false,
      title: "Kirari moderation update",
      body: "A comment you posted has a moderation update.",
    });
  }

  async function kirariAudioModerationChanged(event) {
    const before = event.data && event.data.before.data();
    const after = event.data && event.data.after.data();
    if (!before || !after || !event.id || !after.creatorId ||
        before.status === after.status) return;
    if (!["review_pending", "removed", "rejected", "restricted"].includes(after.status)) return;
    return builder.build({
      id: `kirari_audio_moderation_${event.params.audioId}_${event.id}`,
      recipientIds: [after.creatorId],
      type: "kirari_moderation_update",
      actorId: after.moderatedBy || after.reviewedBy || null,
      targetId: event.params.audioId,
      action: "moderation_status_changed",
      destination: "/notifications",
      metadata: {
        audioId: event.params.audioId,
        moderationStatus: after.status,
      },
      groupKey: null,
      pushWorthy: false,
      title: "Kirari moderation update",
      body: "Your audio track has a moderation update.",
    });
  }

  async function groupRankAudit(event) {
    const audit = event.data && event.data.data();
    if (!audit || !audit.targetUid || !audit.type ||
        audit.type === "manual_assign" && audit.from === audit.to) return;
    const rankOrder = ["ronin", "gokenin", "samurai", "hatamoto", "daimyo", "shogun", "mikado"];
    const fromRank = rankOrder.indexOf(String(audit.from || ""));
    const toRank = rankOrder.indexOf(String(audit.to || ""));
    const promoted = audit.type === "auto_promote" ||
      (audit.type === "manual_assign" && toRank > fromRank);
    const notificationType = audit.type === "warning" ? "member_warning" :
      audit.type === "auto_demote" || audit.type === "manual_assign" && !promoted
        ? "rank_demoted" : "rank_promoted";
    if (!["warning", "manual_assign", "auto_promote", "auto_demote"].includes(audit.type)) return;
    const groupId = event.params.groupId;
    const group = await db.collection("groups").doc(groupId).get();
    if (!group.exists) return;
    const groupName = group.data()?.name || "مجموعة";
    const body = audit.type === "warning"
      ? String(audit.reason || "تلقيت تحذيراً من إدارة المجموعة").slice(0, 240)
      : audit.type === "auto_demote"
        ? `تم تحديث رتبتك إلى ${String(audit.to || "")} في مجموعة ${groupName}.`
        : `تم تحديث رتبتك إلى ${String(audit.to || "")} في مجموعة ${groupName}.`;
    return builder.build({
      id: `group_rank_${event.id}`,
      recipientIds: [audit.targetUid],
      type: notificationType,
      actorId: audit.byUid || null,
      targetId: groupId,
      action: audit.type === "warning" ? "member_warned" : "rank_changed",
      destination: `/group?groupId=${encodeURIComponent(groupId)}`,
      metadata: {
        groupId,
        groupName,
        from: audit.from || null,
        to: audit.to || null,
        reason: audit.reason || null,
      },
      title: audit.type === "warning"
        ? "تحذير من إدارة المجموعة"
        : promoted ? "تم تحديث رتبتك" : "تحديث رتبتك",
      body,
    });
  }

  return {
    groupRankAudit,
    kirariPublished,
    kirariComment,
    kirariLike,
    kirariCommentLike,
    kirariAppealResolved,
    kirariModerationChanged,
    kirariCommentModerationChanged,
    kirariAudioModerationChanged,
    groupMessage,
    privateMessage,
    joinRequest,
    joinDecision,
    friendRequest,
    friendAccepted,
    respectReceived,
  };
}

module.exports = { createNotificationTriggers };