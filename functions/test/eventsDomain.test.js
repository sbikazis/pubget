"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  MAX_DURATION_MS,
  MIN_DURATION_MS,
  TEMPLATES,
  applyTally,
  assertDuration,
  assertTransition,
  calculateResult,
  createEventsDomain,
  emptyTally,
  filterExpiredQuizAnswers,
  quizQuestionDeadlines,
  validateConfiguration,
  validateResponse,
} = require("../src/eventsDomain");

class TestHttpsError extends Error {
  constructor(code, message) {
    super(message);
    this.code = code;
  }
}

const FieldValue = {
  serverTimestamp: () => ({ _serverTimestamp: true }),
  increment: (value) => ({ _increment: value }),
};

function clone(value) {
  if (value === null || typeof value !== "object") return value;
  if (value instanceof Date) return new Date(value.getTime());
  if (Array.isArray(value)) return value.map(clone);
  const next = {};
  for (const [key, item] of Object.entries(value)) next[key] = clone(item);
  return next;
}

function applyUpdate(current, data) {
  const next = clone(current);
  for (const [key, value] of Object.entries(data)) {
    if (value && value._increment != null) {
      next[key] = (next[key] || 0) + value._increment;
      continue;
    }
    next[key] = clone(value);
  }
  return next;
}

function createFakeDb(seed = {}) {
  const store = new Map(Object.entries(clone(seed)));
  let txQueue = Promise.resolve();
  const makeCollection = (base) => ({
    doc(id) {
      const resolvedId = id || `auto-${store.size + 1}`;
      const resolvedPath = `${base}/${resolvedId}`;
      const docRef = {
        path: resolvedPath,
        id: resolvedId,
        collection(name) {
          return makeCollection(`${resolvedPath}/${name}`);
        },
        async get() {
          const data = store.get(resolvedPath);
          return {
            exists: data !== undefined,
            ref: docRef,
            data: () => (data === undefined ? undefined : clone(data)),
          };
        },
        async set(data) {
          store.set(resolvedPath, clone(data));
        },
        async update(data) {
          store.set(resolvedPath, applyUpdate(store.get(resolvedPath) || {}, data));
        },
      };
      return docRef;
    },
    where(field, op, value) {
      return query(base, [{ field, op, value }]);
    },
    limit(n) {
      return query(base, []).limit(n);
    },
    get() {
      return query(base, []).get();
    },
  });
  function query(base, filters) {
    const chain = {
      _limit: 25,
      where(field, op, value) {
        return query(base, [...filters, { field, op, value }]);
      },
      limit(n) {
        chain._limit = n;
        return chain;
      },
      async get() {
        const prefix = `${base}/`;
        const docs = [];
        for (const [path, data] of store.entries()) {
          if (!path.startsWith(prefix) || path.slice(prefix.length).includes("/")) {
            continue;
          }
          let ok = true;
          for (const filter of filters) {
            const val = data[filter.field];
            if (filter.op === "==" && val !== filter.value) ok = false;
            if (filter.op === "in" && !filter.value.includes(val)) ok = false;
            if (filter.op === "array-contains" &&
                (!Array.isArray(val) || !val.includes(filter.value))) ok = false;
            if (filter.op === "<=") {
              const left = val instanceof Date ? val.getTime() : new Date(val).getTime();
              const right = filter.value instanceof Date
                ? filter.value.getTime()
                : new Date(filter.value).getTime();
              if (!(left <= right)) ok = false;
            }
          }
          if (ok) {
            const id = path.slice(prefix.length);
            docs.push({
              id,
              ref: makeCollection(base).doc(id),
              data: () => clone(data),
            });
          }
        }
        return { docs: docs.slice(0, chain._limit) };
      },
    };
    return chain;
  }
  return {
    store,
    collection(name) {
      return makeCollection(name);
    },
    async runTransaction(callback) {
      const run = txQueue.then(async () => {
        const transaction = {
          async get(ref) {
            const data = store.get(ref.path);
            return {
              exists: data !== undefined,
              ref,
              data: () => (data === undefined ? undefined : clone(data)),
            };
          },
          create(ref, data) {
            if (store.has(ref.path)) {
              const error = new Error("already-exists");
              error.code = "already-exists";
              throw error;
            }
            store.set(ref.path, clone(data));
          },
          set(ref, data) {
            store.set(ref.path, clone(data));
          },
          update(ref, data) {
            if (!store.has(ref.path)) throw new Error("not-found");
            store.set(ref.path, applyUpdate(store.get(ref.path), data));
          },
          delete(ref) {
            store.delete(ref.path);
          },
        };
        return callback(transaction);
      });
      txQueue = run.then(() => undefined, () => undefined);
      return run;
    },
  };
}

function seedGroup({ role = "founder", extra = {} } = {}) {
  return {
    "users/alice": { username: "Alice" },
    "users/bob": { username: "Bob" },
    "users/charlie": { username: "Charlie" },
    "groups/g1": { founderId: "alice", name: "G" },
    "groups/g1/members/alice": { role, userId: "alice" },
    "groups/g1/members/bob": { role: "member", userId: "bob" },
    "groups/g1/roles/founder": { permissions: ["manageEvents"] },
    "groups/g1/roles/member": { permissions: [] },
    ...extra,
  };
}

function handlers(db, notificationBuilder) {
  return createEventsDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    notificationBuilder,
  });
}

function recordingBuilder() {
  const sent = [];
  return {
    sent,
    build: async (payload) => {
      sent.push(payload);
      return { created: payload.recipientIds.length };
    },
  };
}

test("poll configuration requires two to seven options and allows optional images", () => {
  const opt = (index, withImage = true) => ({
    label: `O${index}`,
    imageUrl: withImage ? `https://img.example/${index}.png` : "",
  });
  assert.equal(
    validateConfiguration("poll", { question: "Q", options: [opt(1)] }),
    null,
  );
  assert.equal(
    validateConfiguration(
      "poll",
      { question: "Q", options: Array.from({ length: 8 }, (_, index) => opt(index)) },
    ),
    null,
  );
  const withoutImages = validateConfiguration(
    "poll",
    { question: "Text-only poll", options: [opt(1, false), opt(2, false)] },
  );
  assert.ok(withoutImages);
  assert.equal(withoutImages.options[0].imageUrl, "");
  const ok = validateConfiguration(
    "poll",
    { question: "Best opening?", options: [opt(1), opt(2)] },
  );
  assert.equal(ok.options.length, 2);
  assert.equal(ok.options[0].imageUrl, "https://img.example/1.png");
});

