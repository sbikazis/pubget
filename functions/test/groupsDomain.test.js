"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  ROLE_PERMISSIONS,
  createGroupsDomain,
  entitledMaxMembers,
  normalizeRole,
  resolveMaxMembers,
} = require("../src/groupsDomain");
const { computeAutoSeatAssignments } = require("../src/pubgetRanks");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

function handlers() {
  return createGroupsDomain({
    db: {},
    FieldValue: {},
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
}

test("group callables reject unauthenticated requests before database access", async () => {
  await assert.rejects(
    handlers().createGroup({ data: {} }),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    handlers().leaveGroup({ data: { groupId: "g1" } }),
    (error) => error.code === "unauthenticated",
  );
});

test("anime roleplay requires a trusted anime identifier", async () => {
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: {
        name: "Roleplay",
        description: "",
        type: "animeRoleplay",
        animeId: null,
        joinPolicy: "open",
        isSearchable: true,
        rules: "",
        maxMembers: 100,
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("auto seats replace legacy invite thresholds", () => {
  assert.equal(normalizeRole("member"), "ronin");
  assert.equal(normalizeRole("senpai"), "gokenin");
  const now = Date.now();
  const day = 24 * 60 * 60 * 1000;
  const result = computeAutoSeatAssignments([
    { uid: "owner", role: "mikado", isManualRole: true, joinedAt: now - day * 10 },
    { uid: "inviter", role: "ronin", joinedAt: now - day * 10 },
    { uid: "a", role: "ronin", invitedBy: "inviter", joinedAt: now - day * 2 },
  ], new Set(), now);
  assert.equal(result.assignments.inviter, "daimyo");
});

test("mikado permissions include all sensitive group actions", () => {
  assert.ok(ROLE_PERMISSIONS.mikado.includes("kickBan"));
  assert.ok(ROLE_PERMISSIONS.mikado.includes("manageRoles"));
  assert.ok(ROLE_PERMISSIONS.mikado.includes("manageSettings"));
  assert.deepEqual(ROLE_PERMISSIONS.ronin, []);
});

test("group capacity is server-entitled, not client-chosen", () => {
  assert.equal(entitledMaxMembers({}), 100);
  assert.equal(entitledMaxMembers({ customMaxMembersLimit: 0 }), 100);
  assert.equal(entitledMaxMembers({ customMaxMembersLimit: 350 }), 350);
  assert.equal(entitledMaxMembers({ customMaxMembersLimit: 999 }), 500);
  assert.equal(entitledMaxMembers({ customMaxMembersLimit: -4 }), 100);
});

test("group settings, unban, and roleplay callables authenticate first", async () => {
  await assert.rejects(
    handlers().updateGroupSettings({ data: { groupId: "g1", name: "x" } }),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    handlers().unbanMember({ data: { groupId: "g1", uid: "u2" } }),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    handlers().reserveRoleplayCharacter({ data: { groupId: "g1" } }),
    (error) => error.code === "unauthenticated",
  );
});

test("group settings validation runs before any database access", async () => {
  await assert.rejects(
    handlers().updateGroupSettings({
      auth: { uid: "alice" },
      data: { groupId: "g1" },
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    handlers().updateGroupSettings({
      auth: { uid: "alice" },
      data: { groupId: "g1", joinPolicy: "bogus" },
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    handlers().updateGroupSettings({
      auth: { uid: "alice" },
      data: { groupId: "g1", isSearchable: "yes" },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("roleplay reservation rejects incomplete character payloads", async () => {
  await assert.rejects(
    handlers().reserveRoleplayCharacter({
      auth: { uid: "alice" },
      data: {
        groupId: "g1",
        characterKey: "hero",
        character: { name: "" },
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("public groups reject a founder character payload", async () => {
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: {
        name: "Public",
        description: "",
        type: "public",
        joinPolicy: "approval",
        isSearchable: true,
        rules: "",
        characterKey: "hero",
        character: { name: "The Hero", avatarUrl: "" },
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("anime roleplay create requires a founder character", async () => {
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: {
        name: "Roleplay",
        description: "",
        type: "animeRoleplay",
        animeId: "52991",
        joinPolicy: "approval",
        isSearchable: true,
        rules: "",
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("createGroup rejects local file paths as image URLs", async () => {
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: {
        name: "Crew",
        description: "",
        type: "public",
        joinPolicy: "open",
        isSearchable: true,
        rules: "",
        imageUrl: "/data/user/0/cache/x.jpg",
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("promoteGroup authenticates first", async () => {
  await assert.rejects(
    handlers().promoteGroup({ data: { groupId: "g1" } }),
    (error) => error.code === "unauthenticated",
  );
});

test("promoteGroup is founder-only, server-priced, and debits coins", async () => {
  const store = {
    "groups/g1": { founderId: "alice", isPromoted: false },
    "users/alice": { coinsBalance: 200 },
  };
  function refFor(path) {
    const id = path.split("/").pop();
    return {
      id,
      path,
      collection(name) {
        return {
          doc(docId) {
            const next = docId || `auto-${Object.keys(store).length}`;
            return refFor(`${path}/${name}/${next}`);
          },
        };
      },
    };
  }
  const db = {
    collection(name) {
      return { doc: (id) => refFor(`${name}/${id}`) };
    },
    runTransaction: async (fn) => fn({
      get: async (ref) => ({
        exists: Object.prototype.hasOwnProperty.call(store, ref.path),
        data: () => store[ref.path],
      }),
      update: (ref, data) => {
        store[ref.path] = Object.assign({}, store[ref.path], data);
      },
      create: (ref, data) => {
        store[ref.path] = data;
      },
    }),
  };
  const domain = createGroupsDomain({
    db,
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
  const result = await domain.promoteGroup({
    auth: { uid: "alice" },
    data: { groupId: "g1" },
  });
  assert.equal(result.ok, true);
  assert.equal(result.cost, 120);
  assert.equal(result.days, 7);
  assert.equal(store["users/alice"].coinsBalance, 80);
  assert.equal(store["groups/g1"].isPromoted, true);
  assert.ok(store["groups/g1"].promotionExpiresAt instanceof Date);

  await assert.rejects(
    domain.promoteGroup({
      auth: { uid: "mallory" },
      data: { groupId: "g1" },
    }),
    (error) => error.code === "permission-denied",
  );

  store["users/alice"].coinsBalance = 10;
  await assert.rejects(
    domain.promoteGroup({
      auth: { uid: "alice" },
      data: { groupId: "g1" },
    }),
    (error) => error.code === "failed-precondition",
  );
});

function fakeDb(store) {
  function refFor(path) {
    const id = path.split("/").pop();
    return {
      id,
      path,
      collection(name) {
        return {
          doc(docId) {
            const next = docId || `auto-${Object.keys(store).length}`;
            return refFor(`${path}/${name}/${next}`);
          },
        };
      },
      get: async () => ({
        exists: Object.prototype.hasOwnProperty.call(store, path),
        data: () => store[path],
      }),
    };
  }
  return {
    collection(name) {
      return { doc: (id) => refFor(`${name}/${id}`) };
    },
    runTransaction: async (fn) => fn({
      get: async (ref) => ({
        exists: Object.prototype.hasOwnProperty.call(store, ref.path),
        data: () => store[ref.path],
      }),
      create: (ref, data) => {
        store[ref.path] = data;
      },
      set: (ref, data) => {
        store[ref.path] = data;
      },
      update: (ref, data) => {
        store[ref.path] = Object.assign({}, store[ref.path], data);
      },
      delete: (ref) => {
        delete store[ref.path];
      },
    }),
  };
}

test("membership mutations fail closed once group cleanup is pending", async () => {
  const store = {
    "groups/g1": {
      founderId: "founder",
      deletionPending: true,
      joinPolicy: "approval",
      membersCount: 2,
      maxMembers: 20,
      type: "public",
    },
    "groups/g1/members/founder": {
      uid: "founder",
      role: "mikado",
      rankV2: "mikado",
    },
    "groups/g1/members/bob": {
      uid: "bob",
      role: "ronin",
      rankV2: "ronin",
    },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
  });

  await assert.rejects(
    domain.joinGroup({ auth: { uid: "carol" }, data: { groupId: "g1" } }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    domain.requestToJoin({ auth: { uid: "carol" }, data: { groupId: "g1" } }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    domain.leaveGroup({ auth: { uid: "bob" }, data: { groupId: "g1" } }),
    (error) => error.code === "failed-precondition",
  );

  assert.equal(store["groups/g1"].membersCount, 2);
  assert.equal(store["groups/g1/members/bob"] !== undefined, true);
  assert.equal(store["groups/g1/members/carol"], undefined);
  assert.equal(store["groups/g1/requests/carol"], undefined);
});

test("roleplay reservation and release fail closed during group deletion", async () => {
  const store = {
    "groups/g1": { type: "openRoleplay", deletionPending: true },
    "groups/g1/members/alice": {
      uid: "alice",
      roleplayCharacter: { key: "hero", name: "Hero" },
    },
    "groups/g1/characters/hero": { reservedByUid: "alice", name: "Hero" },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    catalog: {
      getCharacter: async (id) => ({ id, name: "New character", imageUrl: "" }),
    },
  });

  await assert.rejects(
    domain.reserveRoleplayCharacter({
      auth: { uid: "alice" },
      data: {
        groupId: "g1",
        characterKey: "new",
        character: { key: "new", name: "New character", avatarUrl: "" },
      },
    }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    domain.releaseRoleplayCharacter({
      auth: { uid: "alice" },
      data: { groupId: "g1", characterKey: "hero" },
    }),
    (error) => error.code === "failed-precondition",
  );

  assert.equal(store["groups/g1/characters/hero"].reservedByUid, "alice");
  assert.equal(store["groups/g1/members/alice"].roleplayCharacter.key, "hero");
  assert.equal(store["groups/g1/characters/new"], undefined);
});

test("reserving a new character never deletes a different member's stale reservation", async () => {
  const store = {
    "groups/g1": { type: "openRoleplay" },
    "groups/g1/members/alice": {
      uid: "alice",
      roleplayCharacter: { key: "old", name: "Old character" },
    },
    "groups/g1/characters/old": {
      reservedByUid: "bob",
      name: "Old character",
    },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    catalog: {
      getCharacter: async (id) => ({
        id,
        name: "New character",
        imageUrl: "",
      }),
    },
  });

  await domain.reserveRoleplayCharacter({
    auth: { uid: "alice" },
    data: {
      groupId: "g1",
      characterKey: "new",
      character: { key: "new", name: "New character", avatarUrl: "" },
    },
  });

  assert.equal(store["groups/g1/characters/old"].reservedByUid, "bob");
  assert.equal(store["groups/g1/characters/new"].reservedByUid, "alice");
  assert.equal(
    store["groups/g1/members/alice"].roleplayCharacter.key,
    "new",
  );
});

test("roleplay reservations reject character IDs outside the canonical catalog", async () => {
  const store = {
    "groups/g1": { type: "openRoleplay" },
    "groups/g1/members/alice": { uid: "alice" },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    catalog: { getCharacter: async () => null },
  });

  await assert.rejects(
    domain.reserveRoleplayCharacter({
      auth: { uid: "alice" },
      data: {
        groupId: "g1",
        characterKey: "fake:1",
        character: { key: "fake:1", name: "Made up", avatarUrl: "" },
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("anime roleplay reservations reject characters outside the linked anime family", async () => {
  const store = {
    "groups/g1": { type: "animeRoleplay", animeId: "jikan:21" },
    "groups/g1/members/alice": { uid: "alice" },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    catalog: {
      getCharacter: async (id) => ({
        id,
        name: "Outsider",
        imageUrl: "",
        animeIds: ["jikan:999"],
      }),
      familyCharacters: async () => ({
        items: [],
        hasNextPage: false,
      }),
    },
  });

  await assert.rejects(
    domain.reserveRoleplayCharacter({
      auth: { uid: "alice" },
      data: {
        groupId: "g1",
        characterKey: "jikan:123",
        character: { key: "jikan:123", name: "Outsider", avatarUrl: "" },
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("acceptJoinRequest leaves a conflicting roleplay request pending", async () => {
  const store = {
    "groups/g1": {
      joinPolicy: "approval",
      membersCount: 2,
      maxMembers: 100,
      type: "openRoleplay",
    },
    "groups/g1/members/founder": {
      uid: "founder",
      role: "mikado",
      rankV2: "mikado",
    },
    "groups/g1/roles/mikado": {
      name: "mikado",
      permissions: ROLE_PERMISSIONS.mikado,
    },
    "groups/g1/requests/alice": {
      uid: "alice",
      status: "pending",
      roleplayCharacter: {
        key: "hero",
        name: "Hero",
        avatarUrl: "",
      },
    },
    "groups/g1/characters/hero": {
      reservedByUid: "bob",
      name: "Hero",
    },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
  });

  await assert.rejects(
    domain.acceptJoinRequest({
      auth: { uid: "founder" },
      data: { groupId: "g1", uid: "alice" },
    }),
    (error) => error.code === "already-exists",
  );

  assert.equal(store["groups/g1/requests/alice"].status, "pending");
  assert.equal(store["groups/g1/characters/hero"].reservedByUid, "bob");
  assert.equal(store["groups/g1/members/alice"], undefined);
});

test("joinGroup retry after a committed membership does not replay achievements", async () => {
  const store = {
    "groups/g1": {
      type: "public",
      joinPolicy: "open",
      membersCount: 1,
      maxMembers: 100,
    },
  };
  let achievementCalls = 0;
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    achievements: {
      evaluate: async () => {
        achievementCalls += 1;
        throw new Error("achievement service unavailable");
      },
    },
  });
  const request = { auth: { uid: "alice" }, data: { groupId: "g1" } };

  await domain.joinGroup(request);
  await domain.joinGroup(request);

  assert.ok(store["groups/g1/members/alice"]);
  assert.equal(store["groups/g1"].membersCount, 2);
  assert.equal(achievementCalls, 1);
});

test("createGroup idempotency returns the committed group without replaying achievements", async () => {
  const store = { "users/alice": {} };
  let achievementCalls = 0;
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
    achievements: {
      evaluate: async () => {
        achievementCalls += 1;
        throw new Error("achievement service unavailable");
      },
    },
  });
  const request = {
    auth: { uid: "alice" },
    data: {
      name: "Retry Safe",
      description: "",
      type: "public",
      animeId: null,
      joinPolicy: "open",
      isSearchable: true,
      rules: "",
      idempotencyKey: "create-retry-key",
    },
  };

  const first = await domain.createGroup(request);
  const retry = await domain.createGroup(request);

  assert.equal(first.ok, true);
  assert.equal(retry.ok, true);
  assert.equal(retry.groupId, first.groupId);
  assert.equal(achievementCalls, 1);
  assert.equal(
    Object.keys(store).filter((key) => key.startsWith("groups/") &&
      key.split("/").length === 2).length,
    1,
  );
});

test("createGroup persists welcomeMessage and chatBackgroundUrl", async () => {
  const store = { "users/alice": {} };
  const db = fakeDb(store);
  const domain = createGroupsDomain({
    db,
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
  const result = await domain.createGroup({
    auth: { uid: "alice" },
    data: {
      name: "Knights",
      description: "",
      type: "public",
      animeId: null,
      joinPolicy: "approval",
      isSearchable: true,
      rules: "Be kind",
      welcomeMessage: "  Welcome aboard!  ",
      chatBackgroundUrl: "https://cdn.example.com/bg.jpg",
    },
  });
  assert.equal(result.ok, true);
  const group = store[`groups/${result.groupId}`];
  assert.equal(group.welcomeMessage, "Welcome aboard!");
  assert.equal(group.chatBackgroundUrl, "https://cdn.example.com/bg.jpg");
  assert.equal(group.membersCount, 1);
  assert.ok(store[`groups/${result.groupId}/members/alice`]);
});

test("createGroup validates welcome fields before database access", async () => {
  const base = {
    name: "Knights",
    description: "",
    type: "public",
    animeId: null,
    joinPolicy: "open",
    isSearchable: true,
    rules: "",
  };
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: Object.assign({}, base, { welcomeMessage: "x".repeat(501) }),
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: Object.assign({}, base, { welcomeMessage: { not: "a string" } }),
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: Object.assign({}, base, { chatBackgroundUrl: "ftp://cdn.example.com/bg.jpg" }),
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: Object.assign({}, base, { chatBackgroundUrl: "https://cdn.example.com/bad bg.jpg" }),
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("joinGroup writes the group welcome message as a system chat message", async () => {
  const store = {
    "groups/g1": {
      joinPolicy: "open",
      membersCount: 0,
      maxMembers: 100,
      type: "public",
      name: "Crew",
      welcomeMessage: "Welcome to the crew!",
    },
  };
  const db = fakeDb(store);
  const domain = createGroupsDomain({
    db,
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
  await domain.joinGroup({ auth: { uid: "bob" }, data: { groupId: "g1" } });
  assert.ok(store["groups/g1/members/bob"]);
  assert.equal(store["groups/g1"].membersCount, 1);
  const messages = Object.entries(store)
    .filter(([key]) => key.startsWith("groups/g1/messages/"))
    .map(([, value]) => value);
  assert.equal(messages.length, 1);
  assert.equal(messages[0].type, "system");
  assert.equal(messages[0].text, "Welcome to the crew!");
  assert.equal(messages[0].senderId, "system");
  assert.equal(messages[0].senderName, "Pubget");
});

test("joinGroup writes no system message without a welcomeMessage", async () => {
  const store = {
    "groups/g1": {
      joinPolicy: "open",
      membersCount: 0,
      maxMembers: 100,
      type: "public",
    },
  };
  const db = fakeDb(store);
  const domain = createGroupsDomain({
    db,
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
  await domain.joinGroup({ auth: { uid: "bob" }, data: { groupId: "g1" } });
  assert.equal(
    Object.keys(store).filter((key) => key.includes("/messages/")).length,
    0,
  );
});

test("acceptJoinRequest writes the welcome message for the accepted member", async () => {
  const store = {
    "groups/g1": {
      joinPolicy: "approval",
      membersCount: 1,
      maxMembers: 100,
      type: "public",
      name: "Crew",
      welcomeMessage: "Glad you joined!",
    },
    "groups/g1/members/alice": { uid: "alice", role: "mikado", rankV2: "mikado" },
    "groups/g1/roles/mikado": { name: "mikado", permissions: ROLE_PERMISSIONS.mikado },
    "groups/g1/requests/bob": { status: "pending", roleplayCharacter: null },
  };
  const db = fakeDb(store);
  let achievementCalls = 0;
  const domain = createGroupsDomain({
    db,
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
    achievements: {
      evaluate: async () => {
        achievementCalls += 1;
        throw new Error("achievement service unavailable");
      },
    },
  });
  await domain.acceptJoinRequest({
    auth: { uid: "alice" },
    data: { groupId: "g1", uid: "bob" },
  });
  assert.ok(store["groups/g1/members/bob"]);
  assert.equal(store["groups/g1/requests/bob"].status, "accepted");
  assert.equal(store["groups/g1/requests/bob"].decidedBy, "alice");
  assert.equal(store["groups/g1"].membersCount, 2);
  const messages = Object.entries(store)
    .filter(([key]) => key.startsWith("groups/g1/messages/"))
    .map(([, value]) => value);
  assert.equal(messages.length, 1);
  assert.equal(messages[0].type, "system");
  assert.equal(messages[0].text, "Glad you joined!");
  assert.equal(messages[0].senderId, "system");
  assert.equal(achievementCalls, 1);

  // Retrying after the transaction committed is a successful no-op.
  await domain.acceptJoinRequest({
    auth: { uid: "alice" },
    data: { groupId: "g1", uid: "bob" },
  });
  assert.equal(achievementCalls, 1);
  assert.equal(
    Object.keys(store).filter((key) => key.startsWith("groups/g1/messages/")).length,
    1,
  );
});
test("rejectJoinRequest keeps a decision record for the applicant notification trigger", async () => {
  const store = {
    "groups/g1": {
      joinPolicy: "approval",
      membersCount: 1,
      maxMembers: 100,
      type: "public",
    },
    "groups/g1/members/alice": { uid: "alice", role: "mikado", rankV2: "mikado" },
    "groups/g1/roles/mikado": { name: "mikado", permissions: ROLE_PERMISSIONS.mikado },
    "groups/g1/requests/bob": { uid: "bob", status: "pending" },
  };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
  });

  await domain.rejectJoinRequest({
    auth: { uid: "alice" },
    data: { groupId: "g1", uid: "bob" },
  });

  assert.equal(store["groups/g1/requests/bob"].status, "rejected");
  assert.equal(store["groups/g1/requests/bob"].decidedBy, "alice");
  assert.equal(store["groups/g1/requests/bob"].decidedAt, "SERVER_TIMESTAMP");
  assert.equal(store["groups/g1"].membersCount, 1);

  // Repeating the same decision after a committed response is idempotent.
  await domain.rejectJoinRequest({
    auth: { uid: "alice" },
    data: { groupId: "g1", uid: "bob" },
  });
  assert.equal(store["groups/g1/requests/bob"].status, "rejected");
});

test("a founder may ask for a smaller group than they are entitled to, never a larger one", () => {
  const account = { customMaxMembersLimit: 350 };
  assert.equal(resolveMaxMembers(account, 200), 200);
  assert.equal(resolveMaxMembers(account, 999), 350);
  assert.equal(resolveMaxMembers(account, undefined), 350);
  assert.equal(resolveMaxMembers(account, "not-a-number"), 350);
  assert.equal(resolveMaxMembers(account, 1), 2);
  assert.equal(resolveMaxMembers({}, 999), 100);
});

test("the member limit a wizard renders is the account's own entitlement", async () => {
  const domain = createGroupsDomain({
    db: {
      collection: () => ({
        doc: () => ({
          get: async () => ({ exists: true, data: () => ({ customMaxMembersLimit: 250 }) }),
        }),
      }),
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
  const answer = await domain.createGroupEntitlements({ auth: { uid: "alice" } });
  assert.equal(answer.maxMembers, 250);
  assert.equal(answer.canCreateGroups, true);
});

test("catalog browsing authenticates and is unavailable without a catalog", async () => {
  const domain = handlers();
  await assert.rejects(
    domain.browseAnimeCatalog({ data: {} }),
    (error) => error.code === "unauthenticated",
  );
  await assert.rejects(
    domain.browseAnimeCatalog({ auth: { uid: "alice" }, data: {} }),
    (error) => error.code === "unavailable",
  );
  await assert.rejects(
    domain.browseRoleplayCharacters({ auth: { uid: "alice" }, data: {} }),
    (error) => error.code === "unavailable",
  );
});

test("a browse page is bounded and the catalog is asked, not the device", async () => {
  const seen = [];
  const domain = createGroupsDomain({
    db: {},
    FieldValue: {},
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
    catalog: {
      browseAnime: async (request) => {
        seen.push(request);
        return [
          { id: "jikan:1", title: "One Piece", type: "TV", year: 1999, genres: [] },
        ];
      },
      animeToPublicSearchItem: (anime) => ({ id: anime.id, title: anime.title }),
    },
  });

  const answer = await domain.browseAnimeCatalog({
    auth: { uid: "alice" },
    data: { kind: "airing", page: 900, limit: 900 },
  });

  assert.equal(seen[0].page, 20);
  assert.equal(seen[0].limit, 25);
  assert.equal(seen[0].kind, "airing");
  assert.equal(answer.page, 20);
  assert.deepEqual(answer.items, [{ id: "jikan:1", title: "One Piece" }]);
});

test("a bound group asks for the whole work, an open one for the catalog", async () => {
  const seen = [];
  const domain = createGroupsDomain({
    db: {},
    FieldValue: {},
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
    catalog: {
      familyCharacters: async (animeId, options) => {
        seen.push({ animeId, options });
        return { items: [{ id: "luffy", name: "Luffy" }], page: 1, hasNextPage: false, seasons: [] };
      },
      searchRoleplayCharacters: async (options) => {
        seen.push({ open: true, options });
        return { items: [], page: 1, hasNextPage: false };
      },
    },
  });

  await domain.browseRoleplayCharacters({
    auth: { uid: "alice" },
    data: { animeId: "jikan:21", page: 3, limit: 900, query: "luffy" },
  });
  await domain.browseRoleplayCharacters({
    auth: { uid: "alice" },
    data: { query: "luffy" },
  });

  assert.equal(seen[0].animeId, "jikan:21");
  assert.equal(seen[0].options.page, 3);
  assert.equal(seen[0].options.limit, 25);
  assert.equal(seen[0].options.query, "luffy");
  assert.equal(seen[1].open, true);
});

test("the reserved roster reveals keys only, never who holds them", async () => {
  const domain = createGroupsDomain({
    db: {
      collection: () => ({
        doc: () => ({
          collection: () => ({
            get: async () => ({
              docs: [{ id: "hero" }, { id: "rival" }],
            }),
          }),
        }),
      }),
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });

  const answer = await domain.reservedCharacterKeys({
    auth: { uid: "alice" },
    data: { groupId: "g1" },
  });

  assert.deepEqual(answer.reservedKeys, ["hero", "rival"]);
  assert.equal(Object.keys(answer).length, 1);
});

test("createGroup persists owned R2 image keys", async () => {
  const store = { "users/alice": {} };
  const domain = createGroupsDomain({
    db: fakeDb(store),
    FieldValue: { serverTimestamp: () => "SERVER_TIMESTAMP" },
    HttpsError: TestHttpsError,
    randomUUID: () => "id",
  });
  const result = await domain.createGroup({
    auth: { uid: "alice" },
    data: {
      name: "Images",
      description: "",
      type: "public",
      animeId: null,
      joinPolicy: "open",
      isSearchable: true,
      rules: "",
      maxMembers: 100,
      imageUrl: "images/alice/group-a1.jpg",
      coverUrl: "images/alice/group-b2.webp",
    },
  });
  const group = store[`groups/${result.groupId}`];
  assert.equal(group.imageUrl, "images/alice/group-a1.jpg");
  assert.equal(group.coverUrl, "images/alice/group-b2.webp");
});

test("createGroup rejects another user's R2 image key", async () => {
  const base = {
    name: "Images",
    description: "",
    type: "public",
    animeId: null,
    joinPolicy: "open",
    isSearchable: true,
    rules: "",
    maxMembers: 100,
  };
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: { ...base, imageUrl: "images/bob/group-a1.jpg" },
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    handlers().createGroup({
      auth: { uid: "alice" },
      data: { ...base, coverUrl: "javascript:alert(1)" },
    }),
    (error) => error.code === "invalid-argument",
  );
});
