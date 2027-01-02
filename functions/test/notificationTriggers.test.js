"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const { createNotificationTriggers } = require("../src/notificationTriggers");

function snapshot(value) {
  return { exists: value !== undefined, data: () => value };
}

function createDb(seed = {}, failingPaths = new Set()) {
  const values = new Map(Object.entries(seed));
  function collectionReference(prefix) {
    return {
      doc: (id) => reference(prefix + "/" + id),
      async get() {
        const docs = [...values.entries()]
          .filter(([path]) => path.startsWith(prefix + "/") &&
            path.slice(prefix.length + 1).indexOf("/") === -1)
          .map(([path, value]) => ({
            id: path.slice(prefix.length + 1),
            exists: true,
            data: () => value,
          }));
        return { docs, empty: docs.length === 0 };
      },
    };
  }
  function reference(path) {
    return {
      async get() {
        if (failingPaths.has(path)) throw new Error("simulated Firestore read failure");
        return snapshot(values.get(path));
      },
      collection(name) {
        return collectionReference(path + "/" + name);
      },
    };
  }
  return {
    collection(name) {
      return collectionReference(name);
    },
    values,
  };
}

function setup(seed = {}, failingPaths = new Set()) {
  const db = createDb(seed, failingPaths);
  const calls = [];
  const builder = {
    async build(value) {
      calls.push(value);
      return { created: value.recipientIds.length };
    },
  };
  return { db, calls, triggers: createNotificationTriggers({ db, builder }) };
}

function pairId(a, b) {
  const [first, second] = [a, b].sort();
  return first.length + ":" + first + second.length + ":" + second;
}