test("poll options accept stable Cloudflare R2 image keys", () => {
  const config = validateConfiguration("poll", {
    question: "Choose one",
    options: [
      { label: "A", imageUrl: "images/alice/option-a.jpg" },
      { label: "B", imageUrl: "groups/g1/alice/option-b.webp" },
    ],
  });
  assert.ok(config);
  assert.equal(config.options[0].imageUrl, "images/alice/option-a.jpg");
  assert.equal(config.options[1].imageUrl, "groups/g1/alice/option-b.webp");
});

test("quiz responses accept partial answers (missing counts as wrong) and validate chosen options", () => {
  const config = validateConfiguration("quiz", {
    questions: [{
      prompt: "Who wins?",
      options: ["A", "B", "C"],
      correctIndex: 0,
    }],
  });
  const empty = validateResponse("quiz", config, { answers: {} });
  assert.deepEqual(empty.answers, {});
  const partial = validateResponse("quiz", config, { answers: { "q-1": "opt-2" } });
  assert.equal(partial.answers["q-1"], "opt-2");
  assert.equal(
    validateResponse("quiz", config, { answers: { "q-1": "not-an-option" } }),
    null,
  );
});

test("quiz questions accept bounded per-question seconds timers", () => {
  const config = validateConfiguration("quiz", {
    questions: [
      { prompt: "Q1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], correctIndex: 0, seconds: 30 },
      { prompt: "Q2", options: ["A", "B", "C"], correctIndex: 1, seconds: 0 },
    ],
  });
  assert.equal(config.questions[0].seconds, 30);
  assert.equal(config.questions[1].seconds, 0);
  const bad = validateConfiguration("quiz", {
    questions: [
      { prompt: "Q1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], correctIndex: 0, seconds: 4 },
    ],
  });
  assert.equal(bad, null);
});

test("duration rejects inverted, too-short, and over-long windows", () => {
  const start = new Date("2026-09-01T00:00:00Z");
  assert.throws(
    () => assertDuration(start, new Date("2026-08-31T00:00:00Z"), TestHttpsError),
    (error) => error.code === "invalid-argument",
  );
  assert.throws(
    () => assertDuration(start, new Date(start.getTime() + MIN_DURATION_MS - 1), TestHttpsError),
    (error) => error.code === "invalid-argument",
  );
  assert.throws(
    () => assertDuration(start, new Date(start.getTime() + MAX_DURATION_MS + 1), TestHttpsError),
    (error) => error.code === "invalid-argument",
  );
  const min = assertDuration(start, new Date(start.getTime() + MIN_DURATION_MS), TestHttpsError);
  assert.equal(min.end.getTime() - min.start.getTime(), MIN_DURATION_MS);
  const exact = assertDuration(start, new Date(start.getTime() + MAX_DURATION_MS), TestHttpsError);
  assert.equal(exact.end.getTime() - exact.start.getTime(), MAX_DURATION_MS);
});

test("illegal lifecycle transitions are rejected", () => {
  assert.throws(
    () => assertTransition("archived", "active", TestHttpsError),
    (error) => error.code === "failed-precondition",
  );
  assert.doesNotThrow(() => assertTransition("draft", "active", TestHttpsError));
  assert.doesNotThrow(() => assertTransition("active", "ended", TestHttpsError));
});

test("poll results are deterministic from tallies", () => {
  const config = validateConfiguration("poll", { question: "Q", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }] });
  let tally = emptyTally(config, "poll");
  tally = applyTally(tally, "poll", config, { optionIds: ["opt-1"] });
  tally = applyTally(tally, "poll", config, { optionIds: ["opt-1"] });
  tally = applyTally(tally, "poll", config, { optionIds: ["opt-2"] });
  const result = calculateResult({ type: "poll", configuration: config, tally });
  assert.deepEqual(result.winnerIds, ["opt-1"]);
  assert.equal(result.votes["opt-1"], 2);
});

test("ranking results use aggregate score with configuration-order ties", () => {
  const config = validateConfiguration("ranking", {
    question: "Rank",
    options: ["A", "B", "C"],
  });
  const result = calculateResult({
    type: "ranking",
    configuration: config,
    tally: {
      submissions: 4,
      scores: { "opt-3": 5, "opt-1": 8, "opt-2": 8 },
    },
  });
  assert.deepEqual(result.orderedOptionIds, ["opt-1", "opt-2", "opt-3"]);
  assert.deepEqual(result.winnerIds, ["opt-1", "opt-2"]);
});

test("ranking response requires every option exactly once", () => {
  const config = validateConfiguration("ranking", {
    question: "Rank",
    options: ["A", "B", "C"],
  });
  assert.deepEqual(
    validateResponse("ranking", config, { rankedIds: ["opt-2", "opt-1", "opt-3"] }),
    { rankedIds: ["opt-2", "opt-1", "opt-3"] },
  );
  assert.equal(
    validateResponse("ranking", config, { rankedIds: ["opt-1", "opt-1", "opt-3"] }),
    null,
  );
  assert.equal(
    validateResponse("ranking", config, { rankedIds: ["opt-1", "opt-2"] }),
    null,
  );
});

test("event templates map to real event types", () => {
  assert.equal(TEMPLATES.animeBattle.type, "versus");
  assert.equal(TEMPLATES.theoryNight.type, "theory");
});

test("multi-group Events enforce the ten-group rules visibility ceiling", async () => {
  const events = handlers(createFakeDb(seedGroup()));
  const groupIds = Array.from({ length: 11 }, (_, index) => `g${index + 1}`);
  await assert.rejects(
    events.saveEventDraft({
      auth: { uid: "alice" },
      data: {
        type: "poll",
        title: "Too many groups",
        scope: "multiGroup",
        groupIds,
        question: "Q?",
        options: [{ label: "A" }, { label: "B" }],
      },
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    events.crosspostEvent({
      auth: { uid: "alice" },
      data: { eventId: "missing-event", groupIds },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("unauthenticated event mutations are rejected", async () => {
  const chat = handlers(createFakeDb());
  await assert.rejects(
    chat.saveEventDraft({ data: { type: "poll", title: "Q", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], groupId: "g1" } }),
    (error) => error.code === "unauthenticated",
  );
});

test("global event drafts index nested R2 image keys for access-controlled playback", async () => {
  const db = createFakeDb();
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      scope: "global",
      title: "Global vote",
      question: "Choose",
      options: [
        { label: "A", imageUrl: "images/alice/option-a.jpg" },
        { label: "B", imageUrl: "images/alice/option-b.jpg" },
      ],
    },
  });
  const stored = db.store.get("events/" + draft.eventId);
  assert.deepEqual(stored.mediaKeys, [
    "images/alice/option-a.jpg",
    "images/alice/option-b.jpg",
  ]);
});

test("plain members can create and publish their own event", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "bob" },
    data: { type: "poll", title: "Vote", groupId: "g1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], question: "Q" },
  });
  assert.ok(draft.eventId);
  const start = new Date(Date.now() - 1000);
  const end = new Date(Date.now() + 60 * 60 * 1000);
  const published = await events.publishEvent({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, startAt: start.toISOString(), endAt: end.toISOString() },
  });
  assert.equal(published.status, "active");
});

