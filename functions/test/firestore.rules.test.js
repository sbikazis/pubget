/*
 * Run with the Firestore emulator after installing firebase/rules-unit-testing
 * as a development dependency in the functions workspace. package.json is
 * intentionally not changed by this security-rules change.
 */
const fs = require("fs");
const path = require("path");
const assert = require("node:assert/strict");
const test = require("node:test");
const {
  initializeTestEnvironment,
  assertFails,
  assertSucceeds,
} = require("@firebase/rules-unit-testing");
const { serverTimestamp, Timestamp } = require("firebase/firestore");

let env;
const rules = fs.readFileSync(path.join(__dirname, "..", "..", "firestore.rules"), "utf8");
const db = (uid, claims) => env.authenticatedContext(uid, claims).firestore();

async function seedUsername(uid, username) {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc(`usernames/${username}`).set({
      uid,
      normalized: username,
    });
  });
}

test.before(async () => {
  env = await initializeTestEnvironment({
    projectId: "demo-pubget-security",
    firestore: { host: "127.0.0.1", port: 8080, rules },
  });
});

test("active account restrictions revoke direct group and private conversation reads", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("users/bob").update({
      moderationState: "restricted",
      restrictedUntil: Timestamp.fromMillis(Date.now() + 60_000),
    });
    await admin.doc("groups/g1/messages/m1").set({
      senderId: "alice", type: "text", text: "private group content",
    });
    await admin.doc("privateChats/c1/messages/m1").set({
      senderId: "alice", type: "text", text: "private chat content",
    });
  });
  // Public group metadata remains discoverable; private group content does not.
  await assertSucceeds(db("bob").doc("groups/g1").get());
  await assertFails(db("bob").doc("groups/g1/messages/m1").get());
  await assertFails(db("bob").doc("privateChats/c1").get());
  await assertFails(db("bob").doc("privateChats/c1/messages/m1").get());
  await assertSucceeds(db("bob").doc("users/bob").get());
});

test.beforeEach(async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("users/alice").set({
      username: "Alice", coinsBalance: 10, subscriptionType: "free",
      customMaxMembersLimit: 0,
    });
    await admin.doc("users/bob").set({
      username: "Bob", coinsBalance: 10, subscriptionType: "free",
      customMaxMembersLimit: 0,
    });
    await admin.doc("users/charlie").set({ username: "Charlie", coinsBalance: 10 });
    await admin.doc("public_profiles/alice").set({
      uid: "alice", id: "alice", username: "Alice", avatarUrl: "",
      isPremium: false, totalRespect: 2,
    });
    await admin.doc("groups/g1").set({
      founderId: "alice", name: "G", membersCount: 2, maxMembers: 100,
    });
    await admin.doc("groups/g1/members/alice").set({
      uid: "alice", userId: "alice", groupId: "g1", role: "founder", displayName: "Alice",
      realUserName: "Alice", realUserImageUrl: "", isPremium: false,
    });
    await admin.doc("groups/g1/members/bob").set({
      uid: "bob", userId: "bob", groupId: "g1", role: "member", displayName: "Bob",
      realUserName: "Bob", realUserImageUrl: "", isPremium: false,
    });
    await admin.doc("mafia_games/m1").set({
      groupId: "g1", status: "NIGHT", currentPhase: "NIGHT", currentNight: 1,
      currentDay: 1, playersCount: 2, maxPlayers: 8,
    });
    await admin.doc("mafia_games/m1/players/alice").set({
      userId: "alice", username: "Alice", avatar: "", isAlive: true, hasLeft: false,
      canVote: true, canSpeak: true,
    });
    await admin.doc("mafia_games/m1/players/bob").set({
      userId: "bob", username: "Bob", avatar: "", isAlive: true, hasLeft: false,
      canVote: true, canSpeak: true,
    });
    await admin.doc("mafia_games/m1/players/alice/private/data").set({ role: "mafia" });
    await admin.doc("mafia_games/m1/players/bob/private/data").set({ role: "citizen" });
    await admin.doc("mafia_history/h1").set({
      gameId: "h1", winner: "citizens", durationSeconds: 60, version: "classic",
      players: ["alice", "bob"],
      playerDetails: [
        { userId: "alice", role: "citizen", team: "citizens", won: true },
        { userId: "bob", role: "mafia", team: "mafias", won: false },
      ],
    });
    await admin.doc("privateChats/c1").set({
      userA: "alice", userB: "bob", participantIds: ["alice", "bob"],
      lastMessageAt: new Date(), lastMessageText: "", lastMessageSenderId: "",
    });
    await admin.doc("events/e1").set({
      creatorId: "alice", groupId: "g1", type: "poll", title: "Vote",
      status: "active", participantsCount: 1, responsesCount: 0,
    });
    await admin.doc("events/e-draft").set({
      creatorId: "alice", groupId: "g1", type: "poll", title: "Draft",
      status: "draft",
    });
    await admin.doc("events/e1/responses/bob").set({
      userId: "bob", eventId: "e1", responseData: { optionId: "opt-1" },
    });
    await admin.doc("events/e-global").set({
      creatorId: "alice", scope: "global", groupId: null, type: "poll",
      title: "Global", status: "ACTIVE", participantsCount: 1, responsesCount: 0,
    });
    await admin.doc("events/e-global/responses/bob").set({
      userId: "bob", eventId: "e-global", responseData: { optionId: "opt-1" },
    });
    await admin.doc("events/e-ended").set({
      creatorId: "alice", scope: "global", groupId: null, type: "poll",
      title: "Ended global", status: "ENDED", participantsCount: 1, responsesCount: 1,
    });
    await admin.doc("events/e-archived").set({
      creatorId: "alice", scope: "global", groupId: null, type: "poll",
      title: "Archived global", status: "ARCHIVED", participantsCount: 0, responsesCount: 0,
    });
    await admin.doc("events/e-ended/responses/bob").set({
      userId: "bob", eventId: "e-ended", responseData: { optionId: "opt-1" },
    });
    await admin.doc("events/e-multi").set({
      creatorId: "alice", scope: "multiGroup", groupId: null,
      groupIds: ["g1", "g2"], type: "poll", title: "Multi",
      status: "ACTIVE", participantsCount: 1, responsesCount: 0,
    });
    // Multi-group membership is proven loop-free through the participants
    // subcollection (the app writes it after groupMember() passes).
    await admin.doc("events/e-multi/participants/bob").set({
      userId: "bob", eventId: "e-multi",
    });
    await admin.doc("events/e-multi/participants/charlie").set({
      userId: "charlie", eventId: "e-multi",
    });
    await admin.doc("groups/g2").set({ founderId: "charlie", name: "G2" });
    await admin.doc("groups/g2/members/charlie").set({
      role: "founder", userId: "charlie",
    });
    await admin.doc("events/e-ended/comments/c1").set({
      userId: "bob", text: "Nice", createdAt: new Date(),
    });
    await admin.doc("games/game1").set({
      creatorId: "alice", groupId: "g1", type: "guessCharacter", title: "Guess",
      status: "waiting", participantsCount: 1,
    });
    await admin.doc("games/game-draft").set({
      creatorId: "alice", groupId: "g1", type: "guessCharacter", title: "Draft",
      status: "draft",
    });
    await admin.doc("games/game1/participants/alice").set({
      userId: "alice", gameId: "game1", status: "active",
    });
    await admin.doc("games/game1/participants/bob").set({
      userId: "bob", gameId: "game1", status: "active", score: 1,
    });
    await admin.doc("games/game1/actions/a1").set({
      playerId: "bob", actionType: "guess", payload: { value: "Luffy" },
    });
    await admin.doc("games/game1/secret/round").set({
      roundNumber: 1, correctId: "luffy", correctName: "Monkey D. Luffy",
    });
    await admin.doc("games/game1/private/alice").set({
      note: "alice-only",
    });
    await admin.doc("game_history/game1").set({
      gameId: "game1", type: "guessCharacter", groupId: "g1",
      participants: ["alice", "bob"],
      result: { kind: "guessCharacter", winnerIds: ["alice"], scores: { alice: 1, bob: 0 } },
      endedAt: new Date(),
    });
    await admin.doc("user_achievements/alice/items/first_game_win").set({
      achievementId: "first_game_win", title: "First Victory",
    });
    await admin.doc("fanWorks/fw-public").set({
      creatorId: "alice", type: "drawing", title: "Public drawing",
      status: "published", moderationStatus: "approved", visibility: "public",
      likesCount: 2, bookmarksCount: 1, reportsCount: 0, commentsCount: 1,
    });
    await admin.doc("fanWorks/fw-draft").set({
      creatorId: "alice", type: "story", title: "Secret draft",
      status: "draft", moderationStatus: "pending", visibility: "unpublished",
    });
    await admin.doc("fanWorks/fw-rejected").set({
      creatorId: "alice", type: "other", title: "Rejected",
      status: "published", moderationStatus: "rejected", visibility: "public",
    });
    await admin.doc("fanWorks/fw-private-published").set({
      creatorId: "alice", type: "drawing", title: "Private approved work",
      status: "published", moderationStatus: "approved", visibility: "private",
    });
    await admin.doc("fanWorks/fw-private-published/revisions/r1").set({
      revision: 1, title: "Private revision",
    });
    await admin.doc("fanWorks/fw-private-published/comments/c1").set({
      authorId: "alice", text: "Private comment",
    });
    await admin.doc("fanWorks/fw-public/likes/bob").set({
      userId: "bob", createdAt: new Date(),
    });
    await admin.doc("fanWorks/fw-public/reports/fw-public_bob").set({
      reporterId: "bob", reason: "spam", details: "", createdAt: new Date(),
    });
    await admin.doc("fanWorks/fw-public/comments/c1").set({
      authorId: "bob", text: "nice", likesCount: 0,
    });
    await admin.doc("kirari/reel-public").set({
      creatorId: "alice", status: "published", moderationStatus: "approved",
    });
    await admin.doc("kirari/reel-review").set({
      creatorId: "alice", status: "published", moderationStatus: "review_pending",
    });
    await admin.doc("kirari/reel-public/comments/comment-public").set({
      authorId: "bob", text: "Nice edit", status: "published",
    });
    await admin.doc("kirari/reel-review/comments/comment-review").set({
      authorId: "bob", text: "Hidden comment", status: "published",
    });
    await admin.doc("kirariAudio/track-approved").set({
      status: "approved", allowReuse: true, audioPath: "kirari-audio/track-approved/audio.mp3",
    });
    await admin.doc("kirariAudio/track-pending").set({
      status: "pending", allowReuse: false, audioPath: "kirari-audio/track-pending/audio.mp3",
    });
  });
});
test.after(() => env.cleanup());
test.afterEach(() => env.clearFirestore());

test("private chat list queries are scoped to the authenticated participant", async () => {
  const aliceChats = await db("alice")
    .collection("privateChats")
    .where("participantIds", "array-contains", "alice")
    .get();
  assert.equal(aliceChats.size, 1);

  const bobChats = await db("bob")
    .collection("privateChats")
    .where("participantIds", "array-contains", "bob")
    .get();
  assert.equal(bobChats.size, 1);

  await assertFails(
    db("mallory")
      .collection("privateChats")
      .where("participantIds", "array-contains", "alice")
      .get(),
  );
  await assertFails(db("mallory").doc("privateChats/c1").get());
});

