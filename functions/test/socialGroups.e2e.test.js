"use strict";

// Multi-user Prompt 20.1 E2E against the Firebase Emulator Suite.
// Covers server-authoritative group settings, unban, and roleplay
// character reservation. This is not hosted production E2E.

const assert = require("node:assert/strict");
const test = require("node:test");

process.env.FIRESTORE_EMULATOR_HOST =
  process.env.FIRESTORE_EMULATOR_HOST || "127.0.0.1:8080";
process.env.GCLOUD_PROJECT = process.env.GCLOUD_PROJECT || "demo-pubget-security";

const admin = require("firebase-admin");
if (admin.apps.length === 0) {
  admin.initializeApp({ projectId: "demo-pubget-security" });
}

const { createGroupsDomain } = require("../src/groupsDomain");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const FieldValue = admin.firestore.FieldValue;
const db = admin.firestore();

function auth(uid) {
  return { auth: { uid } };
}

function groups() {
  return createGroupsDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    randomUUID: () => "confirm-token",
    catalog: {
      getCharacter: async (id) => ({
        id,
        name: ({
          hero: "The Hero",
          mentor: "The Mentor",
          trickster: "The Trickster",
          rival: "The Rival",
        })[id] || "Catalog Character",
        imageUrl: `https://images.example.test/${id}.jpg`,
        animeIds: id === "outsider" ? ["anime-other"] : ["anime-1"],
      }),
      animeFamily: async (id) => ({ rootId: id, entryIds: [] }),
      searchRoleplayCharacters: async ({ query, page }) => ({
        items: query
          ? [{ id: query === "hero" ? "hero" : "rival", name: query === "hero" ? "The Hero" : "The Rival", imageUrl: "", animeIds: ["anime-1"] }]
          : [{ id: "hero", name: "The Hero", imageUrl: "", animeIds: ["anime-1"] }],
        page,
        hasNextPage: false,
        seasons: [],
      }),
      familyCharacters: async (animeId, { page }) => ({
        items: [{ id: "hero", name: "The Hero", imageUrl: "", animeIds: [animeId] }],
        page,
        hasNextPage: false,
        seasons: [],
      }),
    },
  });
}

async function seedUser(uid) {
  await db.doc(`users/${uid}`).set({ username: uid, customMaxMembersLimit: 0 });
}

async function createGroup(founder, type, maxMembers = 100) {
  const domain = groups();
  const roleplay = type === "animeRoleplay" || type === "openRoleplay";
  const result = await domain.createGroup({
    auth: { uid: founder },
    data: {
      name: `Group ${type}`,
      description: "",
      type,
      animeId: type === "animeRoleplay" ? "anime-1" : null,
      joinPolicy: "open",
      isSearchable: true,
      rules: "",
      maxMembers,
      character: roleplay ? { key: "mentor", name: "The Mentor" } : undefined,
    },
  });
  return result.groupId;
}

test.before(async () => {
  for (const uid of ["alice", "bob", "carol"]) await seedUser(uid);
});

test("group settings are updatable only by manageSettings holders", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "public");
  await domain.joinGroup({ ...auth("bob"), data: { groupId } });

  // Founder can update supported settings.
  await domain.updateGroupSettings({
    ...auth("alice"),
    data: { groupId, name: "Renamed", joinPolicy: "approval", rules: "Be kind" },
  });
  let group = (await db.doc(`groups/${groupId}`).get()).data();
  assert.equal(group.name, "Renamed");
  assert.equal(group.searchName, "renamed");
  assert.equal(group.joinPolicy, "approval");
  assert.equal(group.rules, "Be kind");

  // Plain member (no manageSettings) is rejected.
  await assert.rejects(
    domain.updateGroupSettings({
      ...auth("bob"),
      data: { groupId, name: "Hacked" },
    }),
    (error) => error.code === "permission-denied",
  );
  group = (await db.doc(`groups/${groupId}`).get()).data();
  assert.equal(group.name, "Renamed");

  // A shogun (default manageSettings holder) can update settings.
  await db.doc(`groups/${groupId}/members/bob`).update({ role: "shogun", rankV2: "shogun" });
  await domain.updateGroupSettings({
    ...auth("bob"),
    data: { groupId, description: "By shogun" },
  });
  group = (await db.doc(`groups/${groupId}`).get()).data();
  assert.equal(group.description, "By shogun");
});