test("founder can draft, publish, and members can submit once", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Best opening",
      groupId: "g1",
      question: "Best opening?",
      options: [{ label: "One", imageUrl: "https://img.example/1.png" }, { label: "Two", imageUrl: "https://img.example/2.png" }],
    },
  });
  const start = new Date(Date.now() - 1000);
  const end = new Date(Date.now() + 60 * 60 * 1000);
  const published = await events.publishEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, startAt: start.toISOString(), endAt: end.toISOString() },
  });
  assert.equal(published.status, "active");
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { optionId: "opt-1" } },
  });
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId: draft.eventId, responseData: { optionId: "opt-2" } },
    }),
    (error) => error.code === "already-exists",
  );
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.equal(stored.responsesCount, 1);
  assert.equal(stored.tally.votes["opt-1"], 1);
});

test("group event discovery is membership-gated and includes multi-group events", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "groups/g2": { founderId: "alice", name: "G2" },
    "groups/g2/members/alice": { role: "founder", userId: "alice" },
    "groups/g2/members/charlie": { role: "member", userId: "charlie" },
    "events/single-g1": {
      scope: "group", groupId: "g1", status: "ACTIVE",
      title: "G1 event", startAt: new Date("2026-12-20T10:00:00Z"),
    },
    "events/multi-g1-g2": {
      scope: "multiGroup", groupIds: ["g1", "g2"], status: "ENDED",
      title: "Shared event", startAt: new Date("2026-12-19T10:00:00Z"),
    },
    "events/private-g3": {
      scope: "group", groupId: "g3", status: "ACTIVE", title: "Private",
    },
    "events/global": {
      scope: "global", status: "ACTIVE", title: "Global",
    },
  });
  const events = handlers(db);
  const result = await events.getGroupEvents({
    auth: { uid: "bob" },
    data: { groupId: "g1", limit: 20 },
  });
  assert.deepEqual(
    result.events.map((event) => event.id).sort(),
    ["multi-g1-g2", "single-g1"],
  );
  await assert.rejects(
    events.getGroupEvents({
      auth: { uid: "charlie" },
      data: { groupId: "g1" },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("multi-group event is accessible to a member of any one targeted group", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "users/charlie": { username: "Charlie" },
    "groups/g2": { founderId: "alice", name: "G2" },
    "groups/g2/members/alice": { role: "founder", userId: "alice" },
    "groups/g2/members/charlie": { role: "member", userId: "charlie" },
    "groups/g2/roles/founder": { permissions: ["manageEvents"] },
    "groups/g2/roles/member": { permissions: [] },
  });
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Shared across two groups",
      scope: "multiGroup",
      groupIds: ["g1", "g2"],
      question: "Which one?",
      options: [
        { label: "A", imageUrl: "https://img.example/a.png" },
        { label: "B", imageUrl: "https://img.example/b.png" },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });

  // Charlie belongs to g2 but not g1. The event is still in Charlie's
  // targeted audience and must be joinable/respondable without g1 membership.
  await events.joinEvent({
    auth: { uid: "charlie" },
    data: { eventId: draft.eventId },
  });
  await events.submitEventResponse({
    auth: { uid: "charlie" },
    data: {
      eventId: draft.eventId,
      responseData: { optionId: "opt-1" },
    },
  });
  assert.equal(db.store.get(`events/${draft.eventId}`).participantsCount, 1);
  assert.equal(db.store.get(`events/${draft.eventId}`).responsesCount, 1);

  await assert.rejects(
    events.joinEvent({
      auth: { uid: "mallory" },
      data: { eventId: draft.eventId },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("join is idempotent and block is not required for group members", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "versus",
      title: "Battle",
      groupId: "g1",
      question: "Who wins?",
      candidates: ["Naruto", "Sasuke"],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.joinEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId } });
  await events.joinEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId } });
  assert.equal(db.store.get(`events/${draft.eventId}`).participantsCount, 1);
});

test("responses after ending are rejected", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId: draft.eventId, responseData: { optionId: "opt-1" } },
    }),
    (error) => error.code === "failed-precondition",
  );
  const ended = db.store.get(`events/${draft.eventId}`);
  assert.equal(ended.status, "ended");
  assert.ok(ended.result);
  await events.archiveEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  assert.equal(db.store.get(`events/${draft.eventId}`).status, "archived");
});

test("non-members cannot submit or join", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await assert.rejects(
    events.joinEvent({ auth: { uid: "mallory" }, data: { eventId: draft.eventId } }),
    (error) => error.code === "permission-denied",
  );
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "mallory" },
      data: { eventId: draft.eventId, responseData: { optionId: "opt-1" } },
    }),
    (error) => error.code === "permission-denied",
  );
  await assert.rejects(
    events.cancelEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId } }),
    (error) => error.code === "permission-denied",
  );
});

test("active events past endAt reject responses", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 2000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  const stored = db.store.get(`events/${draft.eventId}`);
  stored.endAt = new Date(Date.now() - 1000);
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId: draft.eventId, responseData: { optionId: "opt-1" } },
    }),
    (error) => error.code === "failed-precondition",
  );
});

test("scheduler activates scheduled events and expires active ones", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "events/soon": {
      type: "poll",
      creatorId: "alice",
      groupId: "g1",
      title: "Soon",
      status: "scheduled",
      startAt: new Date(Date.now() - 1000),
      endAt: new Date(Date.now() + 3600000),
      configuration: { question: "Q", options: [{ id: "opt-1", label: "A" }, { id: "opt-2", label: "B" }] },
      tally: { votes: { "opt-1": 0, "opt-2": 0 }, submissions: 0 },
      responsesCount: 0,
    },
    "events/old": {
      type: "poll",
      creatorId: "alice",
      groupId: "g1",
      title: "Old",
      status: "active",
      startAt: new Date(Date.now() - 3600000),
      endAt: new Date(Date.now() - 1000),
      configuration: { question: "Q", options: [{ id: "opt-1", label: "A" }, { id: "opt-2", label: "B" }] },
      tally: { votes: { "opt-1": 2, "opt-2": 1 }, submissions: 3 },
      responsesCount: 3,
    },
  });
  const events = handlers(db);
  await events.processEventLifecycle();
  assert.equal(db.store.get("events/soon").status, "active");
  assert.equal(db.store.get("events/old").status, "ended");
  assert.deepEqual(db.store.get("events/old").result.winnerIds, ["opt-1"]);
});