test("profile owner can change display data but not coins", async () => {
  await assertSucceeds(db("alice").doc("users/alice").update({ bio: "hello" }));
  await assertFails(db("alice").doc("users/alice").update({ coinsBalance: 999999 }));
  await assertFails(db("mallory").doc("users/alice").update({ bio: "pwned" }));
});
test("users language is constrained to ar/en and username changes are server-only", async () => {
  await assertSucceeds(db("alice").doc("users/alice").update({ language: "en" }));
  await assertSucceeds(db("alice").doc("users/alice").update({ language: "ar" }));
  await assertFails(db("alice").doc("users/alice").update({ language: "fr" }));
  await assertFails(db("mallory").doc("users/alice").update({ language: "en" }));
  await assertFails(db("alice").doc("users/alice").update({
    username: "alice_2024",
  }));
  await assertFails(db("alice").doc("users/alice").update({
    username: "x".repeat(40),
  }));
});
test("users create requires a complete identity and an owned username reservation", async () => {
  const baseFor = (uid) => ({
    email: uid + "@example.com",
    createdAt: new Date(),
    isProfileCompleted: true,
    username: uid,
    displayName: uid,
    avatarUrl: `images/${uid}/avatar.jpg`,
  });
  await seedUsername("newbie", "newbie");
  await assertSucceeds(db("newbie").doc("users/newbie").set(baseFor("newbie")));
  await seedUsername("newbie2", "newbie2");
  await assertSucceeds(db("newbie2").doc("users/newbie2").set({
    ...baseFor("newbie2"), language: "ar",
  }));
  await seedUsername("newbie3", "newbie3");
  await assertFails(db("newbie3").doc("users/newbie3").set({
    ...baseFor("newbie3"), language: "fr",
  }));
  await assertFails(db("newbie4").doc("users/newbie4").set({
    ...baseFor("newbie4"), username: "x".repeat(40),
  }));
  await assertFails(db("newbie5").doc("users/newbie5").set({
    ...baseFor("newbie5"), coinsBalance: 1,
  }));
  await assertFails(db("unreserved").doc("users/unreserved").set(baseFor("unreserved")));
  await assertFails(db("mallory").doc("users/mallory").set(baseFor("newbie")));
  await assertFails(db("incomplete").doc("users/incomplete").set({
    email: "incomplete@example.com",
    createdAt: new Date(),
    isProfileCompleted: false,
  }));
});
test("self-owned presentation fields are writable on update and validated", async () => {
  const sectionPrivacy = {
    favorites: true, activity: false, friends: true, fans: true,
    works: true, groups: true, ratings: true, achievements: true, lists: true,
  };
  await assertSucceeds(db("alice").doc("users/alice").update({
    coverUrl: "https://firebasestorage.googleapis.com/o/cover.jpg",
  }));
  await assertSucceeds(db("alice").doc("users/alice").update({
    favoriteQuote: "A quote", animeTwin: "Levi",
  }));
  await assertSucceeds(db("alice").doc("users/alice").update({
    socialLinks: [{ url: "https://x.example", label: "site" }],
  }));
  await assertSucceeds(db("alice").doc("users/alice").update({ sectionPrivacy }));
  await assertSucceeds(db("alice").doc("users/alice").update({
    gender: "prefer_not_to_say",
  }));
  await assertFails(db("alice").doc("users/alice").update({
    gender: "unknown",
  }));
  // profileVisibility stays callable-only: the direct path is not part of the
  // allow-list, so flipping privacy still goes through updateSocialProfile
  // (which also rotates the avatar download token).
  await assertFails(db("alice").doc("users/alice").update({
    profileVisibility: "private",
  }));
  // Server-owned counters stay locked even on the widened allow-list.
  await assertFails(db("alice").doc("users/alice").update({ totalRespect: 9999 }));
  await assertFails(db("alice").doc("users/alice").update({ coinsBalance: 1 }));
  // Another user still cannot touch these fields.
  await assertFails(db("mallory").doc("users/alice").update({ favoriteQuote: "pwned" }));
  await assertFails(db("alice").doc("users/alice").update({
    favoriteAnimeIds: ["21"],
  }));
  // Value guards mirror the updateSocialProfile callable.
  await assertFails(db("alice").doc("users/alice").update({ favoriteQuote: "x".repeat(201) }));
  await assertFails(db("alice").doc("users/alice").update({ animeTwin: "x".repeat(81) }));
  await assertFails(db("alice").doc("users/alice").update({ coverUrl: "not-a-url" }));
  await assertFails(db("alice").doc("users/alice").update({ coverUrl: `https://x/${"y".repeat(1030)}` }));
  await assertFails(db("alice").doc("users/alice").update({
    socialLinks: Array.from({ length: 21 }, () => ({ url: "https://x.example" })),
  }));
  await assertFails(db("alice").doc("users/alice").update({
    sectionPrivacy: { favorites: true },
  }));
  await assertFails(db("alice").doc("users/alice").update({
    sectionPrivacy: { ...sectionPrivacy, fans: "no" },
  }));
  // A profile cannot be made complete or have its required identity erased
  // through a client write that bypasses the server-side username registry.
  await assertFails(db("alice").doc("users/alice").update({
    isProfileCompleted: true,
  }));
  await assertFails(db("alice").doc("users/alice").update({
    hasSkippedOnboarding: true,
  }));
  await assertFails(db("alice").doc("users/alice").update({
    displayName: null,
  }));
  await assertFails(db("alice").doc("users/alice").update({
    avatarUrl: null,
  }));
  await assertFails(db("alice").doc("users/alice").update({
    age: 12,
  }));
  await assertFails(db("alice").doc("users/alice").update({
    country: "c".repeat(65),
  }));
});

test("users create accepts the full self-owned presentation payload", async () => {
  const sectionPrivacy = {
    favorites: true, activity: true, friends: true, fans: true,
    works: true, groups: true, ratings: true, achievements: true, lists: true,
  };
  const base = {
    email: "n@example.com",
    createdAt: new Date(),
    isProfileCompleted: true,
    username: "newbie",
    displayName: "Newbie",
    avatarUrl: "images/newbie/avatar.jpg",
    gender: "female",
  };
  await seedUsername("newbie", "newbie");
  // Mirrors PubgetUser.toMap() as written by createUserProfile.
  await assertSucceeds(db("newbie").doc("users/newbie").set({
    ...base,
    coverUrl: "https://firebasestorage.googleapis.com/o/cover.jpg",
    bio: null,
    age: null,
    country: null,
    favoriteQuote: "Hello",
    animeTwin: "Levi",
    socialLinks: [{ url: "https://x.example", platform: "x" }],
    favoriteAnimes: [],
    profileVisibility: "public",
    activityVisibility: "public",
    whoCanMessageMe: "related",
    sectionPrivacy,
    language: "ar",
    hasSkippedOnboarding: false,
  }));
  await seedUsername("newbie2", "newbie2");
  await assertFails(db("newbie2").doc("users/newbie2").set({
    ...base, username: "newbie2", displayName: "Newbie 2",
    avatarUrl: "images/newbie2/avatar.jpg", favoriteQuote: "x".repeat(201),
  }));
  await seedUsername("newbie3", "newbie3");
  await assertFails(db("newbie3").doc("users/newbie3").set({
    ...base, username: "newbie3", displayName: "Newbie 3",
    avatarUrl: "images/newbie3/avatar.jpg", sectionPrivacy: { favorites: true },
  }));
  await seedUsername("newbie4", "newbie4");
  await assertFails(db("newbie4").doc("users/newbie4").set({
    ...base, username: "newbie4", displayName: "Newbie 4",
    avatarUrl: "images/newbie4/avatar.jpg", coverUrl: "javascript:alert(1)",
  }));
  await seedUsername("newbie5", "newbie5");
  // Server-owned fields are still rejected at create time.
  await assertFails(db("newbie5").doc("users/newbie5").set({
    ...base, username: "newbie5", displayName: "Newbie 5",
    avatarUrl: "images/newbie5/avatar.jpg", totalRespect: 5,
  }));
  await seedUsername("newbie6", "newbie6");
  await assertFails(db("newbie6").doc("users/newbie6").set({
    ...base, username: "newbie6", displayName: "Newbie 6",
    avatarUrl: "images/bob/avatar.jpg",
  }));
  await seedUsername("newbie7", "newbie7");
  await assertFails(db("newbie7").doc("users/newbie7").set({
    ...base, username: "newbie7", displayName: "Newbie 7",
    avatarUrl: "images/newbie7/avatar.jpg", coverUrl: "images/bob/cover.jpg",
  }));
});

test("usernames registry is signed-in readable but never client-writable", async () => {
  await assertSucceeds(db("alice").doc("usernames/fan").get());
  await assertSucceeds(db("mallory").collection("usernames").get());
  await assertFails(
    env.unauthenticatedContext().firestore().doc("usernames/fan").get(),
  );
  await assertFails(db("alice").doc("usernames/fan").set({ uid: "alice" }));
  await assertFails(db("alice").doc("usernames/fan").update({ uid: "mallory" }));
  await assertFails(db("alice").doc("usernames/fan").delete());
});
test("private users and server-owned public profiles are separated", async () => {
  await assertSucceeds(db("alice").doc("users/alice").get());
  await assertFails(db("bob").doc("users/alice").get());
  await assertFails(db("alice").collection("users").get());

  const publicDoc = await assertSucceeds(
    db("bob").doc("public_profiles/alice").get(),
  );
  const publicData = publicDoc.data();
  assert.equal(publicData.username, "Alice");
  for (const sensitive of [
    "email", "fcmToken", "coinsBalance", "invitedBy", "hasClaimedReferral",
    "isBanned", "premiumSince", "premiumExpiresAt", "autoRenewPremium",
    "customMaxMembersLimit", "customMaxJoinedGroupsLimit",
    "customMaxCreatedGroupsLimit",
  ]) {
    assert.equal(publicData[sensitive], undefined);
  }
  await assertFails(db("alice").doc("public_profiles/alice").update({
    username: "Forged",
  }));
  await assertFails(db("alice").doc("public_profiles/new").set({
    uid: "new", username: "Forged",
  }));
  await assertFails(db("alice").doc("public_profiles/alice").delete());
});
test("group messages are readable by members but writable only by callables", async () => {
  const canonical = {
    senderId: "bob", senderName: "Bob", senderAvatar: "", senderIsPremium: false,
    senderRole: "member", type: "text", text: "hi", createdAt: serverTimestamp(),
    isRead: false, isDelivered: false, isEdited: false,
  };
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1/messages/a").set(canonical);
  });
  await assertSucceeds(db("bob").doc("groups/g1/messages/a").get());
  await assertFails(db("mallory").doc("groups/g1/messages/a").get());
  await assertFails(db("bob").doc("groups/g1/messages/new").set(canonical));
  await assertFails(db("mallory").doc("groups/g1/messages/b").set(canonical));
  await assertFails(db("bob").doc("groups/g1/messages/c").set({ ...canonical, senderId: "alice" }));
  await assertFails(db("bob").doc("groups/g1/messages/name").set({ ...canonical, senderName: "Alice" }));
  await assertFails(db("bob").doc("groups/g1/messages/avatar").set({ ...canonical, senderAvatar: "forged" }));
  await assertFails(db("bob").doc("groups/g1/messages/role").set({ ...canonical, senderRole: "founder" }));
  await assertFails(db("bob").doc("groups/g1/messages/premium").set({ ...canonical, senderIsPremium: true }));
  await assertFails(db("bob").doc("groups/g1/messages/game").set({ ...canonical, type: "gameEvent" }));
  await assertFails(db("bob").doc("groups/g1/messages/invite").set({ ...canonical, type: "gameInvite" }));
  await assertFails(db("bob").doc("groups/g1/messages/reply").set({
    ...canonical, replyToId: "missing", replyText: "forged attribution",
  }));
  await assertFails(db("bob").doc("groups/g1/messages/media").set({
    ...canonical, type: "media", text: null, mediaUrl: "https://example.test/a.png",
    mediaType: "image",
  }));
});
test("chat media metadata is readable only by current group members and private participants", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("privateChats/c1").set({
      participantIds: ["alice", "bob"], userA: "alice", userB: "bob",
    });
    await admin.doc("privateChats/c1/media/p1").set({
      uploaderId: "alice", mediaType: "image", status: "ready",
    });
    await admin.doc("groups/g1/media/g1-media").set({
      uploaderId: "alice", mediaType: "image", status: "ready",
    });
  });

  await assertSucceeds(db("bob").doc("privateChats/c1/media/p1").get());
  await assertFails(db("charlie").doc("privateChats/c1/media/p1").get());
  await assertSucceeds(db("bob").doc("groups/g1/media/g1-media").get());
  await assertFails(db("charlie").doc("groups/g1/media/g1-media").get());
  await assertFails(db("bob").doc("privateChats/c1/media/forged").set({
    uploaderId: "bob", mediaType: "image", status: "ready",
  }));
  await assertFails(db("bob").doc("groups/g1/media/forged").set({
    uploaderId: "bob", mediaType: "image", status: "ready",
  }));
});