test("unban is authorized and reversible", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "public");
  await domain.joinGroup({ ...auth("bob"), data: { groupId } });
  await domain.joinGroup({ ...auth("carol"), data: { groupId } });

  // Founder bans carol.
  await domain.banMember({ ...auth("alice"), data: { groupId, uid: "carol" } });
  assert.equal(
    (await db.doc(`groups/${groupId}/bans/carol`).get()).exists,
    true,
  );
  // Banned user cannot rejoin.
  await assert.rejects(
    domain.joinGroup({ ...auth("carol"), data: { groupId } }),
    (error) => error.code === "permission-denied",
  );

  // Unauthorized member cannot unban.
  await assert.rejects(
    domain.unbanMember({ ...auth("bob"), data: { groupId, uid: "carol" } }),
    (error) => error.code === "permission-denied",
  );
  assert.equal(
    (await db.doc(`groups/${groupId}/bans/carol`).get()).exists,
    true,
  );

  // Authorized moderator (founder) unbans; carol can rejoin.
  await domain.unbanMember({ ...auth("alice"), data: { groupId, uid: "carol" } });
  assert.equal(
    (await db.doc(`groups/${groupId}/bans/carol`).get()).exists,
    false,
  );
  await domain.joinGroup({ ...auth("carol"), data: { groupId } });
  assert.equal(
    (await db.doc(`groups/${groupId}/members/carol`).get()).exists,
    true,
  );
});

test("concurrent duplicate joins create one membership and increment the counter once", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "public");
  const request = { ...auth("bob"), data: { groupId } };

  const results = await Promise.allSettled([
    domain.joinGroup(request),
    domain.joinGroup(request),
  ]);

  assert.equal(results.filter((result) => result.status === "fulfilled").length, 2);
  assert.equal((await db.doc(`groups/${groupId}`).get()).data().membersCount, 2);
  assert.equal((await db.doc(`groups/${groupId}/members/bob`).get()).exists, true);
  const members = await db.collection(`groups/${groupId}/members`).get();
  assert.equal(members.size, 2);
});

test("concurrent joins cannot exceed the last available group seat", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "public", 2);

  const results = await Promise.allSettled([
    domain.joinGroup({ ...auth("bob"), data: { groupId } }),
    domain.joinGroup({ ...auth("carol"), data: { groupId } }),
  ]);

  assert.equal(results.filter((result) => result.status === "fulfilled").length, 1);
  const rejected = results.find((result) => result.status === "rejected");
  assert.equal(rejected.reason.code, "resource-exhausted");
  const group = (await db.doc(`groups/${groupId}`).get()).data();
  const members = await db.collection(`groups/${groupId}/members`).get();
  assert.equal(group.membersCount, 2);
  assert.equal(members.size, 2);
  assert.equal(
    Number((await db.doc(`groups/${groupId}/members/bob`).get()).exists) +
    Number((await db.doc(`groups/${groupId}/members/carol`).get()).exists),
    1,
  );
});

test("concurrent duplicate leaves remove membership and decrement the counter once", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "public");
  await domain.joinGroup({ ...auth("bob"), data: { groupId } });

  const results = await Promise.allSettled([
    domain.leaveGroup({ ...auth("bob"), data: { groupId } }),
    domain.leaveGroup({ ...auth("bob"), data: { groupId } }),
  ]);

  assert.equal(results.filter((result) => result.status === "fulfilled").length, 1);
  assert.equal((await db.doc(`groups/${groupId}`).get()).data().membersCount, 1);
  assert.equal((await db.doc(`groups/${groupId}/members/bob`).get()).exists, false);
  assert.equal((await db.collection(`groups/${groupId}/members`).get()).size, 1);
});