test("publish is idempotent for an already active event", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
    },
  });
  const payload = {
    eventId: draft.eventId,
    startAt: new Date(Date.now() - 1000).toISOString(),
    endAt: new Date(Date.now() + 3600000).toISOString(),
  };
  const first = await events.publishEvent({ auth: { uid: "alice" }, data: payload });
  const second = await events.publishEvent({ auth: { uid: "alice" }, data: payload });
  assert.equal(first.status, "active");
  assert.equal(second.status, "active");
});

test("allowUpdate decrements the previous tally before applying the new one", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
      configuration: { allowUpdate: true, question: "Q?", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }] },
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { optionId: "opt-1" } },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { optionId: "opt-2" } },
  });
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.equal(stored.responsesCount, 1);
  assert.equal(stored.tally.submissions, 1);
  assert.equal(stored.tally.votes["opt-1"], 0);
  assert.equal(stored.tally.votes["opt-2"], 1);
});

test("event start notifies group members, not only the creator", async () => {
  const db = createFakeDb(seedGroup());
  const recorder = recordingBuilder();
  const events = handlers(db, recorder);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Live vote",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  const start = recorder.sent.find((item) => item.type === "event_starting");
  assert.ok(start);
  assert.ok(start.recipientIds.includes("alice"));
  assert.ok(start.recipientIds.includes("bob"));
  assert.equal(start.recipientIds.includes("charlie"), false);
  assert.equal(start.pushWorthy, true);
  assert.equal(start.destination, `/event/${draft.eventId}`);
  assert.equal(start.id, `event-start-${draft.eventId}`);
  assert.equal(new Set(start.recipientIds).size, start.recipientIds.length);
});

test("event end notifies participants who joined", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "events/old": {
      type: "poll",
      creatorId: "alice",
      groupId: "g1",
      title: "Old",
      status: "active",
      startAt: new Date(Date.now() - 3600000),
      endAt: new Date(Date.now() - 1000),
      configuration: {
        question: "Q",
        options: [{ id: "opt-1", label: "A" }, { id: "opt-2", label: "B" }],
      },
      tally: { votes: { "opt-1": 1, "opt-2": 0 }, submissions: 1 },
      responsesCount: 1,
    },
    "events/old/participants/bob": { userId: "bob", leftAt: null },
    "events/old/participants/gone": { userId: "gone", leftAt: new Date() },
  });
  const recorder = recordingBuilder();
  const events = handlers(db, recorder);
  await events.processEventLifecycle();
  const ended = recorder.sent.find(
    (item) => item.type === "event_result_available",
  );
  assert.ok(ended);
  assert.ok(ended.recipientIds.includes("bob"));
  assert.ok(ended.recipientIds.includes("alice"));
  assert.equal(ended.recipientIds.includes("gone"), false);
  assert.equal(ended.pushWorthy, true);
  assert.equal(ended.destination, "/event/old");
  assert.equal(ended.id, "event-end-old");
  await events.processEventLifecycle();
  assert.equal(
    recorder.sent.filter((item) => item.type === "event_result_available").length,
    1,
  );
});

async function publishPoll(events, { allowUpdate = false, extraOptions } = {}) {
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: extraOptions || [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
      configuration: {
        allowUpdate,
        question: "Q?",
        options: extraOptions || [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
      },
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  return draft.eventId;
}

test("first submission increments the tally once", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const eventId = await publishPoll(events);
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId, responseData: { optionId: "opt-1" } },
  });
  const stored = db.store.get(`events/${eventId}`);
  assert.equal(stored.responsesCount, 1);
  assert.equal(stored.tally.submissions, 1);
  assert.equal(stored.tally.votes["opt-1"], 1);
  assert.equal(stored.tally.votes["opt-2"], 0);
});

test("duplicate submission is rejected when updates are disallowed", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const eventId = await publishPoll(events, { allowUpdate: false });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId, responseData: { optionId: "opt-1" } },
  });
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId, responseData: { optionId: "opt-2" } },
    }),
    (error) => error.code === "already-exists",
  );
  const stored = db.store.get(`events/${eventId}`);
  assert.equal(stored.responsesCount, 1);
  assert.equal(stored.tally.votes["opt-1"], 1);
  assert.equal(stored.tally.votes["opt-2"], 0);
});

test("concurrent in-flight updates keep a single consistent tally", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const eventId = await publishPoll(events, { allowUpdate: true });
  await Promise.all([
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId, responseData: { optionId: "opt-1" } },
    }),
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId, responseData: { optionId: "opt-2" } },
    }),
  ]);
  const stored = db.store.get(`events/${eventId}`);
  assert.equal(stored.responsesCount, 1);
  assert.equal(stored.tally.submissions, 1);
  const votes = stored.tally.votes;
  assert.equal((votes["opt-1"] || 0) + (votes["opt-2"] || 0), 1);
  assert.ok((votes["opt-1"] === 1 && votes["opt-2"] === 0) ||
    (votes["opt-1"] === 0 && votes["opt-2"] === 1));
});

test("concurrent first submissions from two members both count", async () => {
  const db = createFakeDb(seedGroup({
    extra: {
      "users/carol": { username: "Carol" },
      "groups/g1/members/carol": { role: "member", userId: "carol" },
    },
  }));
  const events = handlers(db);
  const eventId = await publishPoll(events);
  await Promise.all([
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId, responseData: { optionId: "opt-1" } },
    }),
    events.submitEventResponse({
      auth: { uid: "carol" },
      data: { eventId, responseData: { optionId: "opt-1" } },
    }),
  ]);
  const stored = db.store.get(`events/${eventId}`);
  assert.equal(stored.responsesCount, 2);
  assert.equal(stored.tally.submissions, 2);
  assert.equal(stored.tally.votes["opt-1"], 2);
});