test("a stale public projection is denied immediately after privacy changes", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("users/alice").update({
      profileVisibility: "private",
    });
  });
  await assertFails(db("bob").doc("public_profiles/alice").get());
  await assertFails(
    db("alice").doc("users/alice").update({ profileVisibility: "public" }),
  );
});
test("public profile lists are not poisoned by a missing user document", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("public_profiles/ghost").set({
      username: "ghost", displayName: "Ghost",
    });
  });
  await assertFails(db("bob").doc("public_profiles/ghost").get());
  await assertSucceeds(db("bob").collection("public_profiles").get());
});
test("Mafia creation and lifecycle are server-authoritative", async () => {
  await assertFails(db("alice").doc("mafia_games/client-forged").set({
    groupId: "g1",
    createdBy: "alice",
    createdAt: new Date(),
    version: 1,
    status: "WAITING",
    currentPhase: "WAITING",
    currentDay: 0,
    currentNight: 0,
    playersCount: 1,
    minPlayers: 2,
    maxPlayers: 50,
    winner: null,
    countdownEndsAt: new Date(Date.now() + 120_000),
    phaseEndsAt: null,
    serverStartedAt: null,
    serverEndsAt: null,
    isLocked: false,
    startedAt: null,
    endedAt: null,
    rewardsDistributed: false,
    historyWritten: false,
  }));
  await assertFails(db("alice").doc("mafia_games/m1").update({ status: "finished", winner: "mafia" }));
  await assertFails(db("alice").doc("mafia_games/m1/players/alice/private/data").set({ role: "mafia" }));
});
test("eliminated Mafia players lose access to the private Mafia channel", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("mafia_games/m2").set({
      groupId: "g1", status: "NIGHT", currentPhase: "NIGHT",
    });
    await admin.doc("mafia_games/m2/players/alice").set({
      isAlive: true, hasLeft: false,
    });
    await admin.doc("mafia_games/m2/players/alice/private/data").set({
      role: "mafia",
    });
    await admin.doc("mafia_games/m2/mafia_messages/secret").set({
      senderId: "alice", text: "secret",
    });
  });
  await assertSucceeds(db("alice").collection("mafia_games/m2/mafia_messages").get());
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m2/players/alice").update({
      isAlive: false,
    });
  });
  await assertFails(db("alice").collection("mafia_games/m2/mafia_messages").get());
});

test("private interaction data is scoped to its owner", async () => {
  await assertSucceeds(db("alice").doc("user_seen/alice/seen_edits/e1").set({ seenAt: new Date() }));
  await assertFails(db("bob").doc("user_seen/alice/seen_edits/e1").get());
  await assertFails(db("bob").doc("user_interactions/alice/interactions/i1").set({ userId: "alice" }));
});
test("private-chat documents are readable by participants and not client-writable", async () => {
  await assertSucceeds(db("bob").doc("privateChats/c1").get());
  await assertFails(db("mallory").doc("privateChats/c1").get());
  await assertFails(db("alice").doc("privateChats/c1").update({ userB: "mallory" }));
  await assertFails(db("bob").doc("privateChats/c1").update({
    lastReadUserB: new Date(),
  }));
  await assertFails(db("alice").doc("privateChats/forged").set({
    userA: "alice", userB: "mallory", participantIds: ["alice", "mallory"],
    createdAt: new Date(),
  }));
});
test("private messages are readable by participants but writable only by callables", async () => {
  const message = {
    senderId: "alice", senderName: "Alice", senderAvatar: "", senderRole: "",
    type: "text", text: "hello", createdAt: new Date(),
    recipientCount: 1, deliveredCount: 0, readCount: 0,
  };
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("privateChats/c1/messages/m1").set(message);
  });
  await assertSucceeds(db("alice").doc("privateChats/c1/messages/m1").get());
  await assertSucceeds(db("bob").doc("privateChats/c1/messages/m1").get());
  await assertFails(db("mallory").doc("privateChats/c1/messages/m1").get());
  await assertFails(db("alice").doc("privateChats/c1/messages/m2").set(message));
  await assertFails(db("bob").doc("privateChats/c1/messages/m1").update({
    deliveredCount: 1,
  }));
  await assertFails(db("alice").doc("privateChats/c1/messages/m1").delete());
});
test("events are readable by group members and never client-writable", async () => {
  await assertSucceeds(db("bob").doc("events/e1").get());
  await assertFails(db("charlie").doc("events/e1").get());
  await assertSucceeds(db("alice").doc("events/e-draft").get());
  await assertFails(db("bob").doc("events/e-draft").get());
  await assertFails(db("alice").doc("events/e1").update({ status: "ended" }));
  await assertFails(db("alice").doc("events/forged").set({
    creatorId: "alice", groupId: "g1", type: "poll", status: "active",
  }));
  await assertSucceeds(db("bob").doc("events/e1/responses/bob").get());
  await assertFails(db("alice").doc("events/e1/responses/bob").get());
  await assertFails(db("bob").doc("events/e1/responses/bob").update({
    responseData: { optionId: "opt-2" },
  }));
});
test("global and multi-group events honor scope-aware visibility", async () => {
  await assertSucceeds(db("mallory").doc("events/e-global").get());
  // Match the exact public Home query: the scope/status predicates must be
  // sufficient for the rule to authorize every returned document.
  await assertSucceeds(
    db("mallory")
      .collection("events")
      .where("scope", "==", "global")
      .where("status", "==", "ACTIVE")
      .limit(20)
      .get(),
  );
  await assertSucceeds(
    db("mallory")
      .collection("events")
      .where("scope", "==", "global")
      .where("status", "==", "ENDED")
      .limit(20)
      .get(),
  );
  // ARCHIVED is intentionally hidden by eventVisibleToUser for non-creators;
  // including it in a public list query would make the whole query fail.
  await assertFails(
    db("mallory")
      .collection("events")
      .where("scope", "==", "global")
      .where("status", "in", ["ENDED", "ARCHIVED"])
      .limit(20)
      .get(),
  );
  await assertSucceeds(db("charlie").doc("events/e-global").get());
  // Membership in either target group grants visibility without requiring
  // event participation. Access is revoked immediately when membership ends.
  await assertSucceeds(db("bob").doc("events/e-multi").get());
  await assertSucceeds(db("charlie").doc("events/e-multi").get());
  await assertFails(db("mallory").doc("events/e-multi").get());
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g2/members/charlie").delete();
  });
  await assertFails(db("charlie").doc("events/e-multi").get());
  await assertFails(db("mallory").doc("events/e-global/responses/bob").get());
  await assertSucceeds(db("bob").doc("events/e-global/responses/bob").get());
  await assertSucceeds(db("charlie").doc("events/e-ended/responses/bob").get());
});
test("games are readable by group members and never client-writable", async () => {
  await assertSucceeds(db("bob").doc("games/game1").get());
  await assertFails(db("charlie").doc("games/game1").get());
  await assertSucceeds(db("alice").doc("games/game-draft").get());
  await assertFails(db("bob").doc("games/game-draft").get());
  await assertFails(db("alice").doc("games/game1").update({ status: "completed" }));
  await assertFails(db("bob").doc("games/game1/participants/bob").update({ score: 999999 }));
  await assertFails(db("alice").doc("games/game1/participants/bob").update({ status: "left" }));
  await assertFails(db("bob").doc("games/game1/actions/a1").set({
    playerId: "alice", actionType: "guess", payload: { value: "spoof" },
  }));
  await assertFails(db("alice").doc("games/forged").set({
    creatorId: "alice", groupId: "g1", type: "guessCharacter", status: "active",
  }));
  await assertSucceeds(db("bob").doc("games/game1/participants/alice").get());
  await assertFails(db("alice").doc("games/game1/secret/round").get());
  await assertFails(db("bob").doc("games/game1/secret/round").get());
  await assertFails(db("alice").doc("games/game1/secret/round").set({ correctId: "spoof" }));
  await assertSucceeds(db("alice").doc("games/game1/private/alice").get());
  await assertFails(db("bob").doc("games/game1/private/alice").get());
  await assertFails(db("alice").doc("games/game1/private/alice").set({ score: 99 }));
  await assertFails(db("alice").doc("games/game1").update({
    result: { winnerIds: ["alice"], scores: { alice: 99 } },
  }));
  await assertSucceeds(db("alice").doc("user_achievements/alice/items/first_game_win").get());
  // Unlocked badges are readable by any signed-in visitor (profile strip).
  await assertSucceeds(db("bob").doc("user_achievements/alice/items/first_game_win").get());
  await assertFails(db("alice").doc("user_achievements/alice/items/forged").set({
    achievementId: "forged",
  }));
  await assertFails(db("alice").doc("user_achievements/alice/unlocked/forged").set({
    achievementId: "forged",
  }));
  await assertFails(db("alice").doc("user_achievement_progress/alice/progress/the_threshold").set({
    currentValue: 99,
    targetValue: 1,
  }));
  await assertFails(db("alice").doc("game_history/game1").set({ winner: "alice" }));
});