test("group and private message notifications respect per-conversation mutes", async () => {
  const mutedGroup = setup({
    "groups/g1": { name: "Group One" },
    "groups/g1/members/alice": { uid: "alice" },
    "groups/g1/members/bob": { uid: "bob" },
    "users/alice": { username: "Alice" },
    "users/bob/mutedChats/groups_g1": {
      scopeType: "groups", scopeId: "g1", muted: true,
    },
  });
  await mutedGroup.triggers.groupMessage({
    params: { groupId: "g1", messageId: "m1" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  });
  assert.equal(mutedGroup.calls.length, 0);

  const privateChat = setup({
    "privateChats/c1": { participantIds: ["alice", "bob"] },
    "users/alice": { username: "Alice" },
    "users/bob": { username: "Bob" },
    "users/bob/mutedChats/privateChats_c1": {
      scopeType: "privateChats", scopeId: "c1", muted: true,
    },
  });
  await privateChat.triggers.privateMessage({
    params: { chatId: "c1", messageId: "m2" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  });
  assert.equal(privateChat.calls.length, 0);
});

test("unmuted private recipients still receive message notifications", async () => {
  const { triggers, calls } = setup({
    "privateChats/c1": { participantIds: ["alice", "bob"] },
    "users/alice": { username: "Alice" },
    "users/bob": { username: "Bob" },
  });
  await triggers.privateMessage({
    params: { chatId: "c1", messageId: "m3" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].recipientIds, ["bob"]);
});

test("Kirari like creates a notification for the creator, not the liker", async () => {
  const { triggers, calls } = setup({
    "kirari/reel-1": {
      creatorId: "creator", status: "published", moderationStatus: "approved",
    },
  });
  await triggers.kirariLike({
    id: "event-like-1",
    params: { reelId: "reel-1", actionId: "fan_like" },
    data: { data: () => ({ uid: "fan", kind: "like" }) },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].recipientIds, ["creator"]);
  assert.equal(calls[0].type, "kirari_like");
  assert.equal(calls[0].actorId, "fan");
  assert.equal(calls[0].destination, "/reel/reel-1");
});

test("Kirari likes do not notify the creator when the actor is muted or blocked", async () => {
  const blocked = setup({
    "kirari/reel-1": {
      creatorId: "creator", status: "published", moderationStatus: "approved",
    },
    ["friendships/" + pairId("creator", "fan")]: { status: "blocked" },
  });
  await blocked.triggers.kirariLike({
    id: "event-like-blocked",
    params: { reelId: "reel-1", actionId: "fan_like" },
    data: { data: () => ({ uid: "fan", kind: "like" }) },
  });
  assert.equal(blocked.calls.length, 0);

  const muted = setup({
    "kirari/reel-1": {
      creatorId: "creator", status: "published", moderationStatus: "approved",
    },
    "users/creator/kirariMutedCreators/fan": { creatorId: "fan" },
  });
  await muted.triggers.kirariLike({
    id: "event-like-muted",
    params: { reelId: "reel-1", actionId: "fan_like" },
    data: { data: () => ({ uid: "fan", kind: "like" }) },
  });
  assert.equal(muted.calls.length, 0);
});

test("Kirari comment replies notify the reel creator and parent comment author", async () => {
  const { triggers, calls } = setup({
    "kirari/reel-1": {
      creatorId: "creator", status: "published", moderationStatus: "approved",
    },
    "kirari/reel-1/comments/parent-1": {
      authorId: "parentAuthor", status: "published",
    },
  });
  await triggers.kirariComment({
    params: { reelId: "reel-1", commentId: "reply-1" },
    data: { data: () => ({
      authorId: "replyAuthor", parentId: "parent-1",
      text: "Thanks for replying", status: "published",
    }) },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].recipientIds.sort(), ["creator", "parentAuthor"]);
  assert.equal(calls[0].type, "kirari_comment_reply");
  assert.deepEqual(calls[0].metadata, {
    commentId: "reply-1", parentId: "parent-1",
  });
});

test("Respect notifications are emitted for changed positive values only", async () => {
  const { triggers, calls } = setup();
  await triggers.respectReceived({
    id: "respect-event-1",
    params: { respectId: "fan_creator" },
    data: {
      before: snapshot({ fromUserId: "fan", toUserId: "creator", value: 5 }),
      after: snapshot({ fromUserId: "fan", toUserId: "creator", value: 6 }),
    },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].recipientIds, ["creator"]);
  assert.equal(calls[0].metadata.value, 6);
  assert.match(calls[0].id, /respect-event-1$/);

  await triggers.respectReceived({
    id: "respect-event-2",
    params: { respectId: "fan_creator" },
    data: {
      before: snapshot({ fromUserId: "fan", toUserId: "creator", value: 6 }),
      after: snapshot({ fromUserId: "fan", toUserId: "creator", value: 6 }),
    },
  });
  assert.equal(calls.length, 1);
});


test("Kirari comment likes notify the comment author, not the liker", async () => {
  const { triggers, calls } = setup({
    "kirari/reel-1": {
      creatorId: "creator", status: "published", moderationStatus: "approved",
    },
    "kirari/reel-1/comments/comment-1": {
      authorId: "commentAuthor", status: "published",
    },
  });
  await triggers.kirariCommentLike({
    id: "comment-like-event",
    params: { reelId: "reel-1", commentId: "comment-1", uid: "fan" },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].recipientIds, ["commentAuthor"]);
  assert.equal(calls[0].type, "kirari_comment_like");
  assert.equal(calls[0].actorId, "fan");
});


test("group messages are ignored unless the sender is a current group member", async () => {
  const { triggers, calls } = setup({
    "groups/g1": { name: "Group One" },
    "groups/g1/members/bob": { uid: "bob" },
    "users/alice": { username: "Alice" },
  });
  await triggers.groupMessage({
    params: { groupId: "g1", messageId: "outsider-message" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  });
  assert.equal(calls.length, 0);
});

test("private messages are ignored unless the sender is a chat participant", async () => {
  const { triggers, calls } = setup({
    "privateChats/c1": { participantIds: ["bob", "carol"] },
    "users/alice": { username: "Alice" },
  });
  await triggers.privateMessage({
    params: { chatId: "c1", messageId: "outsider-message" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  });
  assert.equal(calls.length, 0);
});

test("friend request recipients must come from the friendship participant set", async () => {
  const { triggers, calls } = setup();
  await triggers.friendRequest({
    params: { friendshipId: "f1" },
    data: { data: () => ({
      status: "pending",
      requestedBy: "attacker",
      userIds: ["victim", "other-user"],
    }) },
  });
  assert.equal(calls.length, 0);
});


test("group rank audit events notify only the affected member", async () => {
  const { triggers, calls } = setup({
    "groups/g1": { name: "The Guild" },
  });
  await triggers.groupRankAudit({
    id: "rank-audit-1",
    params: { groupId: "g1", auditId: "rank-audit-1" },
    data: { data: () => ({
      type: "manual_assign",
      from: "ronin",
      to: "samurai",
      targetUid: "member-1",
      byUid: "moderator-1",
    }) },
  });
  assert.equal(calls.length, 1);
  assert.deepEqual(calls[0].recipientIds, ["member-1"]);
  assert.equal(calls[0].type, "rank_promoted");
  assert.equal(calls[0].actorId, "moderator-1");
  assert.equal(calls[0].targetId, "g1");
});


test("mute lookup failures fail closed instead of notifying muted recipients", async () => {
  const { triggers, calls } = setup({
    "groups/g1": { name: "Group One" },
    "groups/g1/members/alice": { uid: "alice" },
    "groups/g1/members/bob": { uid: "bob" },
    "users/alice": { username: "Alice" },
  }, new Set(["users/bob/mutedChats/groups_g1"]));
  await assert.rejects(() => triggers.groupMessage({
    params: { groupId: "g1", messageId: "m-fail-closed" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  }), /simulated Firestore read failure/);
  assert.equal(calls.length, 0);
});


test("private messages do not notify a recipient after either side blocks the sender", async () => {
  const { triggers, calls } = setup({
    "privateChats/c1": { participantIds: ["alice", "bob"] },
    "users/alice": { username: "Alice" },
    "users/bob": { username: "Bob" },
    ["friendships/" + pairId("alice", "bob")]: { status: "blocked" },
  });
  await triggers.privateMessage({
    params: { chatId: "c1", messageId: "m-blocked" },
    data: { data: () => ({ senderId: "alice", type: "text", text: "hello" }) },
  });
  assert.equal(calls.length, 0);
});


test("Kirari appeal resolution notifies only the owner with a deterministic event id", async () => {
  const { triggers, calls } = setup();
  const event = {
    id: "appeal-resolution-event-1",
    params: { appealId: "reel-1_creator" },
    data: {
      before: { data: () => ({ status: "pending" }) },
      after: { data: () => ({
        status: "approved",
        uid: "creator",
        reelId: "reel-1",
        resolvedBy: "moderator",
        reviewNote: "Reviewed and restored",
      }) },
    },
  };
  await triggers.kirariAppealResolved(event);
  await triggers.kirariAppealResolved(event);
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0].recipientIds, ["creator"]);
  assert.equal(calls[0].type, "kirari_appeal_approved");
  assert.equal(calls[0].destination, "/reel/reel-1");
  assert.equal(calls[0].id, calls[1].id);
});

test("Kirari moderation status changes notify the creator but ignore unchanged states", async () => {
  const { triggers, calls } = setup();
  const event = {
    id: "moderation-event-1",
    params: { reelId: "reel-1" },
    data: {
      before: { data: () => ({ moderationStatus: "approved" }) },
      after: { data: () => ({
        moderationStatus: "restricted",
        moderationReason: "Policy review",
        creatorId: "creator",
      }) },
    },
  };
  await triggers.kirariModerationChanged(event);
  await triggers.kirariModerationChanged({
    ...event,
    id: "moderation-event-2",
    data: {
      before: { data: () => ({ moderationStatus: "restricted" }) },
      after: { data: () => ({ moderationStatus: "restricted", creatorId: "creator" }) },
    },
  });
  await triggers.kirariModerationChanged({
    ...event,
    id: "moderation-event-3",
    data: {
      before: { data: () => ({ moderationStatus: "review_pending" }) },
      after: { data: () => ({ moderationStatus: "approved", creatorId: "creator" }) },
    },
  });
  await triggers.kirariModerationChanged({
    ...event,
    id: "moderation-event-4",
    data: {
      before: { data: () => ({ moderationStatus: "restricted" }) },
      after: { data: () => ({
        moderationStatus: "approved",
        moderationResolutionSource: "appeal",
        creatorId: "creator",
      }) },
    },
  });
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0].recipientIds, ["creator"]);
  assert.equal(calls[0].type, "kirari_moderation_update");
  assert.equal(calls[0].destination, "/notifications");
  assert.equal(calls[1].body, "Your video was approved.");
});

test("Kirari comment and audio moderation changes notify only their owner", async () => {
  const { triggers, calls } = setup();
  await triggers.kirariCommentModerationChanged({
    id: "comment-moderation-1",
    params: { reelId: "reel-1", commentId: "comment-1" },
    data: {
      before: { data: () => ({ status: "published", moderationStatus: "approved" }) },
      after: { data: () => ({
        status: "removed",
        moderationStatus: "removed",
        authorId: "comment-author",
      }) },
    },
  });
  await triggers.kirariAudioModerationChanged({
    id: "audio-moderation-1",
    params: { audioId: "audio-1" },
    data: {
      before: { data: () => ({ status: "approved" }) },
      after: { data: () => ({
        status: "review_pending",
        creatorId: "audio-creator",
      }) },
    },
  });
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0].recipientIds, ["comment-author"]);
  assert.deepEqual(calls[1].recipientIds, ["audio-creator"]);
  assert.equal(calls[0].type, "kirari_moderation_update");
  assert.equal(calls[1].type, "kirari_moderation_update");
  assert.equal(calls[0].destination, "/notifications");
  assert.equal(calls[1].destination, "/notifications");
});

test("Kirari comment mentions notify eligible mentioned users without duplicating the creator alert", async () => {
  const { triggers, calls } = setup({
    "kirari/reel-1": {
      creatorId: "creator",
      status: "published",
      moderationStatus: "approved",
    },
  });
  await triggers.kirariComment({
    params: { reelId: "reel-1", commentId: "comment-1" },
    data: {
      data: () => ({
        status: "published",
        authorId: "commenter",
        text: "Nice edit",
        mentions: ["mentioned-user", "creator", "commenter"],
      }),
    },
  });
  assert.equal(calls.length, 2);
  assert.deepEqual(calls[0].recipientIds, ["creator"]);
  assert.deepEqual(calls[1].recipientIds, ["mentioned-user"]);
  assert.equal(calls[1].type, "kirari_mention");
  assert.equal(calls[1].destination, "/reel/reel-1");
});