test("captain default role can create an event", async () => {
  const db = createFakeDb(seedGroup({ role: "captain" }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: { type: "poll", title: "Vote", groupId: "g1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], question: "Q" },
  });
  assert.ok(draft.eventId);
});

test("custom role with manageEvents can create an event", async () => {
  const db = createFakeDb(seedGroup({
    extra: {
      "groups/g1/members/bob": { role: "member", userId: "bob", customRoleId: "moderator" },
      "groups/g1/roles/moderator": { permissions: ["manageEvents"] },
    },
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "bob" },
    data: { type: "poll", title: "Vote", groupId: "g1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], question: "Q" },
  });
  assert.ok(draft.eventId);
});

test("custom role without manageEvents can still create as a member", async () => {
  const db = createFakeDb(seedGroup({
    extra: {
      "groups/g1/roles/captain": { permissions: ["invite"] },
    },
    role: "captain",
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: { type: "poll", title: "Vote", groupId: "g1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], question: "Q" },
  });
  assert.ok(draft.eventId);
});

test("non-members cannot create an event", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  await assert.rejects(
    events.saveEventDraft({
      auth: { uid: "charlie" },
      data: { type: "poll", title: "Vote", groupId: "g1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], question: "Q" },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("founder can create even when the role document has no permissions", async () => {
  const db = createFakeDb(seedGroup({
    extra: { "groups/g1/roles/founder": { permissions: [] } },
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: { type: "poll", title: "Vote", groupId: "g1", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], question: "Q" },
  });
  assert.ok(draft.eventId);
});

test("quiz configuration accepts multiple ordered questions", () => {
  const config = validateConfiguration("quiz", {
    questions: [
      { id: "q-a", prompt: "First?", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], correctIndex: 0 },
      { id: "q-b", prompt: "Second?", options: ["C", "D", "E"], correctOptionId: "opt-2" },
    ],
  });
  assert.equal(config.questions.length, 2);
  assert.equal(config.questions[0].id, "q-a");
  assert.equal(config.questions[1].correctOptionId, "opt-2");
  assert.equal(config.allowUpdate, false);
});

test("quiz deadlines are cumulative and anchored to server start", () => {
  const start = new Date(Date.now() - 10_000);
  const config = validateConfiguration("quiz", {
    questions: [
      { prompt: "First", options: ["A", "B"], correctIndex: 0, seconds: 30 },
      { prompt: "Second", options: ["C", "D"], correctIndex: 1, seconds: 5 },
    ],
  });
  const deadlines = quizQuestionDeadlines(config, start);
  assert.equal(deadlines[0], start.getTime() + 30_000);
  assert.equal(deadlines[1], start.getTime() + 35_000);
  const kept = filterExpiredQuizAnswers(
    { answers: { "q-1": "opt-1", "q-2": "opt-2" } },
    config,
    start,
    start.getTime() + 32_000,
  );
  assert.deepEqual(kept.answers, { "q-2": "opt-2" });
});

test("quiz submit drops answers whose server window already closed", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "quiz",
      title: "Timed quiz",
      groupId: "g1",
      questions: [
        {
          prompt: "First",
          options: [
            { label: "A", imageUrl: "https://img.example/a.png" },
            { label: "B", imageUrl: "https://img.example/b.png" },
          ],
          correctIndex: 0,
          seconds: 30,
        },
        { prompt: "Second", options: ["C", "D"], correctIndex: 1, seconds: 5 },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 40_000).toISOString(),
      endAt: new Date(Date.now() + 3_600_000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: {
      eventId: draft.eventId,
      responseData: { answers: { "q-1": "opt-1", "q-2": "opt-2" } },
    },
  });
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.equal(stored.tally.scoreboard.bob, 0);
  assert.deepEqual(
    db.store.get(`events/${draft.eventId}/responses/bob`).responseData.answers,
    {},
  );
});

test("quiz tracks a per-user scoreboard and ranks in the result", async () => {
  const db = createFakeDb(seedGroup({
    extra: { "groups/g1/members/charlie": { role: "member", userId: "charlie" } },
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "quiz",
      title: "Knowledge check",
      groupId: "g1",
      questions: [
        { prompt: "First", options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }], correctIndex: 0 },
        { prompt: "Second", options: ["C", "D"], correctIndex: 1 },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { answers: { "q-1": "opt-1", "q-2": "opt-2" } } },
  });
  await events.submitEventResponse({
    auth: { uid: "charlie" },
    data: { eventId: draft.eventId, responseData: { answers: { "q-1": "opt-2", "q-2": "opt-1" } } },
  });
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.equal(stored.tally.scoreboard.bob, 2);
  assert.equal(stored.tally.scoreboard.charlie, 0);
  const ended = await events.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  assert.equal(ended.result.kind, "quiz");
  assert.deepEqual(ended.result.leaderboard, { bob: 2, charlie: 0 });
  assert.deepEqual(ended.result.correctCounts, { "q-1": 1, "q-2": 1 });
});

test("character comparison requires catalog IDs and rejects duplicates", () => {
  const valid = validateConfiguration("characterComparison", {
    criterion: "Who would win?",
    candidates: [{ characterId: "luffy" }, { characterId: "naruto" }],
  });
  assert.ok(valid);
  assert.equal(valid.comparisonType, "character");
  assert.equal(valid.options[0].characterId, "luffy");
  assert.equal(valid.options[0].label, "Monkey D. Luffy");
  assert.equal(
    validateConfiguration("characterComparison", {
      criterion: "Who would win?",
      candidates: [{ characterId: "not-a-character" }, { characterId: "luffy" }],
    }),
    null,
  );
  assert.equal(
    validateConfiguration("characterComparison", {
      criterion: "Who would win?",
      candidates: [{ characterId: "luffy" }, { characterId: "luffy" }],
    }),
    null,
  );
});

test("anime comparison requires catalog titles and image comparison needs metadata", () => {
  const anime = validateConfiguration("animeComparison", {
    criterion: "Best worldbuilding?",
    candidates: [{ animeId: "one_piece" }, { animeId: "naruto" }],
  });
  assert.ok(anime);
  assert.equal(anime.options[0].label, "One Piece");
  assert.equal(
    validateConfiguration("animeComparison", {
      criterion: "Best?",
      candidates: [{ animeId: "missing" }, { animeId: "naruto" }],
    }),
    null,
  );
  const image = validateConfiguration("imageComparison", {
    criterion: "Better composition?",
    candidates: [
      {
        imageUrl: "https://cdn.pubget.test/a.jpg",
        mimeType: "image/jpeg",
        license: "cc0",
        attribution: "Pubget fixture A",
      },
      {
        imageUrl: "https://cdn.pubget.test/b.png",
        mimeType: "image/png",
        license: "cc-by",
        attribution: "Pubget fixture B",
      },
    ],
  });
  assert.ok(image);
  assert.equal(image.comparisonType, "image");
  assert.equal(
    validateConfiguration("imageComparison", {
      criterion: "Better?",
      candidates: [
        { imageUrl: "http://insecure.test/a.jpg", mimeType: "image/jpeg", license: "cc0", attribution: "A" },
        { imageUrl: "https://cdn.pubget.test/b.png", mimeType: "image/png", license: "cc-by", attribution: "B" },
      ],
    }),
    null,
  );
});

test("comparison result calculation is type-aware and archival", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "characterComparison",
      title: "Best captain",
      groupId: "g1",
      criterion: "Who is the better captain?",
      candidates: [{ characterId: "luffy" }, { characterId: "levi" }],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { optionId: "luffy" } },
  });
  await events.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  const ended = db.store.get(`events/${draft.eventId}`);
  assert.equal(ended.result.kind, "characterComparison");
  assert.equal(ended.result.criterion, "Who is the better captain?");
  assert.deepEqual(ended.result.winnerIds, ["luffy"]);
  assert.equal(ended.result.winners[0].characterId, "luffy");
  await events.archiveEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  assert.equal(db.store.get(`events/${draft.eventId}`).status, "archived");
  assert.ok(db.store.get(`events/${draft.eventId}`).result);
});