test("game history is readable only by the players who played it", async () => {
  // Game Center Recent/History read the server-written history documents.
  await assertSucceeds(db("alice").doc("game_history/game1").get());
  await assertSucceeds(db("bob").doc("game_history/game1").get());
  await assertFails(db("charlie").doc("game_history/game1").get());
  await assertFails(db("mallory").doc("game_history/game1").get());
  // A result can never be rewritten by a client.
  await assertFails(db("bob").doc("game_history/game1").update({
    result: { kind: "guessCharacter", winnerIds: ["bob"], scores: { bob: 99 } },
  }));
  await assertFails(db("bob").doc("game_history/forged").set({
    participants: ["bob"], result: { winnerIds: ["bob"] },
  }));
});
test("mafia hidden state is protected from clients", async () => {
  // Attack 1: Player A cannot read Player B's private role.
  await assertFails(db("alice").doc("mafia_games/m1/players/bob/private/data").get());
  await assertSucceeds(db("alice").doc("mafia_games/m1/players/alice/private/data").get());
  // Attack 2: Player A cannot write their own role.
  await assertFails(db("alice").doc("mafia_games/m1/players/alice/private/data").update({
    role: "civilian",
  }));
  await assertFails(db("alice").doc("mafia_games/m1/players/alice/private/data").set({
    role: "mafia",
  }));
  // Attack 3: Player A cannot write another player's role.
  await assertFails(db("alice").doc("mafia_games/m1/players/bob/private/data").set({
    role: "civilian",
  }));
  // Attack 4: Player A cannot change phase.
  await assertFails(db("alice").doc("mafia_games/m1").update({
    "mafia.phase": "day",
  }));
  await assertFails(db("alice").doc("mafia_games/m1").update({ status: "completed" }));
  // Attack 5: Player cannot mark themselves alive after elimination.
  await assertFails(db("bob").doc("mafia_games/m1/players/bob").update({ isAlive: true }));
  // Attack 10: Client cannot read authoritative hidden state.
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/na1").get());
  await assertFails(db("bob").doc("mafia_games/m1/votes/v1").get());
  await assertFails(db("charlie").doc("mafia_games/m1/action_receipts/r1").get());
  // Non-participants cannot read private game state.
  await assertFails(db("charlie").doc("mafia_games/m1").get());
  await assertFails(db("charlie").doc("mafia_games/m1/players/alice/private/data").get());
  // Public state is readable by participants/group members.
  await assertSucceeds(db("bob").doc("mafia_games/m1").get());
  await assertSucceeds(db("alice").doc("mafia_games/m1/players/bob").get());
  // Winner / vote tallies / night resolution cannot be client-written.
  await assertFails(db("alice").doc("mafia_games/m1").update({ winner: "mafia" }));
  await assertFails(db("alice").doc("mafia_games/m1").set({
    groupId: "g1", status: "COMPLETED", currentPhase: "COMPLETED",
    winner: "mafia", playersCount: 2, maxPlayers: 8, minPlayers: 4,
  }));
});
test("group capacity is fixed at trusted entitlement on create and never client-updatable", async () => {
  const group = {
    founderId: "alice", name: "Capacity", description: "", slogan: "", imageUrl: "",
    type: "public", animeName: null, animeId: null, franchiseIds: [], maxMembers: 100,
    createdAt: serverTimestamp(), chatBackgroundUrl: null, membersCount: 1,
    isPromoted: false, promotionExpiresAt: null, lastMessageAt: null,
    lastMessageText: null, activeGameId: null, gameStatus: null, hasRunningGame: false,
  };
  await assertSucceeds(db("alice").doc("groups/capacity-free").set(group));
  await assertFails(db("alice").doc("groups/capacity-invalid").set({ ...group, maxMembers: 101 }));
  await assertFails(db("alice").doc("groups/g1").update({ maxMembers: 999 }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("users/alice").update({ customMaxMembersLimit: 350 });
  });
  await assertSucceeds(db("alice").doc("groups/capacity-custom").set({ ...group, maxMembers: 350 }));
  await assertFails(db("alice").doc("groups/capacity-wrong-custom").set({ ...group, maxMembers: 100 }));
});
test("stickers and social authority cannot be forged", async () => {
  await assertSucceeds(db("alice").doc("users/alice/stickers/s1").set({
    creatorId: "alice", imageUrl: "https://example.test/s.png", createdAt: new Date(),
  }));
  await assertFails(db("alice").doc("users/alice/stickers/s2").set({
    creatorId: "bob", imageUrl: "https://example.test/s.png", createdAt: new Date(),
  }));
  await assertFails(db("alice").doc("respects/alice_bob").set({
    fromUserId: "alice", toUserId: "bob", value: 5, createdAt: new Date(),
  }));
  await assertFails(db("alice").doc("fans/not-canonical").set({
    fanUserId: "alice", targetUserId: "bob", createdAt: new Date(),
  }));
  await assertFails(db("alice").doc("friendships/alice_bob").set({
    userA: "alice", userB: "bob", userIds: ["alice", "bob"],
    status: "pending", requestedBy: "alice", createdAt: new Date(),
  }));
});
test("friendship reads are limited to relationship participants", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("friendships/alice_bob").set({
      userA: "alice", userB: "bob", userIds: ["alice", "bob"],
      status: "pending", requestedBy: "alice", createdAt: new Date(),
    });
  });
  await assertSucceeds(db("alice").doc("friendships/alice_bob").get());
  await assertSucceeds(db("bob").doc("friendships/alice_bob").get());
  await assertFails(db("charlie").doc("friendships/alice_bob").get());
});
test("respect details are visible only to either participant", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("respects/server-owned-id").set({
      fromUserId: "alice", toUserId: "bob", value: 6,
      createdAt: new Date(), updatedAt: new Date(),
    });
  });
  await assertSucceeds(db("alice").doc("respects/server-owned-id").get());
  await assertSucceeds(db("bob").doc("respects/server-owned-id").get());
  await assertFails(db("charlie").doc("respects/server-owned-id").get());
});
test("legacy fan identity documents are not client-readable", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("fans/alice_bob").set({
      fanUserId: "alice", targetUserId: "bob", createdAt: new Date(),
    });
  });
  await assertFails(db("alice").doc("fans/alice_bob").get());
  await assertFails(db("bob").doc("fans/alice_bob").get());
  await assertFails(db("charlie").doc("fans/alice_bob").get());
});
test("night actions are server-authoritative and clients cannot forge them", async () => {
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").set({
    playerId: "alice", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("bob").doc("mafia_games/m1/night_actions/bob_n1").set({
    playerId: "bob", targetId: "alice", nightNumber: 1, submittedAt: new Date(), role: "mafia",
  }));
});
test("members atomically create a waiting lobby and their own default player", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g2").set({ founderId: "alice", activeGameId: null, gameStatus: null, hasRunningGame: false });
    await admin.doc("groups/g2/members/alice").set({ userId: "alice", groupId: "g2", role: "founder" });
  });
  const game = {
    groupId: "g2", createdBy: "alice", createdAt: new Date(), version: "classic",
    status: "WAITING", currentPhase: "WAITING", currentDay: 0, currentNight: 0,
    playersCount: 1, minPlayers: 2, maxPlayers: 8, winner: null,
    countdownEndsAt: new Date(Date.now() + 120000), phaseEndsAt: null,
    serverStartedAt: null, serverEndsAt: null,
    isLocked: false, startedAt: null, endedAt: null, rewardsDistributed: false,
    historyWritten: false,
  };
  const player = {
    userId: "alice", username: "Alice", avatar: "", isAlive: true,
    isDisconnected: false, isMuted: false, hasLeft: false, joinedAt: new Date(),
    lastSeenAt: null, coinsEarned: 0, votesReceived: 0, canSpeak: true,
    canVote: true, canUseAbility: true, revealedRole: false,
  };
  const firestore = db("alice");
  const batch = firestore.batch();
  batch.set(firestore.doc("mafia_games/g2game"), game);
  batch.set(firestore.doc("mafia_games/g2game/players/alice"), player);
  batch.update(firestore.doc("groups/g2"), {
    activeGameId: "g2game", gameStatus: "WAITING", hasRunningGame: true,
  });
  await assertSucceeds(batch.commit());
  await assertFails(db("bob").doc("mafia_games/g2game/players/alice").set(player));
  // The existing marker is authoritative: even the original creator cannot
  // replace it with a second lobby in the same group.
  const second = firestore.batch();
  second.set(firestore.doc("mafia_games/g2game2"), game);
  second.set(firestore.doc("mafia_games/g2game2/players/alice"), player);
  second.update(firestore.doc("groups/g2"), {
    activeGameId: "g2game2", gameStatus: "WAITING", hasRunningGame: true,
  });
  await assertFails(second.commit());
});
test("lobby bounds reject invalid player limits and expiry windows", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g3").set({ founderId: "alice", activeGameId: null, gameStatus: null, hasRunningGame: false });
    await admin.doc("groups/g3/members/alice").set({ userId: "alice", groupId: "g3", role: "founder" });
  });
  const player = {
    userId: "alice", username: "Alice", avatar: "", isAlive: true,
    isDisconnected: false, isMuted: false, hasLeft: false, joinedAt: new Date(),
    lastSeenAt: null, coinsEarned: 0, votesReceived: 0, canSpeak: true,
    canVote: true, canUseAbility: true, revealedRole: false,
  };
  const baseGame = {
    groupId: "g3", createdBy: "alice", createdAt: new Date(), version: "classic",
    status: "WAITING", currentPhase: "WAITING", currentDay: 0, currentNight: 0,
    playersCount: 1, minPlayers: 2, maxPlayers: 8, winner: null,
    countdownEndsAt: new Date(Date.now() + 120000), phaseEndsAt: null,
    serverStartedAt: null, serverEndsAt: null,
    isLocked: false, startedAt: null, endedAt: null, rewardsDistributed: false,
    historyWritten: false,
  };
  async function attempt(id, game) {
    const firestore = db("alice");
    const batch = firestore.batch();
    batch.set(firestore.doc(`mafia_games/${id}`), game);
    batch.set(firestore.doc(`mafia_games/${id}/players/alice`), player);
    batch.update(firestore.doc("groups/g3"), {
      activeGameId: id, gameStatus: "WAITING", hasRunningGame: true,
    });
    await assertFails(batch.commit());
  }
  await attempt("bad-min", { ...baseGame, minPlayers: 1 });
  await attempt("bad-max", { ...baseGame, maxPlayers: 51 });
  await attempt("far-future", {
    ...baseGame, countdownEndsAt: new Date(Date.now() + 60 * 60 * 1000),
  });
  await attempt("stale", { ...baseGame, countdownEndsAt: new Date() });
});
test("join, leave, and heartbeat require the caller's paired player mutation", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("mafia_games/lobby").set({
      groupId: "g1", status: "WAITING", currentPhase: "WAITING",
      playersCount: 1, maxPlayers: 8,
    });
    await admin.doc("mafia_games/lobby/players/alice").set({ userId: "alice" });
  });
  const player = {
    userId: "bob", username: "Bob", avatar: "", isAlive: true,
    isDisconnected: false, isMuted: false, hasLeft: false, joinedAt: new Date(),
    lastSeenAt: null, coinsEarned: 0, votesReceived: 0, canSpeak: true,
    canVote: true, canUseAbility: true, revealedRole: false,
  };
  const bob = db("bob");
  let batch = bob.batch();
  batch.set(bob.doc("mafia_games/lobby/players/bob"), player);
  batch.update(bob.doc("mafia_games/lobby"), { playersCount: 2 });
  await assertSucceeds(batch.commit());
  await assertSucceeds(bob.doc("mafia_games/lobby/players/bob").update({
    lastSeenAt: new Date(), isDisconnected: false,
  }));
  await assertFails(bob.doc("mafia_games/lobby").update({ playersCount: 3 }));
  batch = bob.batch();
  batch.delete(bob.doc("mafia_games/lobby/players/bob"));
  batch.update(bob.doc("mafia_games/lobby"), { playersCount: 1 });
  await assertSucceeds(batch.commit());
});
test("votes, chat, and actions reject wrong phase, number, and targets", async () => {
  await assertFails(db("alice").doc("mafia_games/m1/votes/alice_d1").set({
    voterId: "alice", targetId: "bob", dayNumber: 1, time: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n2").set({
    playerId: "alice", targetId: "bob", nightNumber: 2, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").set({
    playerId: "alice", targetId: "nobody", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/chat/c1").set({
    senderId: "alice", sender: "Alice", senderAvatar: "", text: "no night chat",
    time: new Date(), type: "player",
  }));
});
test("anti-cheat: clients cannot forge votes or chat in any phase", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1").update({
      status: "VOTING", currentPhase: "VOTING", currentDay: 1,
    });
  });
  await assertFails(db("alice").doc("mafia_games/m1/votes/alice_d1").set({
    voterId: "alice", targetId: "bob", dayNumber: 1, time: new Date(),
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1").update({
      status: "DISCUSSION", currentPhase: "DISCUSSION",
    });
  });
  await assertFails(db("alice").doc("mafia_games/m1/chat/c1").set({
    senderId: "alice", sender: "Alice", senderAvatar: "", text: "hello",
    time: new Date(), type: "player",
  }));
});