test("roleplay reservation is restricted to roleplay groups and enforces exclusivity", async () => {
  const domain = groups();
  const publicGroup = await createGroup("alice", "public");
  const rpGroup = await createGroup("alice", "openRoleplay");
  await domain.joinGroup({
    ...auth("bob"),
    data: { groupId: rpGroup, characterKey: "hero", character: { name: "The Hero" } },
  });
  await domain.joinGroup({
    ...auth("carol"),
    data: {
      groupId: rpGroup,
      characterKey: "trickster",
      character: { name: "The Trickster" },
    },
  });

  // Non-roleplay group rejects reservation.
  await assert.rejects(
    domain.reserveRoleplayCharacter({
      ...auth("alice"),
      data: {
        groupId: publicGroup,
        characterKey: "hero",
        character: { name: "The Hero" },
      },
    }),
    (error) => error.code === "failed-precondition",
  );

  // Member reserves a valid character in a roleplay group.
  await domain.reserveRoleplayCharacter({
    ...auth("bob"),
    data: { groupId: rpGroup, characterKey: "hero", character: { name: "The Hero" } },
  });
  const member = (await db.doc(`groups/${rpGroup}/members/bob`).get()).data();
  assert.equal(member.roleplayCharacter.key, "hero");
  assert.equal(member.roleplayCharacter.name, "The Hero");

  // Another member cannot take a reserved character.
  await assert.rejects(
    domain.reserveRoleplayCharacter({
      ...auth("carol"),
      data: { groupId: rpGroup, characterKey: "hero", character: { name: "The Hero" } },
    }),
    (error) => error.code === "already-exists",
  );

  // Owner releases; the character becomes available again.
  await domain.releaseRoleplayCharacter({
    ...auth("bob"),
    data: { groupId: rpGroup, characterKey: "hero" },
  });
  assert.equal(
    (await db.doc(`groups/${rpGroup}/characters/hero`).get()).exists,
    false,
  );
  await domain.reserveRoleplayCharacter({
    ...auth("carol"),
    data: { groupId: rpGroup, characterKey: "hero", character: { name: "The Hero" } },
  });
  const carol = (await db.doc(`groups/${rpGroup}/members/carol`).get()).data();
  assert.equal(carol.roleplayCharacter.key, "hero");

  // A stale member pointer must not release a character that now belongs to
  // another member. This is defensive against inconsistent legacy snapshots.
  await db.doc(`groups/${rpGroup}/members/bob`).update({
    roleplayCharacter: { key: "hero", name: "The Hero" },
  });
  await domain.leaveGroup({ ...auth("bob"), data: { groupId: rpGroup } });
  const retainedReservation = await db.doc(`groups/${rpGroup}/characters/hero`).get();
  assert.equal(retainedReservation.exists, true);
  assert.equal(retainedReservation.data().reservedByUid, "carol");
});


test("roleplay reservations use canonical catalog identity, not client-supplied names", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "openRoleplay");
  await domain.joinGroup({
    ...auth("bob"),
    data: { groupId, characterKey: "hero", character: { name: "The Hero" } },
  });
  await domain.reserveRoleplayCharacter({
    ...auth("bob"),
    data: {
      groupId,
      characterKey: "hero",
      character: { key: "hero", name: "Spoofed Admin", avatarUrl: "https://evil.test/x.png" },
    },
  });
  const member = (await db.doc(`groups/${groupId}/members/bob`).get()).data();
  const reservation = (await db.doc(`groups/${groupId}/characters/hero`).get()).data();
  assert.equal(member.roleplayCharacter.name, "The Hero");
  assert.equal(member.roleplayCharacter.avatarUrl, "https://images.example.test/hero.jpg");
  assert.equal(reservation.name, "The Hero");
});

test("anime roleplay rejects characters outside the linked anime family", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "animeRoleplay");
  await assert.rejects(
    domain.joinGroup({
      ...auth("bob"),
      data: { groupId, characterKey: "outsider", character: { name: "Outsider" } },
    }),
    (error) => error.code === "invalid-argument",
  );
  assert.equal(
    (await db.doc(`groups/${groupId}/members/bob`).get()).exists,
    false,
  );
});

test("anime roleplay catalog cannot be switched to another anime by the client", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "animeRoleplay");
  await domain.joinGroup({
    ...auth("bob"),
    data: { groupId, characterKey: "hero", character: { name: "The Hero" } },
  });
  await assert.rejects(
    domain.browseRoleplayCharacters({
      ...auth("bob"),
      data: { groupId, animeId: "anime-other", query: "hero" },
    }),
    (error) => error.code === "failed-precondition",
  );
});