test("challenge completion ignores completed=true and verifies server evidence", async () => {
  const db = createFakeDb(seedGroup({
    extra: {
      "user_achievements/bob/items/community_milestone": {
        achievementId: "community_milestone",
      },
    },
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "challenge",
      title: "Finish a match",
      groupId: "g1",
      prompt: "Finish any Pubget game.",
      challengeKind: "finish_game",
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "alice" },
      data: { eventId: draft.eventId, responseData: { completed: true } },
    }),
    (error) => error.code === "failed-precondition",
  );
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { completed: true } },
  });
  const stored = db.store.get(`events/${draft.eventId}/responses/bob`);
  assert.equal(stored.responseData.verified, true);
  assert.equal(stored.responseData.completed, undefined);
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId: draft.eventId, responseData: { completed: true } },
    }),
    (error) => error.code === "already-exists",
  );
});

test("wrong user, expired challenge, and self-report stay honest", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "challenge",
      title: "Emoji night",
      groupId: "g1",
      prompt: "Post an emoji in real life.",
      challengeKind: "self_report",
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { text: "done", completed: true } },
  });
  const stored = db.store.get(`events/${draft.eventId}/responses/bob`);
  assert.equal(stored.responseData.verified, false);
  assert.equal(stored.responseData.verification, "self_reported");
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "charlie" },
      data: { eventId: draft.eventId, responseData: { text: "hi" } },
    }),
    (error) => error.code === "permission-denied",
  );
  const other = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "challenge",
      title: "Late",
      groupId: "g1",
      prompt: "Finish a game",
      challengeKind: "finish_game",
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: other.eventId,
      startAt: new Date(Date.now() - 2000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.endEvent({ auth: { uid: "alice" }, data: { eventId: other.eventId } });
  await assert.rejects(
    events.submitEventResponse({
      auth: { uid: "bob" },
      data: { eventId: other.eventId, responseData: {} },
    }),
    (error) => error.code === "failed-precondition",
  );
});

test("resolveEvent locks a prediction with the creator's winner option", async () => {
  const db = createFakeDb(seedGroup());
  const recorder = recordingBuilder();
  const events = handlers(db, recorder);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "prediction",
      title: "Who reaches the finals?",
      groupId: "g1",
      question: "Who wins?",
      options: [{ label: "A", imageUrl: "https://img.example/1.png" }, { label: "B", imageUrl: "https://img.example/2.png" }],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { optionId: "opt-2" } },
  });
  const outcome = await events.resolveEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, winnerOptionId: "opt-2" },
  });
  assert.equal(outcome.status, "ENDED");
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.equal(stored.status, "ended");
  assert.equal(stored.result.winnerOptionId, "opt-2");
  assert.deepEqual(stored.result.winnerIds, ["bob"]);
  assert.ok(stored.resultLockedAt);
  assert.equal(stored.resolvedBy, "alice");
  const card = recorder.sent.find((item) => item.type === "event_result_available");
  assert.ok(card);
  assert.ok(card.recipientIds.includes("bob"));
});

test("resolveEvent rejects invalid winners and non-creators", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "challenge",
      title: "Best fan art",
      groupId: "g1",
      prompt: "Submit your fan art.",
      challengeKind: "self_report",
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { text: "Artwork" } },
  });
  await assert.rejects(
    events.resolveEvent({
      auth: { uid: "charlie" },
      data: { eventId: draft.eventId, winnerIds: ["bob"] },
    }),
    (error) => error.code === "permission-denied",
  );
  await assert.rejects(
    events.resolveEvent({
      auth: { uid: "alice" },
      data: { eventId: draft.eventId, winnerIds: ["ghost"] },
    }),
    (error) => error.code === "invalid-argument",
  );
  const outcome = await events.resolveEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, winnerIds: ["bob"] },
  });
  assert.equal(outcome.status, "ENDED");
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.deepEqual(stored.result.winnerIds, ["bob"]);
  await assert.rejects(
    events.resolveEvent({
      auth: { uid: "alice" },
      data: { eventId: draft.eventId, winnerIds: ["bob"] },
    }),
    (error) => error.code === "failed-precondition",
  );
});

test("theory accepts stance responses and tallies agree/disagree", async () => {
  const config = validateConfiguration("theory", {
    prompt: "Gear 5 reveal?",
    body: "Luffy deserves this form.",
    anime: { animeId: "one_piece", title: "One Piece", imageUrl: "https://img.example/one-piece.png" },
  });
  assert.equal(config.prompt, "Gear 5 reveal?");
  assert.equal(config.anime.animeId, "one_piece");
  assert.deepEqual(
    validateResponse("theory", config, { stance: "agree" }),
    { stance: "agree" },
  );
  assert.deepEqual(
    validateResponse("theory", config, { stance: "disagree", text: "Let us debate." }),
    { stance: "disagree", text: "Let us debate." },
  );
  assert.equal(validateResponse("theory", config, { text: "no stance" }), null);
  assert.equal(validateResponse("theory", config, { stance: "maybe" }), null);
  const db = createFakeDb(seedGroup({
    extra: {
      "users/carol": { username: "Carol" },
      "groups/g1/members/carol": { role: "member", userId: "carol" },
    },
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "theory",
      title: "Gear 5",
      description: "The form is the peak of Luffy's arc.",
      groupId: "g1",
      prompt: "Should Gear 5 be permanent?",
    },
  });
  const start = new Date(Date.now() - 1000);
  const end = new Date(Date.now() + 60 * 60 * 1000);
  const published = await events.publishEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, startAt: start.toISOString(), endAt: end.toISOString() },
  });
  assert.equal(published.status, "active");
  await events.submitEventResponse({
    auth: { uid: "bob" },
    data: { eventId: draft.eventId, responseData: { stance: "agree" } },
  });
  await events.submitEventResponse({
    auth: { uid: "carol" },
    data: { eventId: draft.eventId, responseData: { stance: "disagree" } },
  });
  const stored = db.store.get(`events/${draft.eventId}`);
  assert.equal(stored.tally.submissions, 2);
  assert.equal(stored.tally.stances.agree, 1);
  assert.equal(stored.tally.stances.disagree, 1);
  const ended = await events.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  assert.equal(ended.result.kind, "theory");
  assert.deepEqual(ended.result.stances, { agree: 1, disagree: 1 });
});