test("mafia night and vote attacks are rejected", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1/players/bob/private/data").set({ role: "mafia" });
  });
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").set({
    playerId: "alice", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1/players/bob/private/data").set({ role: "citizen" });
  });
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/bob_n1").set({
    playerId: "bob", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").set({
    playerId: "alice", targetId: "alice", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n0").set({
    playerId: "alice", targetId: "bob", nightNumber: 0, submittedAt: new Date(),
  }));
  await assertFails(db("mallory").doc("mafia_games/m1/night_actions/mallory_n1").set({
    playerId: "mallory", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1/members/eve").set({
      userId: "eve", groupId: "g1", role: "member", displayName: "Eve",
      realUserName: "Eve", realUserImageUrl: "", isPremium: false,
    });
  });
  await assertFails(db("eve").doc("mafia_games/m1/night_actions/eve_n1").set({
    playerId: "eve", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").set({
    playerId: "alice", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").set({
    playerId: "alice", targetId: "bob", nightNumber: 1, submittedAt: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/night_actions/alice_n1").update({
    targetId: "alice",
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1/players/bob").update({ isAlive: false });
  });
  await assertFails(db("bob").doc("mafia_games/m1/night_actions/bob_n1").set({
    playerId: "bob", targetId: "alice", nightNumber: 1, submittedAt: new Date(),
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1").update({
      status: "VOTING", currentPhase: "VOTING", currentDay: 1,
      phaseEndsAt: new Date(Date.now() - 60 * 1000),
    });
    await context.firestore().doc("mafia_games/m1/players/bob").update({ isAlive: true });
  });
  await assertFails(db("alice").doc("mafia_games/m1/votes/alice_d1").set({
    voterId: "alice", targetId: "bob", dayNumber: 1, time: new Date(),
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("mafia_games/m1").update({ phaseEndsAt: null });
  });
  await assertFails(db("alice").doc("mafia_games/m1/votes/bob_d1").set({
    voterId: "bob", targetId: "alice", dayNumber: 1, time: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/votes/mallory_probe").set({
    voterId: "mallory", targetId: "bob", dayNumber: 1, time: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/votes/alice_d1").set({
    voterId: "alice", targetId: "alice", dayNumber: 1, time: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1/votes/alice_d1").update({
    targetId: "alice",
  }));
  await assertFails(db("alice").doc("mafia_games/m1/votes/alice_d2").set({
    voterId: "alice", targetId: "bob", dayNumber: 2, time: new Date(),
  }));
  await assertFails(db("alice").doc("mafia_games/m1").update({
    winner: "mafia", status: "finished", currentPhase: "finished",
    phaseEndsAt: new Date(), rewardsDistributed: true,
  }));
  await assertFails(db("alice").doc("mafia_games/m1/players/alice/private/data").update({
    role: "citizen",
  }));
});

const joinRequest = (uid, characterName = null, characterKey = null) => ({
  userId: uid,
  groupId: "g1",
  role: "member",
  displayName: uid,
  characterName,
  characterKey,
  characterImageUrl: null,
  characterReason: null,
  realUserName: uid,
  realUserImageUrl: null,
  invitedByUserId: null,
  inviterDisplayName: null,
  joinedAt: new Date(),
  lastReadAt: null,
  isManualRole: false,
  isPremium: false,
  inviteCount: 0,
  requestId: `request-${uid}`,
});

const notification = (type, senderId) => ({
  title: "Canonical group event",
  body: "A matching group membership event occurred.",
  type,
  refId: "g1",
  senderId,
  commentId: null,
  createdAt: new Date(),
  isRead: false,
});

async function seedRequest(uid, characterName = null, characterKey = null) {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc(`groups/g1/requests/${uid}`).set(
      joinRequest(uid, characterName, characterKey),
    );
  });
}

test("join requests and their notifications are server-authoritative", async () => {
  const charlie = db("charlie");
  const batch = charlie.batch();
  batch.set(charlie.doc("groups/g1/requests/charlie"), joinRequest("charlie"));
  batch.set(
    charlie.doc("users/alice/notifications/join_request_g1_request-charlie"),
    notification("join_request", "charlie"),
  );
  await assertFails(batch.commit());
  await assertFails(
    db("charlie").doc("users/bob/notifications/join_request_g1_request-charlie")
      .set(notification("join_request", "charlie")),
  );
});

test("join acceptance is server-authoritative", async () => {
  await seedRequest("charlie", "Hero One", "heroone");
  const alice = db("alice");
  const batch = alice.batch();
  batch.set(alice.doc("groups/g1/members/charlie"), joinRequest(
    "charlie", "Hero One", "heroone",
  ));
  batch.delete(alice.doc("groups/g1/requests/charlie"));
  batch.set(alice.doc("groups/g1/characters/heroone"), {
    userId: "charlie",
    characterName: "Hero One",
    imageUrl: null,
    reservedAt: new Date(),
  });
  batch.update(alice.doc("groups/g1"), {
    membersCount: 3,
    membershipMutation: {
      operation: "accept", userId: "charlie", actorId: "alice",
    },
  });
  batch.set(
    alice.doc("users/charlie/notifications/request_accepted_g1_request-charlie"),
    notification("request_accepted", "alice"),
  );
  await assertFails(batch.commit());
});

test("join rejection is server-authoritative", async () => {
  await seedRequest("charlie");
  const alice = db("alice");
  const batch = alice.batch();
  batch.delete(alice.doc("groups/g1/requests/charlie"));
  batch.set(
    alice.doc("users/charlie/notifications/request_rejected_g1_request-charlie"),
    notification("request_rejected", "alice"),
  );
  await assertFails(batch.commit());
});

test("only current group members can read roleplay reservations", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1/characters/hero").set({
      reservedByUid: "bob",
      name: "Hero",
      avatarUrl: "",
      reservedAt: new Date(),
    });
  });
  await assertSucceeds(db("bob").doc("groups/g1/characters/hero").get());
  await assertSucceeds(db("alice").doc("groups/g1/characters/hero").get());
  await assertFails(db("charlie").doc("groups/g1/characters/hero").get());
});

test("member can leave as self and release only own reservation", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g1/members/bob").update({
      characterName: "Bob Hero", characterKey: "bobhero",
    });
    await admin.doc("groups/g1/characters/bobhero").set({
      userId: "bob", characterName: "Bob Hero", imageUrl: null, reservedAt: new Date(),
    });
  });
  const bob = db("bob");
  const batch = bob.batch();
  batch.delete(bob.doc("groups/g1/members/bob"));
  batch.delete(bob.doc("groups/g1/characters/bobhero"));
  batch.update(bob.doc("groups/g1"), {
    membersCount: 1,
    membershipMutation: { operation: "remove", userId: "bob", actorId: "bob" },
  });
  await assertSucceeds(batch.commit());
});

test("moderator can kick a non-founder with the exact counter mutation", async () => {
  const alice = db("alice");
  const batch = alice.batch();
  batch.delete(alice.doc("groups/g1/members/bob"));
  batch.update(alice.doc("groups/g1"), {
    membersCount: 1,
    membershipMutation: { operation: "remove", userId: "bob", actorId: "alice" },
  });
  await assertSucceeds(batch.commit());
});

test("membership attacks cannot forge counters, roles, removals, or reservations", async () => {
  await seedRequest("charlie");
  await assertFails(db("alice").doc("groups/g1").update({ membersCount: 3 }));
  await assertFails(db("charlie").doc("groups/g1/members/charlie").set(
    { ...joinRequest("charlie"), role: "founder" },
  ));

  const bob = db("bob");
  let batch = bob.batch();
  batch.delete(bob.doc("groups/g1/members/alice"));
  batch.update(bob.doc("groups/g1"), {
    membersCount: 1,
    membershipMutation: { operation: "remove", userId: "alice", actorId: "bob" },
  });
  await assertFails(batch.commit());

  batch = bob.batch();
  batch.delete(bob.doc("groups/g1/members/alice"));
  batch.update(bob.doc("groups/g1"), {
    membersCount: 1,
    membershipMutation: { operation: "remove", userId: "bob", actorId: "bob" },
  });
  await assertFails(batch.commit());

  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1/characters/alicehero").set({
      userId: "alice", characterName: "Alice Hero", reservedAt: new Date(),
    });
  });
  await assertFails(db("bob").doc("groups/g1/characters/alicehero").delete());
});

test("clients can read only their own server-owned notifications", async () => {
  await assertFails(
    db("charlie").doc("users/bob/notifications/join_request_g1_request-charlie")
      .set(notification("join_request", "charlie")),
  );
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("users/bob/notifications/n1").set(
      notification("request_accepted", "alice"),
    );
  });
  await assertSucceeds(db("bob").doc("users/bob/notifications/n1").get());
  await assertFails(db("alice").doc("users/bob/notifications/n1").get());
  await assertFails(db("bob").doc("users/bob/notifications/n1").update({ isRead: true }));
  await assertFails(db("bob").doc("users/bob/notifications/n1").update({ body: "forged" }));
  await assertFails(db("alice").doc("users/bob/notifications/n1").delete());
  await assertFails(db("bob").doc("users/bob/notifications/n1").delete());
});

test("clients cannot delete a group root and orphan members grant no access", async () => {
  await assertFails(db("alice").doc("groups/g1").delete());
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/orphan/members/bob").set({
      userId: "bob", groupId: "orphan", role: "founder",
    });
  });
  await assertFails(db("bob").doc("groups/orphan/members/bob").get());
  await assertFails(db("bob").doc("groups/orphan/messages/m1").set({
    senderId: "bob", type: "text", text: "orphan write",
  }));
  await assertFails(db("bob").doc("groups/orphan/members/bob").update({
    lastReadAt: new Date(),
  }));
});

test("a server deletion marker closes all client group access during cleanup", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g1").update({ deletionPending: true });
    await admin.doc("groups/g1/messages/bob-message").set({
      senderId: "bob", type: "text", text: "cleanup must block this",
    });
  });
  await assertFails(db("bob").doc("groups/g1").get());
  await assertFails(db("bob").doc("groups/g1/members/bob").get());
  // Direct client writes must not bypass the server-side deletion marker.
  await assertFails(db("charlie").doc("groups/g1/members/charlie").set(
    joinRequest("charlie"),
  ));
  await assertFails(db("charlie").doc("groups/g1/requests/charlie").set(
    joinRequest("charlie"),
  ));
  await assertFails(db("bob").doc("groups/g1/messages/bob-message").update({
    text: "a late write",
  }));
  await assertFails(db("bob").doc("groups/g1/messages/bob-message").delete());
});

test("discovery group lists stay readable when another group is pending deletion", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g-live").set({
      founderId: "alice", name: "Live", isSearchable: true, deletionPending: false,
    });
    await admin.doc("groups/g1").update({ deletionPending: true, isSearchable: false });
  });
  await assertFails(db("bob").doc("groups/g1").get());
  const listed = await assertSucceeds(db("bob").collection("groups").get());
  const ids = listed.docs.map((doc) => doc.id);
  assert.ok(ids.includes("g-live"));
});