test("concurrent roleplay reservations have one owner and one winner", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "openRoleplay");
  await domain.joinGroup({
    ...auth("bob"),
    data: { groupId, characterKey: "hero", character: { name: "The Hero" } },
  });
  await domain.joinGroup({
    ...auth("carol"),
    data: { groupId, characterKey: "trickster", character: { name: "The Trickster" } },
  });
  const results = await Promise.allSettled([
    domain.reserveRoleplayCharacter({
      ...auth("bob"),
      data: { groupId, characterKey: "rival" },
    }),
    domain.reserveRoleplayCharacter({
      ...auth("carol"),
      data: { groupId, characterKey: "rival" },
    }),
  ]);
  assert.equal(results.filter((item) => item.status === "fulfilled").length, 1);
  assert.equal(results.filter((item) => item.status === "rejected").length, 1);
  const reservation = (await db.doc(`groups/${groupId}/characters/rival`).get()).data();
  assert.ok(["bob", "carol"].includes(reservation.reservedByUid));
  const owner = reservation.reservedByUid;
  assert.equal(
    (await db.doc(`groups/${groupId}/members/${owner}`).get()).data()
      .roleplayCharacter.key,
    "rival",
  );
});

test("stale character pointers never delete another member's reservation", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "openRoleplay");
  await domain.joinGroup({
    ...auth("bob"),
    data: { groupId, characterKey: "hero", character: { name: "The Hero" } },
  });
  await domain.joinGroup({
    ...auth("carol"),
    data: { groupId, characterKey: "trickster", character: { name: "The Trickster" } },
  });
  await db.doc(`groups/${groupId}/members/bob`).update({
    roleplayCharacter: { key: "rival", name: "Stale pointer" },
  });
  await db.doc(`groups/${groupId}/characters/rival`).set({
    reservedByUid: "carol",
    name: "The Rival",
  });
  await domain.reserveRoleplayCharacter({
    ...auth("bob"),
    data: { groupId, characterKey: "hero" },
  });
  assert.equal(
    (await db.doc(`groups/${groupId}/characters/rival`).get()).data().reservedByUid,
    "carol",
  );
  await db.doc(`groups/${groupId}/members/bob`).update({
    roleplayCharacter: { key: "rival", name: "Stale pointer" },
  });
  await domain.releaseRoleplayCharacter({
    ...auth("bob"),
    data: { groupId, characterKey: "rival" },
  });
  assert.equal(
    (await db.doc(`groups/${groupId}/characters/rival`).get()).data().reservedByUid,
    "carol",
  );
  assert.equal(
    (await db.doc(`groups/${groupId}/members/bob`).get()).data().roleplayCharacter,
    null,
  );
});

test("group-scoped roleplay catalog is member-gated and reservation lookup reveals IDs only", async () => {
  const domain = groups();
  const groupId = await createGroup("alice", "openRoleplay");
  await assert.rejects(
    domain.browseRoleplayCharacters({
      ...auth("mallory"),
      data: { groupId, query: "hero" },
    }),
    (error) => error.code === "permission-denied",
  );
  await domain.joinGroup({
    ...auth("bob"),
    data: { groupId, characterKey: "hero", character: { name: "The Hero" } },
  });
  await assert.rejects(
    domain.browseRoleplayCharacters({
      ...auth("mallory"),
      data: { groupId, query: "hero" },
    }),
    (error) => error.code === "permission-denied",
  );
  await assert.rejects(
    domain.reserveRoleplayCharacter({
      ...auth("mallory"),
      data: { groupId, characterKey: "rival" },
    }),
    (error) => error.code === "permission-denied",
  );
  assert.equal(
    (await db.doc(`groups/${groupId}/characters/rival`).get()).exists,
    false,
  );
  const reserved = await domain.reservedCharacterKeys({
    ...auth("mallory"),
    data: { groupId },
  });
  assert.deepEqual(reserved.reservedKeys, ["hero", "mentor"]);
  assert.equal(Object.hasOwn(reserved, "owners"), false);
});