test("theory requires body text before publishing", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: { type: "theory", title: "Empty body", groupId: "g1" },
  });
  await assert.rejects(
    events.publishEvent({
      auth: { uid: "alice" },
      data: {
        eventId: draft.eventId,
        startAt: new Date(Date.now() - 1000).toISOString(),
        endAt: new Date(Date.now() + 3600000).toISOString(),
      },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("theory without an anime still validates", () => {
  const config = validateConfiguration("theory", { prompt: "Theory?" });
  assert.equal(config.prompt, "Theory?");
  assert.equal(config.anime, null);
  const bad = validateConfiguration("theory", {
    prompt: "T",
    anime: { animeId: "one_piece", title: "" },
  });
  assert.equal(bad, null);
});

test("saveEventDraft accepts poll options without optional images", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const result = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Text poll",
      groupId: "g1",
      question: "Q?",
      options: [{ label: "A", imageUrl: "" }, { label: "B", imageUrl: "" }],
    },
  });
  assert.equal(result.status, "DRAFT");
});

test("reactToEvent tracks like/dislike counts and toggles off", async () => {
  const db = createFakeDb(seedGroup({
    extra: {
      "users/carol": { username: "Carol" },
      "groups/g1/members/carol": { role: "member", userId: "carol" },
    },
  }));
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Like this",
      groupId: "g1",
      question: "Q?",
      options: [
        { label: "A", imageUrl: "https://img.example/1.png" },
        { label: "B", imageUrl: "https://img.example/2.png" },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  await events.reactToEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId, reaction: "like" } });
  await events.reactToEvent({ auth: { uid: "carol" }, data: { eventId: draft.eventId, reaction: "dislike" } });
  let stored = db.store.get(`events/${draft.eventId}`);
  assert.deepEqual(stored.reactionCounts, { like: 1, dislike: 1 });
  await events.reactToEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId, reaction: "dislike" } });
  stored = db.store.get(`events/${draft.eventId}`);
  assert.deepEqual(stored.reactionCounts, { like: 0, dislike: 2 });
  await events.reactToEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId, reaction: "dislike" } });
  stored = db.store.get(`events/${draft.eventId}`);
  assert.deepEqual(stored.reactionCounts, { like: 0, dislike: 1 });
  assert.equal(db.store.has(`events/${draft.eventId}/reactions/bob`), false);
  await assert.rejects(
    events.reactToEvent({ auth: { uid: "bob" }, data: { eventId: draft.eventId, reaction: "lol" } }),
    (error) => error.code === "invalid-argument",
  );
});

test("endEvent is idempotent and posts a single chat card per group", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "One card",
      groupId: "g1",
      question: "Q?",
      options: [
        { label: "A", imageUrl: "https://img.example/1.png" },
        { label: "B", imageUrl: "https://img.example/2.png" },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  const startedCard = `groups/g1/messages/evt-${draft.eventId}-started`;
  const endedCard = `groups/g1/messages/evt-${draft.eventId}-ended`;
  assert.ok(db.store.has(startedCard));
  await events.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  await events.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  assert.ok(db.store.has(endedCard));
  let endedCards = 0;
  for (const path of db.store.keys()) {
    if (path.startsWith("groups/g1/messages/") && path.includes("-ended")) endedCards += 1;
  }
  assert.equal(endedCards, 1);
});

test("multi-group and global events post chat cards to every target group", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "users/carol": { username: "Carol" },
    "groups/g2": { founderId: "alice", name: "G2" },
    "groups/g2/members/alice": { role: "founder", userId: "alice" },
    "groups/g2/members/bob": { role: "member", userId: "bob" },
    "groups/g2/roles/founder": { permissions: ["manageEvents"] },
    "groups/g2/roles/member": { permissions: [] },
  });
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Shared",
      scope: "multiGroup",
      groupIds: ["g1", "g2"],
      question: "Q?",
      options: [
        { label: "A", imageUrl: "https://img.example/1.png" },
        { label: "B", imageUrl: "https://img.example/2.png" },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  for (const groupId of ["g1", "g2"]) {
    assert.ok(
      db.store.has(`groups/${groupId}/messages/evt-${draft.eventId}-started`),
      `missing started card in ${groupId}`,
    );
  }
});

test("crosspostEvent extends the same event to new groups or global, idempotently", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "users/carol": { username: "Carol" },
    "groups/g2": { founderId: "alice", name: "G2" },
    "groups/g2/members/alice": { role: "founder", userId: "alice" },
    "groups/g2/roles/founder": { permissions: ["manageEvents"] },
    "groups/g3": { founderId: "alice", name: "G3" },
    "groups/g3/members/alice": { role: "founder", userId: "alice" },
    "groups/g3/roles/founder": { permissions: ["manageEvents"] },
  });
  const events = handlers(db);
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Cross",
      groupId: "g1",
      question: "Q?",
      options: [
        { label: "A", imageUrl: "https://img.example/1.png" },
        { label: "B", imageUrl: "https://img.example/2.png" },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  const first = await events.crosspostEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, groupIds: ["g2"] },
  });
  assert.deepEqual(first.added, ["g2"]);
  const afterGroup = db.store.get(`events/${draft.eventId}`);
  assert.equal(afterGroup.scope, "multiGroup");
  assert.equal(afterGroup.groupId, null);
  assert.deepEqual(afterGroup.groupIds, ["g1", "g2"]);
  assert.ok(db.store.has(`groups/g2/messages/evt-${draft.eventId}-created`));
  const again = await events.crosspostEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, groupIds: ["g2", "g3"] },
  });
  assert.deepEqual(again.added, ["g3"]);
  assert.deepEqual(again.skipped, ["g2"]);
  const promoted = await events.crosspostEvent({
    auth: { uid: "alice" },
    data: { eventId: draft.eventId, toGlobal: true },
  });
  assert.equal(promoted.scope, "global");
  const afterGlobal = db.store.get(`events/${draft.eventId}`);
  assert.equal(afterGlobal.scope, "global");
  assert.equal(afterGlobal.groupId, null);
  assert.deepEqual(afterGlobal.groupIds, ["g1", "g2", "g3"]);
  await assert.rejects(
    events.crosspostEvent({
      auth: { uid: "bob" },
      data: { eventId: draft.eventId, groupIds: ["g1"] },
    }),
    (error) => error.code === "permission-denied",
  );
  await assert.rejects(
    events.crosspostEvent({
      auth: { uid: "alice" },
      data: { eventId: draft.eventId, groupIds: [] },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("a future-started event notifies once its start passes", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "events/later": {
      type: "theory",
      creatorId: "alice",
      groupId: "g1",
      title: "Later theory",
      status: "ACTIVE",
      startAt: new Date(Date.now() - 1000),
      endAt: new Date(Date.now() + 3600000),
      startNotifiedAt: null,
      configuration: { prompt: "Is it real?" },
      description: "Body text.",
      tally: { submissions: 0, stances: { agree: 0, disagree: 0 } },
      responsesCount: 0,
    },
  });
  const recorder = recordingBuilder();
  const events = handlers(db, recorder);
  await events.processEventLifecycle();
  const start = recorder.sent.find((item) => item.type === "event_starting");
  assert.ok(start);
  assert.equal(start.id, `event-start-later`);
  const stored = db.store.get("events/later");
  assert.ok(stored.startNotifiedAt);
});