test("group chat previews and aggregate receipts are server-authoritative", async () => {
  await assertFails(db("bob").doc("groups/g1").update({
    lastMessageAt: new Date(), lastMessageText: "A safe preview",
  }));
  await assertFails(db("alice").doc("groups/g1").update({
    lastMessageAt: new Date(), lastMessageText: "founder spoof",
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1").update({
      lastMessageAt: new Date(), lastMessageText: "from callable",
    });
  });
  const preview = await db("bob").doc("groups/g1").get();
  assert.equal(preview.data().lastMessageText, "from callable");
  await assertFails(db("bob").doc("groups/g1").update({
    lastMessageAt: new Date(), lastMessageText: "safe", founderId: "bob",
  }));
  await assertFails(db("bob").doc("groups/g1").update({
    lastMessageAt: new Date(), lastMessageText: "x".repeat(81),
  }));
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1/messages/receipt").set({
      senderId: "alice", type: "text", text: "hello", isDelivered: false, isRead: false,
    });
  });
  await assertFails(db("bob").doc("groups/g1/messages/receipt").update({
    deliveredBy: { bob: true }, readBy: { bob: true },
    deliveredCount: 1, readCount: 1,
  }));
  await assertFails(db("bob").doc("groups/g1/messages/receipt").update({
    isRead: false,
  }));
  await assertFails(db("bob").doc("groups/g1/messages/receipt").update({
    senderId: "bob",
  }));
});

test("FCM tokens are writable only through server callables", async () => {
  await assertFails(db("alice").doc("users/alice").update({
    fcmToken: "token-123", tokenUpdatedAt: new Date(),
  }));
  await assertFails(db("alice").doc("users/alice").update({
    fcmToken: require("firebase/firestore").deleteField(),
    tokenUpdatedAt: new Date(),
  }));
  await assertFails(db("alice").doc("users/alice").update({
    fcmToken: "",
  }));
  await assertFails(db("bob").doc("users/alice").update({
    fcmToken: "token-456", tokenUpdatedAt: new Date(),
  }));
  await assertFails(db("alice").doc("users/alice").update({
    fcmToken: "token-456", coinsBalance: 99,
  }));
  await assertFails(db("alice").doc("users/alice/fcmTokens/t1").set({
    uid: "alice", token: "token-123", platform: "web", updatedAt: new Date(),
  }));
});

test("fan works are owner-or-public readable and never client-writable", async () => {
  await assertSucceeds(db("bob").doc("fanWorks/fw-public").get());
  // Match the Home feed's public visibility filters, not a broad collection
  // read that could include drafts or rejected work.
  await assertSucceeds(
    db("bob")
      .collection("fanWorks")
      .where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .where("visibility", "==", "public")
      .limit(20)
      .get(),
  );
  await assertSucceeds(db("alice").doc("fanWorks/fw-draft").get());
  await assertFails(db("bob").doc("fanWorks/fw-draft").get());
  await assertFails(db("bob").doc("fanWorks/fw-rejected").get());
  await assertSucceeds(db("alice").doc("fanWorks/fw-rejected").get());
  // Published + approved is not public unless visibility explicitly says so.
  await assertSucceeds(db("alice").doc("fanWorks/fw-private-published").get());
  await assertFails(db("bob").doc("fanWorks/fw-private-published").get());
  await assertFails(db("bob").doc("fanWorks/fw-private-published/revisions/r1").get());
  await assertFails(db("bob").doc("fanWorks/fw-private-published/comments/c1").get());
  await assertFails(db("alice").doc("fanWorks/fw-public").update({
    likesCount: 99, creatorId: "bob", moderationStatus: "approved",
  }));
  await assertFails(db("alice").doc("fanWorks/forged").set({
    creatorId: "alice", status: "published", moderationStatus: "approved",
  }));
  await assertFails(db("bob").doc("fanWorks/fw-public").delete());
  await assertSucceeds(db("bob").doc("fanWorks/fw-public/likes/bob").get());
  await assertFails(db("alice").doc("fanWorks/fw-public/likes/bob").get());
  await assertFails(db("bob").doc("fanWorks/fw-public/likes/bob").set({
    userId: "bob",
  }));
  await assertFails(db("mallory").doc("fanWorks/fw-public/reports/fw-public_bob").set({
    reporterId: "bob", reason: "spam",
  }));
  await assertSucceeds(db("bob").doc("fanWorks/fw-public/reports/fw-public_bob").get());
});

test("clients cannot mutate economy, catalog, inventory, or premium", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("storeCatalog/frame_sakura").set({
      id: "frame_sakura", price: 80, availability: "active",
    });
    await admin.doc("economyTransactions/tx1").set({
      transactionId: "tx1", userId: "alice", amount: 10, type: "earn_event",
    });
    await admin.doc("users/alice/inventory/frame_sakura").set({
      itemId: "frame_sakura", type: "frame",
    });
    await admin.doc("users/alice/transactions/tx1").set({
      amount: 10, type: "earn_event",
    });
    await admin.doc("users/alice").update({
      subscriptionType: "free", premiumExpiresAt: new Date(Date.now() + 86400000),
    });
  });
  await assertSucceeds(db("alice").doc("storeCatalog/frame_sakura").get());
  await assertFails(db("alice").doc("storeCatalog/frame_sakura").update({ price: 1 }));
  await assertFails(db("alice").doc("storeCatalog/hack").set({ price: 1 }));
  await assertSucceeds(db("alice").doc("economyTransactions/tx1").get());
  await assertFails(db("bob").doc("economyTransactions/tx1").get());
  await assertFails(db("alice").doc("economyTransactions/tx1").update({ amount: 999 }));
  await assertFails(db("alice").doc("economyTransactions/forged").set({
    userId: "alice", amount: 500, type: "earn_event",
  }));
  await assertFails(db("alice").doc("economyTransactions/tx1").delete());
  await assertSucceeds(db("alice").doc("users/alice/inventory/frame_sakura").get());
  await assertFails(db("bob").doc("users/alice/inventory/frame_sakura").get());
  await assertFails(db("alice").doc("users/alice/inventory/badge_pioneer").set({
    itemId: "badge_pioneer",
  }));
  await assertFails(db("alice").doc("users/alice/inventory/frame_sakura").delete());
  await assertFails(db("alice").doc("users/alice/transactions/tx1").update({ amount: 99 }));
  await assertFails(db("alice").doc("users/alice/transactions/new").set({ amount: 10 }));
  await assertFails(db("alice").doc("users/alice").update({ subscriptionType: "premium" }));
  await assertFails(db("alice").doc("users/alice").update({
    premiumExpiresAt: serverTimestamp(),
  }));
  await assertFails(db("alice").doc("users/alice").update({ equippedFrameId: "frame_sakura" }));
  await assertFails(db("alice").doc("users/bob").update({ coinsBalance: 0 }));
  await assertFails(db("alice").doc("users/alice/economyRate/purchase").set({ count: 0 }));
});

test("clients cannot write anime lists, ranking scores, or edit metrics", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("users/alice/anime_lists/21").set({
      animeId: "21", userId: "alice", status: "watching",
    });
    await admin.doc("edits/e1").set({
      creatorId: "alice", status: "published", viewsCount: 2, score: 4,
    });
    await admin.doc("groups/g1").update({ risingScore: 12, activityScore: 12 });
    await admin.doc("fanWorks/fw-public/revisions/1").set({
      version: 1, title: "old", creatorId: "alice",
    });
  });
  await assertSucceeds(db("alice").doc("users/alice/anime_lists/21").get());
  await assertSucceeds(db("bob").doc("users/alice/anime_lists/21").get());
  await assertFails(db("alice").doc("users/alice/anime_lists/21").set({
    animeId: "21", status: "completed", rating: 10,
  }));
  await assertFails(db("alice").doc("users/alice/character_favorites/luffy").set({
    characterId: "luffy",
  }));
  await assertFails(db("alice").doc("edits/e1").update({ viewsCount: 99, score: 99 }));
  await assertFails(db("alice").doc("edits/e1").update({
    status: "published", qualifiedViewsCount: 99, rankingScore: 99,
  }));
  await assertFails(db("alice").doc("edits/forged").set({
    creatorId: "alice", status: "published", originalCreatorId: "bob",
  }));
  await assertFails(db("alice").doc("edits/e1/comments/c1").set({
    authorId: "alice", text: "forged",
  }));
  await assertFails(db("alice").doc("edits/e1/comments/c1/likes/alice").set({
    actor: "alice",
  }));
  await assertFails(db("alice").doc("edits/e1/signals/alice_save").set({
    type: "save",
  }));
  await assertFails(db("alice").doc("editUploadKeys/alice_key").set({
    creatorId: "alice", editId: "e1",
  }));
  await assertFails(db("bob").doc("edits/e1/playbackSessions/alice").set({
    viewerId: "alice", consumed: false, creditedSeconds: 99,
  }));
  await assertFails(db("alice").doc("edits/e1/viewers/bob").set({
    lastPercent: 100, creditedWatchSeconds: 99,
  }));
  await assertFails(db("alice").doc("groups/g1").update({ risingScore: 99 }));
  await assertFails(db("alice").doc("groups/g1").update({
    risingEligible: true, activityScore: 99,
  }));
  await assertFails(db("bob").doc("friendships/alice_creator").set({
    userA: "alice", userB: "creator", userIds: ["alice", "creator"],
    status: "blocked", blockedBy: "bob",
  }));
  await assertFails(db("alice").doc("fanWorks/fw-public").update({
    status: "published", moderationStatus: "approved",
  }));
  await assertSucceeds(db("bob").doc("fanWorks/fw-public/revisions/1").get());
  await assertFails(db("alice").doc("fanWorks/fw-public/revisions/2").set({
    version: 2, title: "forged",
  }));
  await assertSucceeds(db("bob").doc("fanWorks/fw-public/comments/c1").get());
  await assertFails(db("bob").doc("fanWorks/fw-public/comments/c1").set({
    authorId: "bob", text: "forged",
  }));
  await assertFails(db("alice").doc("fanWorks/fw-public").update({
    commentsCount: 99,
  }));
  await assertFails(db("bob").doc("fanWorks/fw-public/ratings/bob").set({
    rating: 10,
  }));
  await assertFails(db("alice").doc("fanWorks/fw-public").update({
    ratingsAverage: 10,
  }));

  // Reading progress is written by callables, never by a client, and a reader
  // may read back only their own. Seed it through the Admin SDK, exactly as
  // `saveFanWorkReadingProgress` would.
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("fanWorks/fw-public/readingProgress/bob").set({
      page: 7, pageCount: 20, progress: 0.35, completed: false,
    });
    await context.firestore().doc("fanWorks/fw-public/readingProgress/alice").set({
      page: 2, pageCount: 20, progress: 0.1, completed: false,
    });
  });
  await assertSucceeds(db("bob").doc("fanWorks/fw-public/readingProgress/bob").get());
  await assertFails(db("bob").doc("fanWorks/fw-public/readingProgress/alice").get());
  await assertFails(db("bob").doc("fanWorks/fw-public/readingProgress/bob").set({
    page: 40, completed: true,
  }));
  await assertFails(db("bob").doc("fanWorks/fw-public/readingProgress/bob").update({
    page: 999,
  }));
  await assertFails(db("bob").doc("fanWorks/fw-public/readingProgress/bob").delete());
  // Not even the work's own creator may read somebody else's progress.
  await assertFails(db("alice").doc("fanWorks/fw-public/readingProgress/bob").get());
});

test("custom anime lists are readable per privacy and never client-writable", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("users/alice/anime_custom_lists/list-public").set({
      ownerUid: "alice", name: "Public", private: false, itemsCount: 1,
    });
    await admin.doc("users/alice/anime_custom_lists/list-private").set({
      ownerUid: "alice", name: "Private", private: true, itemsCount: 0,
    });
    await admin.doc("users/alice/anime_custom_lists/list-public/items/21").set({
      animeId: "21", title: "One Piece",
    });
  });
  await assertSucceeds(db("bob").doc("users/alice/anime_custom_lists/list-public").get());
  await assertFails(db("bob").doc("users/alice/anime_custom_lists/list-private").get());
  await assertSucceeds(db("alice").doc("users/alice/anime_custom_lists/list-private").get());
  await assertSucceeds(db("bob").doc("users/alice/anime_custom_lists/list-public/items/21").get());
  await assertFails(db("bob").doc("users/alice/anime_custom_lists/list-private/items/21").get());
  await assertFails(db("bob").doc("users/alice/anime_custom_lists/list-public").set({
    ownerUid: "alice", name: "Forged", private: false,
  }));
  await assertFails(db("bob").doc("users/alice/anime_custom_lists/list-public/items/22").set({
    animeId: "22",
  }));
  await assertFails(db("bob").doc("users/alice/custom_lists_meta/count").set({
    count: 99,
  }));
});

function pubgetUserToMap(overrides = {}) {
  return {
    email: "fan@example.com",
    username: "anime_fan",
    displayName: "Anime Fan",
    avatarUrl: "https://example.com/avatar.jpg",
    bio: "Mystery enthusiast",
    favoriteAnimes: ["Mystery"],
    profileVisibility: "public",
    activityVisibility: "public",
    whoCanMessageMe: "related",
    createdAt: Timestamp.now(),
    isProfileCompleted: true,
    hasSkippedOnboarding: false,
    ...overrides,
  };
}

test("PubgetUser.toMap() create and update persist displayName and whoCanMessageMe", async () => {
  const created = pubgetUserToMap();
  await seedUsername("carol", "anime_fan");
  await assertSucceeds(db("carol").doc("users/carol").set(created));
  const afterCreate = await db("carol").doc("users/carol").get();
  assert.equal(afterCreate.data().displayName, "Anime Fan");
  assert.equal(afterCreate.data().whoCanMessageMe, "related");
  assert.equal(afterCreate.data().username, "anime_fan");
  await assertSucceeds(db("carol").doc("users/carol").update({
    displayName: "Carol Fan",
    whoCanMessageMe: "friends",
  }));
  const afterUpdate = await db("carol").doc("users/carol").get();
  assert.equal(afterUpdate.data().displayName, "Carol Fan");
  assert.equal(afterUpdate.data().whoCanMessageMe, "friends");
  await assertFails(db("carol").doc("users/carol").update({ coinsBalance: 999999 }));
  await assertFails(db("carol").doc("users/carol").set({
    ...pubgetUserToMap({ coinsBalance: 50 }),
  }));
});

test("hakusho is not a moderator role and nested group games are client-unwritable", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("users/mallory").set({ username: "Mallory", coinsBalance: 0 });
    await admin.doc("groups/g1/members/mallory").set({
      userId: "mallory", groupId: "g1", role: "hakusho", displayName: "Mallory",
    });
    await admin.doc("groups/g1/requests/eve").set({
      userId: "eve", groupId: "g1", role: "member", requestId: "r1",
    });
    await admin.doc("groups/g1/games/legacy").set({ type: "guessCharacter" });
  });
  await assertFails(db("mallory").doc("groups/g1/requests/eve").get());
  await assertFails(db("mallory").doc("groups/g1/games/forged").set({ type: "guessCharacter" }));
  await assertFails(db("alice").doc("groups/g1/games/forged").set({ type: "guessCharacter" }));
  await assertFails(db("bob").doc("groups/g1/games/legacy").update({ type: "mafia" }));
  await assertFails(db("alice").doc("groups/g1/games/legacy").delete());
  await assertSucceeds(db("bob").doc("groups/g1/games/legacy").get());
  await assertFails(db("charlie").doc("groups/g1/games/legacy").get());
});

test("group bans are readable by manageMembers roles, not sensei/senpai/members", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g1/bans/carol").set({
      uid: "carol", bannedByUid: "alice", createdAt: new Date(),
    });
    await admin.doc("groups/g1/members/shogun").set({
      userId: "shogun", groupId: "g1", role: "shogun", displayName: "Shogun",
    });
    await admin.doc("groups/g1/members/commander").set({
      userId: "commander", groupId: "g1", role: "commander", displayName: "Commander",
    });
    await admin.doc("groups/g1/members/sensei").set({
      userId: "sensei", groupId: "g1", role: "sensei", displayName: "Sensei",
    });
    await admin.doc("groups/g1/members/senpai").set({
      userId: "senpai", groupId: "g1", role: "senpai", displayName: "Senpai",
    });
  });
  await assertSucceeds(db("alice").collection("groups/g1/bans").get());
  await assertSucceeds(db("shogun").doc("groups/g1/bans/carol").get());
  await assertSucceeds(db("commander").collection("groups/g1/bans").get());
  await assertFails(db("bob").doc("groups/g1/bans/carol").get());
  await assertFails(db("sensei").collection("groups/g1/bans").get());
  await assertFails(db("senpai").doc("groups/g1/bans/carol").get());
  await assertSucceeds(db("carol").doc("groups/g1/bans/carol").get());
});

test("message reports are readable by the reporter and not client-writable", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("groups/g1/messageReports/m1_bob").set({
      reporterId: "bob", messageId: "m1", reason: "spam", status: "open",
    });
  });
  await assertSucceeds(db("bob").doc("groups/g1/messageReports/m1_bob").get());
  await assertFails(db("alice").doc("groups/g1/messageReports/m1_bob").get());
  await assertFails(db("bob").doc("groups/g1/messageReports/forged").set({
    reporterId: "bob", messageId: "m2", reason: "spam", status: "open",
  }));
});

test("unapproved Reels are unreadable and reports are server-owned", async () => {
  // §15.18 — a reported/flagged Reel keeps `status: 'published'` so moderation
  // can restore it, but neither a direct read nor a list query may surface it.
  // And a report doc is written only by the `reportEdit` callable: a client
  // `create` used to bypass category validation, dedupe, and the rate limit.
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("edits/clean").set({
      creatorId: "alice", status: "published", moderationStatus: "approved",
      caption: "ok",
    });
    await admin.doc("edits/flagged").set({
      creatorId: "alice", status: "published", moderationStatus: "flagged",
      caption: "nope",
    });
    await admin.doc("edits/flagged/reports/bob").set({
      reporterId: "bob", category: "harassment", detail: "",
      createdAt: new Date(),
    });
  });
  await assertSucceeds(db("bob").doc("edits/clean").get());
  await assertFails(db("bob").doc("edits/flagged").get());
  await assertFails(
    db("bob").collection("edits").where("status", "==", "published").get(),
  );
  await assertSucceeds(
    db("bob")
      .collection("edits")
      .where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .get(),
  );
  await assertSucceeds(db("bob").doc("edits/flagged/reports/bob").get());
  await assertFails(db("mallory").doc("edits/flagged/reports/bob").get());
  await assertFails(db("bob").doc("edits/flagged/reports/bob").set({
    reporterId: "bob", category: "spam",
  }));
  await assertFails(db("mallory").doc("edits/clean/reports/mallory").set({
    reporterId: "mallory", category: "spam", detail: "x",
    createdAt: new Date(),
  }));
});

test("collection-group members queries only return the caller's own membership", async () => {
  await assertSucceeds(
    db("bob").collectionGroup("members").where("uid", "==", "bob").get(),
  );
  await assertFails(
    db("bob").collectionGroup("members").where("uid", "==", "alice").get(),
  );
  await assertFails(db("bob").collectionGroup("members").get());
  await assertSucceeds(db("bob").doc("groups/g1/members/alice").get());
});

test("anime hub aggregates are readable but never client-writable", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("anime_stats/16498").set({
      animeId: "16498", averageScore: 8.5, ratingCount: 2, scoreSum: 17,
      listedCount: 3,
      scoreDistribution: { "8": 1, "9": 1 },
      statusCounts: { watching: 1, completed: 2 },
    });
    await admin.doc("anime_stats/16498/reviews/alice").set({
      userId: "alice", overall: 8.5, comment: "Great",
    });
    await admin.doc("character_stats/luffy").set({
      characterId: "luffy", favoritesCount: 4, name: "Luffy",
    });
    await admin.doc("users/alice/anime_ratings/16498").set({
      userId: "alice", overall: 8.5,
    });
  });
  await assertSucceeds(db("bob").doc("anime_stats/16498").get());
  await assertSucceeds(db("bob").doc("anime_stats/16498/reviews/alice").get());
  await assertSucceeds(db("bob").doc("character_stats/luffy").get());
  await assertSucceeds(db("bob").doc("users/alice/anime_ratings/16498").get());
  await assertFails(db("alice").doc("anime_stats/16498").set({
    averageScore: 10, ratingCount: 99, scoreSum: 990,
  }));
  await assertFails(db("alice").doc("character_stats/luffy").set({
    favoritesCount: 99,
  }));
  await assertFails(db("alice").doc("users/alice/anime_ratings/16498").set({
    overall: 10,
  }));
  await assertFails(db("alice").doc("users/alice/animeHubRate/write").set({
    lastAt: new Date(),
  }));
  await assertFails(db("alice").doc("users/alice/animeListRate/entry").set({
    lastAt: Date.now(),
  }));
  await assertFails(db("alice").doc("anime_stats/16498/reviews/alice/reports/alice").set({
    reporterId: "alice",
    reason: "spam",
    createdAt: new Date(),
  }));
});

test("a client cannot forge the score distribution or the five-state breakdown", async () => {
  // The Anime Hub charts are required to read these server-side aggregates
  // rather than inferring them, which only holds if a client cannot write a
  // flattering number into them.
  await env.withSecurityRulesDisabled(async (context) => {
    await context.firestore().doc("anime_stats/16498").set({
      animeId: "16498",
      ratingCount: 2,
      listedCount: 1,
      scoreDistribution: { "9": 1 },
      statusCounts: { completed: 1 },
    });
  });
  await assertFails(db("alice").doc("anime_stats/16498").set({
    scoreDistribution: { "10": 5000 },
  }));
  await assertFails(db("alice").doc("anime_stats/16498").set({
    statusCounts: { completed: 5000 },
  }));
  await assertFails(db("alice").doc("anime_stats/16498").update({
    scoreDistribution: { "10": 5000 },
  }));
  await assertFails(db("alice").doc("anime_stats/16498").update({
    statusCounts: { completed: 5000 },
  }));
  await assertFails(db("alice").doc("anime_stats/16498").update({
    ratingCount: 5000,
  }));
  await assertFails(db("alice").doc("anime_stats/16498").update({
    listedCount: 5000,
  }));
  await assertFails(db("alice").doc("anime_stats/16498").delete());
  // A merge that only touches the aggregates is still a write.
  await assertFails(db("alice").doc("anime_stats/16498").set(
    { statusCounts: { completed: 5000 } },
    { merge: true },
  ));
  // The legitimate view still works after all of those attempts.
  const snap = await assertSucceeds(db("bob").doc("anime_stats/16498").get());
  assert.equal(snap.data().scoreDistribution["9"], 1);
  assert.equal(snap.data().statusCounts.completed, 1);
});

test("character discussions are readable by signed-in users and never client-writable", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("character_discussions/luffy/posts/p1").set({
      characterId: "luffy", userId: "alice", text: "Hi",
    });
  });
  await assertSucceeds(db("bob").doc("character_discussions/luffy/posts/p1").get());
  await assertFails(
    db("alice").doc("character_discussions/luffy/posts/p2").set({
      characterId: "luffy", userId: "alice", text: "Spoofed",
    }),
  );
  await assertFails(db("alice").doc("character_discussions/luffy/posts/p1").delete());
});

test("mafia history is participant-read only and never client-writable (SEC-H-01)", async () => {
  await assertSucceeds(db("alice").doc("mafia_history/h1").get());
  await assertSucceeds(db("bob").doc("mafia_history/h1").get());
  await assertFails(db("charlie").doc("mafia_history/h1").get());
  await assertFails(db("alice").doc("mafia_history/h1").set({
    gameId: "h1", winner: "mafias", players: ["alice"],
  }));
  await assertFails(db("alice").doc("mafia_history/other").get());
  await assertFails(db("alice").doc("mafia_history/h1").update({
    winner: "mafias",
  }));
});