test("poll rewards go to the users who picked winning options", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    "users/carol": { username: "Carol" },
    "users/dave": { username: "Dave" },
    "groups/g1/members/carol": { role: "member", userId: "carol" },
    "groups/g1/members/dave": { role: "member", userId: "dave" },
  });
  const rewarded = [];
  const domains = createEventsDomain({
    db,
    FieldValue,
    HttpsError: TestHttpsError,
    economy: {
      grantDomainRewards: async (userIds, payload) => {
        rewarded.push({ userIds, payload });
      },
    },
    achievements: { evaluate: async () => {} },
  });
  const draft = await domains.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "R",
      groupId: "g1",
      question: "Q?",
      options: [
        { label: "A", imageUrl: "https://img.example/1.png" },
        { label: "B", imageUrl: "https://img.example/2.png" },
      ],
    },
  });
  await domains.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  for (const [uid, optionId] of [["bob", "opt-1"], ["carol", "opt-1"], ["dave", "opt-2"]]) {
    await domains.submitEventResponse({
      auth: { uid },
      data: { eventId: draft.eventId, responseData: { optionId } },
    });
  }
  await domains.endEvent({ auth: { uid: "alice" }, data: { eventId: draft.eventId } });
  assert.equal(rewarded.length, 1);
  assert.deepEqual([...rewarded[0].userIds].sort(), ["bob", "carol"]);
});

test("getEventCreationQuota reports the remaining daily allowance", async () => {
  const db = createFakeDb(seedGroup());
  const events = handlers(db);
  const quota = await events.getEventCreationQuota({ auth: { uid: "alice" } });
  assert.equal(quota.limit, 2);
  assert.equal(quota.count, 0);
  assert.equal(quota.remaining, 2);
  assert.equal(quota.day, new Date().toISOString().slice(0, 10));
  const draft = await events.saveEventDraft({
    auth: { uid: "alice" },
    data: {
      type: "poll",
      title: "Q",
      groupId: "g1",
      question: "Q?",
      options: [
        { label: "A", imageUrl: "https://img.example/1.png" },
        { label: "B", imageUrl: "https://img.example/2.png" },
      ],
    },
  });
  await events.publishEvent({
    auth: { uid: "alice" },
    data: {
      eventId: draft.eventId,
      startAt: new Date(Date.now() - 1000).toISOString(),
      endAt: new Date(Date.now() + 3600000).toISOString(),
    },
  });
  const after = await events.getEventCreationQuota({ auth: { uid: "alice" } });
  assert.equal(after.count, 1);
  assert.equal(after.remaining, 1);
});

function seededEvent(id, extra = {}) {
  return {
    [`events/${id}`]: {
      type: "poll",
      creatorId: "alice",
      groupId: "g1",
      title: "Seeded",
      status: "ACTIVE",
      scope: "group",
      ...extra,
    },
  };
}

test("reportEvent files one queue entry per reporter and retags on repeat", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    ...seededEvent("e1"),
  });
  const events = handlers(db);
  const first = await events.reportEvent({
    auth: { uid: "bob" },
    data: { eventId: "e1", category: "spam", detail: "Repeated posts" },
  });
  assert.equal(first.ok, true);
  assert.equal(first.alreadyReported, false);
  const entry = db.store.get("events/e1/reports/bob");
  assert.equal(entry.category, "spam");
  assert.equal(entry.actorId, "bob");
  assert.equal(entry.targetId, "e1");
  assert.equal(entry.creatorId, "alice");
  assert.equal(entry.status, "open");
  assert.equal(entry.repeatCount, 1);
  const repeat = await events.reportEvent({
    auth: { uid: "bob" },
    data: { eventId: "e1", category: "harassment" },
  });
  assert.equal(repeat.alreadyReported, true);
  const after = db.store.get("events/e1/reports/bob");
  assert.equal(after.category, "harassment");
  assert.equal(after.repeatCount, 2);
  assert.equal(after.actorId, "bob");
  assert.equal(after.targetId, "e1");
});

test("reportEvent rejects self-reports, bad categories, and unknown events", async () => {
  const db = createFakeDb({
    ...seedGroup(),
    ...seededEvent("e1"),
  });
  const events = handlers(db);
  await assert.rejects(
    events.reportEvent({
      auth: { uid: "alice" },
      data: { eventId: "e1", category: "spam" },
    }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    events.reportEvent({
      auth: { uid: "bob" },
      data: { eventId: "e1", category: "not-a-reason" },
    }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    events.reportEvent({
      auth: { uid: "bob" },
      data: { eventId: "missing", category: "spam" },
    }),
    (error) => error.code === "not-found",
  );
  await assert.rejects(
    events.reportEvent({ data: { eventId: "e1", category: "spam" } }),
    (error) => error.code === "unauthenticated",
  );
  assert.equal(db.store.has("events/e1/reports/bob"), false);
});

test("reportEvent rate-limits new reports per reporter per hour", async () => {
  const seeded = {};
  for (let index = 1; index <= 11; index += 1) {
    Object.assign(seeded, seededEvent(`e${index}`));
  }
  const db = createFakeDb({ ...seedGroup(), ...seeded });
  const events = handlers(db);
  for (let index = 1; index <= 10; index += 1) {
    const result = await events.reportEvent({
      auth: { uid: "bob" },
      data: { eventId: `e${index}`, category: "spam" },
    });
    assert.equal(result.ok, true);
  }
  await assert.rejects(
    events.reportEvent({
      auth: { uid: "bob" },
      data: { eventId: "e11", category: "spam" },
    }),
    (error) => error.code === "resource-exhausted",
  );
  const carol = await events.reportEvent({
    auth: { uid: "carol" },
    data: { eventId: "e11", category: "spam" },
  });
  assert.equal(carol.ok, true);
});