test("Kirari documents and interactions are read-only to clients with publication privacy", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("kirari/r1").set({
      creatorId: "alice", status: "published", moderationStatus: "approved",
    });
    await admin.doc("kirari/r2").set({
      creatorId: "alice", status: "uploading", moderationStatus: "pending",
    });
    await admin.doc("kirari/r1/comments/c1").set({
      authorId: "alice", text: "hello", status: "published",
    });
    await admin.doc("kirari/r1/actions/alice_like").set({ uid: "alice", kind: "like" });
    await admin.doc("kirari/r1/playbackSessions/s1").set({ viewerId: "alice" });
    await admin.doc("kirariUploadLocks/alice").set({ reelId: "r2" });
    await admin.doc("kirariAppeals/r1_alice").set({
      reelId: "r1", uid: "alice", status: "pending", reason: "please review",
    });
    await admin.doc("kirariModerationQueue/reel_r1").set({
      reelId: "r1", status: "pending",
    });
  });
  await assertSucceeds(db("bob").doc("kirari/r1").get());
  await assertFails(db("bob").doc("kirari/r2").get());
  await assertSucceeds(db("alice").doc("kirari/r2").get());
  await assertFails(db("alice").doc("kirari/r1").update({ likesCount: 999 }));
  await assertFails(db("alice").doc("kirari/r3").set({
    creatorId: "alice", status: "published",
  }));
  await assertSucceeds(db("bob").doc("kirari/r1/comments/c1").get());
  await assertFails(db("bob").doc("kirari/r1/comments/c2").set({
    authorId: "bob", text: "forged",
  }));
  await assertSucceeds(db("alice").doc("kirari/r1/actions/alice_like").get());
  await assertFails(db("bob").doc("kirari/r1/actions/alice_like").get());
  await assertSucceeds(db("alice").doc("kirari/r1/playbackSessions/s1").get());
  await assertFails(db("bob").doc("kirari/r1/playbackSessions/s1").get());
  await assertFails(db("alice").doc("kirariUploadLocks/alice").get());
  await assertFails(db("alice").doc("kirariUploadLocks/alice").set({ reelId: "r3" }));
  await assertSucceeds(db("alice").doc("kirariAppeals/r1_alice").get());
  await assertFails(db("bob").doc("kirariAppeals/r1_alice").get());
  await assertFails(db("alice").doc("kirariAppeals/r1_bob").set({ uid: "alice", status: "approved" }));
  await assertFails(db("bob").doc("kirariModerationQueue/reel_r1").get());
  await assertFails(db("bob").doc("kirariModerationQueue/reel_r1").update({ status: "resolved" }));
});

test("Kirari seen markers are server-only", async () => {
  await assertFails(db("alice").doc("users/alice/kirariSeen/r1").set({
    seenAt: serverTimestamp(),
  }));
  await assertFails(db("bob").doc("users/alice/kirariSeen/r2").set({
    seenAt: serverTimestamp(),
  }));
  await assertFails(db("alice").doc("users/alice/kirariSeen/r3").set({
    seenAt: serverTimestamp(),
  }));
});

test("Kirari exposes only approved public reels and approved audio metadata", async () => {
  const guest = env.unauthenticatedContext().firestore();
  await assertSucceeds(guest.doc("kirari/reel-public").get());
  await assertFails(guest.doc("kirari/reel-review").get());
  await assertSucceeds(guest.doc("kirari/reel-public/comments/comment-public").get());
  await assertSucceeds(guest.doc("kirariAudio/track-approved").get());
  await assertFails(guest.doc("kirariAudio/track-pending").get());
  await assertFails(guest.doc("kirari/reel-public").update({ likesCount: 999 }));

  await assertSucceeds(db("bob").doc("kirari/reel-public").get());
  await assertFails(db("bob").doc("kirari/reel-review").get());
  await assertSucceeds(db("alice").doc("kirari/reel-review").get());
  await assertSucceeds(db("bob").doc("kirari/reel-public/comments/comment-public").get());
  await assertFails(db("bob").doc("kirari/reel-review/comments/comment-review").get());
  await assertFails(db("bob").doc("kirari/reel-public").update({ likesCount: 999 }));
  await assertFails(db("bob").doc("kirari/reel-public/comments/c1").set({
    authorId: "bob", text: "forged", status: "published",
  }));
  await assertSucceeds(db("bob").doc("kirariAudio/track-approved").get());
  await assertFails(db("bob").doc("kirariAudio/track-pending").get());
  await assertFails(db("alice").doc("kirariAudio/track-approved").update({
    status: "approved", allowReuse: true,
  }));
});

test("ready audio is readable by signed-in users; drafts and failures are not", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("reelAudios/ready1").set({ creatorId: "alice", status: "ready", usageCount: 3 });
    await admin.doc("reelAudios/processing1").set({ creatorId: "alice", status: "processing" });
    await admin.doc("reelAudios/failed1").set({ creatorId: "alice", status: "failed" });
  });

  await assertSucceeds(db("alice").doc("reelAudios/ready1").get());
  await assertFails(db("alice").doc("reelAudios/processing1").get());
  await assertFails(db("alice").doc("reelAudios/failed1").get());

  // Guests cannot read audio even when it is ready.
  const guest = env.unauthenticatedContext().firestore();
  await assertFails(guest.doc("reelAudios/ready1").get());
});

test("a ready-audio list query cannot smuggle out non-ready audio", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("reelAudios/l1").set({ creatorId: "alice", status: "ready", usageCount: 1 });
    await admin.doc("reelAudios/l2").set({ creatorId: "alice", status: "processing", usageCount: 9 });
  });

  // The rule is on resource.data, so Firestore rejects the query outright
  // rather than silently filtering.
  await assertFails(db("alice").collection("reelAudios").get());
  await assertFails(db("alice").collection("reelAudios").orderBy("usageCount", "desc").get());
});

test("audio documents and usage counters are server-owned", async () => {
  const alice = db("alice");
  await assertFails(alice.doc("reelAudios/new1").set({ creatorId: "alice", status: "ready" }));
  await assertFails(alice.doc("reelAudios/ready1").update({ usageCount: 9999 }));
  await assertFails(alice.doc("reelAudios/ready1").delete());
  await assertFails(
    alice.doc("reelAudios/ready1/reelAudioUsage/r1").set({ reelId: "r1" }),
  );
  await assertFails(
    alice.doc("reelAudios/ready1/reelAudioUsage/r1").update({ reelId: "r1" }),
  );
  await assertFails(alice.doc("reelAudios/ready1/reelAudioUsage/r1").delete());
});

test("a creator cannot promote their own audio by writing the status", async () => {
  await assertFails(
    db("alice").doc("reelAudios/processing1").update({ status: "ready", usageCount: 500 }),
  );
});

// §15 saved Reels. The server writes these from the save signal, so a client
// must not be able to forge a save list or read someone else's.
test("saved Reels are readable only by their owner and never client-writable", async () => {
  const alice = db("alice");
  const bob = db("bob");

  // Nobody may write their own save rows — the signal is the only entry point.
  await assertFails(alice.doc("savedReels/alice/items/e1").set({ editId: "e1" }));
  await assertFails(alice.doc("savedReels/alice/items/e1").update({ editId: "e2" }));
  await assertFails(alice.doc("savedReels/alice/items/e1").delete());

  // A client cannot write into someone else's save list either.
  await assertFails(bob.doc("savedReels/alice/items/e1").set({ editId: "e1" }));
  await assertFails(alice.doc("savedReels/alice").set({ uid: "alice" }));

  // Another signed-in user must not be able to list the owner's saves.
  await assertFails(bob.collection("savedReels/alice/items").get());
});

test("the mute list is self-scoped and server-owned", async () => {
  const alice = db("alice");
  const bob = db("bob");

  await assertFails(alice.doc("reelMutes/alice/creators/bob").set({ creatorId: "bob" }));
  await assertFails(alice.doc("reelMutes/alice/creators/bob").delete());
  await assertFails(alice.doc("reelMutes/bob/creators/carol").set({ creatorId: "carol" }));
  await assertFails(alice.doc("reelMutes/alice").set({ uid: "alice" }));

  await assertFails(bob.collection("reelMutes/alice/creators").get());
});


test("account moderation flags and block relationships are never client writable", async () => {
  await assertFails(db("alice").doc("users/alice").update({
    isBanned: true,
  }));
  await assertFails(db("alice").doc("users/alice").update({
    moderationState: "restricted",
    moderationReason: "forged",
    restrictedUntil: new Date(Date.now() + 60 * 60 * 1000),
  }));
  await assertFails(db("alice").doc("friendships/alice_bob").set({
    userA: "alice",
    userB: "bob",
    userIds: ["alice", "bob"],
    status: "blocked",
    blockedBy: "alice",
  }));
  await assertFails(db("bob").doc("friendships/alice_bob").update({
    status: "blocked",
    blockedBy: "bob",
  }));
});


test("a banned account cannot read group chat messages while a stale member record exists", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("groups/g1/bans/bob").set({ reason: "moderation" });
    await admin.doc("groups/g1/messages/ban-check").set({
      senderId: "alice", type: "text", text: "private group message",
      createdAt: Timestamp.now(),
    });
  });
  await assertFails(db("bob").doc("groups/g1/messages/ban-check").get());
  await assertSucceeds(db("alice").doc("groups/g1/messages/ban-check").get());
});



test("notification documents are private to their owner and server-write-only", async () => {
  await env.withSecurityRulesDisabled(async (context) => {
    const admin = context.firestore();
    await admin.doc("users/alice/notifications/n1").set({
      type: "private_message", targetId: "chat-alice-bob",
      metadata: { messageId: "m1" }, readAt: null,
    });
    await admin.doc("users/bob/notifications/n2").set({
      type: "friend_request", targetId: "friendship-1",
    });
    await admin.doc("users/alice/fcmTokens/token-a").set({
      uid: "alice", token: "private-fcm-token",
    });
  });
  await assertSucceeds(db("alice").doc("users/alice/notifications/n1").get());
  await assertFails(db("bob").doc("users/alice/notifications/n1").get());
  await assertFails(db("alice").doc("users/bob/notifications/n2").get());
  await assertFails(db("alice").doc("users/alice/notifications/n1").update({
    readAt: serverTimestamp(),
  }));
  await assertFails(db("alice").doc("users/alice/notifications/forged").set({
    type: "private_message", targetId: "other-user",
  }));
  await assertFails(db("alice").doc("users/alice/notifications/n1").delete());
  await assertFails(db("alice").doc("users/alice/fcmTokens/token-a").get());
});

test("notification preferences are owner-scoped and schema-validated", async () => {
  await assertSucceeds(db("alice").doc("users/alice").update({
    notificationPreferences: {
      pushEnabled: false,
      inAppEnabled: true,
      groups: true,
      privateMessages: false,
      social: true,
      content: true,
      events: false,
      system: true,
    },
  }));
  await assertFails(db("alice").doc("users/alice").update({
    notificationPreferences: { pushEnabled: "false" },
  }));
  await assertFails(db("alice").doc("users/alice").update({
    notificationPreferences: {
      pushEnabled: true,
      inAppEnabled: true,
      groups: true,
      privateMessages: true,
      social: true,
      content: true,
      events: true,
      system: true,
      arbitrary: "private",
    },
  }));
  await assertFails(db("bob").doc("users/alice").update({
    notificationPreferences: { pushEnabled: false },
  }));
});
