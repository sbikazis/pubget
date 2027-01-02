"use strict";

const assert = require("node:assert/strict");
const test = require("node:test");
const {
  KIRARI, TRANSITIONS, transitionStatus, normalizeTags, normalizeEditSettings, rankKirari,
  isFeedCursorAfter, isKirariSeenActive, shouldCountEarlySkip, calculateVerifiedPlayback, diversifyKirari,
  trendingScore, velocityWindowPatch, kirariState, hashtagContextFromReels, createKirariDomain,
  normalizeKirariStickerKey, KIRARI_STICKER_KEYS,
} = require("../src/kirariDomain");

class TestHttpsError extends Error {
  constructor(code, message) { super(message); this.code = code; }
}

test("Kirari contract has strict media and daily upload limits", () => {
  assert.equal(KIRARI.minDurationSeconds, 3);
  assert.equal(KIRARI.maxDurationSeconds, 60);
  assert.equal(KIRARI.maxBytes, 500 * 1024 * 1024);
  assert.equal(KIRARI.dailyUploadLimit, 10);
  assert.equal(KIRARI.qualifiedViewSeconds, 3);
  assert.equal(KIRARI.completionPercent, 95);
});

test("Kirari lifecycle only allows declared transitions", () => {
  assert.equal(transitionStatus("uploading", "processing"), true);
  assert.equal(transitionStatus("processing", "preparing"), true);
  assert.equal(transitionStatus("preparing", "published"), true);
  assert.equal(transitionStatus("published", "processing"), false);
  assert.equal(transitionStatus("published", "rejected"), true, "moderators may reject a published reel");
  assert.equal(transitionStatus("rejected", "published"), true, "moderator-approved appeals may restore rejected reels");
  assert.equal(transitionStatus("deleted", "published"), false);
  assert.equal(transitionStatus("failed", "uploading"), true);
  assert.equal(transitionStatus("unknown", "unknown"), false);
  assert.equal(transitionStatus("unknown", "published"), false);
  assert.equal(TRANSITIONS.deleted.size, 0);
});

test("hashtag normalization removes duplicates and unsafe characters", () => {
  assert.deepEqual(normalizeTags(["#Anime", "anime", " One_Piece! "]), ["anime", "one_piece"]);
  assert.deepEqual(normalizeTags(null), []);
  assert.throws(() => normalizeTags(new Array(13).fill("tag")));
});
test("Kirari editor metadata clamps settings and strips control characters from overlay text", () => {
  const settings = normalizeEditSettings({
    trimStartSeconds: 8, trimEndSeconds: 24, speed: 1.5, filter: "warm",
    overlayText: "  First line\nSecond\u0000line  ",
    overlayStartSeconds: 12, overlayEndSeconds: 18, coverTimeSeconds: 20,
    originalAudioVolume: 1.4, addedAudioVolume: -0.2,
  });
  assert.equal(settings.overlayText, "First line Second line");
  assert.equal(settings.trimStartSeconds, 8);
  assert.equal(settings.trimEndSeconds, 24);
  assert.equal(settings.speed, 1.5);
  assert.equal(settings.filter, "warm");
  assert.equal(settings.coverTimeSeconds, 20);
  assert.equal(settings.overlayStartSeconds, 12);
  assert.equal(settings.overlayEndSeconds, 18);
  assert.equal(settings.originalAudioVolume, 1);
  assert.equal(settings.addedAudioVolume, 0);
  assert.equal(normalizeEditSettings({ overlayText: "x".repeat(100) }).overlayText.length, 80);
});

test("Kirari sticker comments accept only the original Pubget sticker catalog", () => {
  assert.equal(KIRARI_STICKER_KEYS.size, 12);
  assert.equal(normalizeKirariStickerKey("reactions/heart"), "reactions/heart");
  assert.equal(normalizeKirariStickerKey(null), null);
  assert.throws(() => normalizeKirariStickerKey("user/local-file"));
  assert.throws(() => normalizeKirariStickerKey("reactions/heart\nmalicious"));
});

test("Kirari ranking is bounded and reacts to relevance and negative feedback", () => {
  const now = Date.now();
  const base = {
    creatorId: "creator", hashtags: ["one_piece"],
    createdAt: { toMillis: () => now },
    qualifiedViewsCount: 100, completionCount: 70,
    likesCount: 20, commentsCount: 5, savesCount: 5, sharesCount: 2,
    creatorQuality: 80, negativeFeedbackCount: 0,
  };
  const relevant = rankKirari(base, { interests: ["one_piece"], creatorIds: [] }, now);
  const irrelevant = rankKirari(base, { interests: ["bleach"], creatorIds: [] }, now);
  const negative = rankKirari({ ...base, negativeFeedbackCount: 100 }, { interests: ["one_piece"] }, now);
  const strongWatch = rankKirari({
    ...base, durationSeconds: 20, totalQualifiedWatchSeconds: 1800,
    earlySkipCount: 0, replayCount: 25,
  }, { interests: ["one_piece"] }, now);
  const earlySkip = rankKirari({
    ...base, durationSeconds: 20, totalQualifiedWatchSeconds: 100,
    earlySkipCount: 80, replayCount: 0,
  }, { interests: ["one_piece"] }, now);
  assert.ok(relevant > irrelevant);
  assert.ok(relevant > negative);
  assert.ok(strongWatch > earlySkip, "qualified watch and replay should improve ranking over early skips");
  assert.ok(relevant >= 0 && relevant <= 100);
});

test("private Kirari callables reject unauthenticated requests before touching Firestore", async () => {
  const domain = createKirariDomain({
    db: { collection() { throw new Error("database must not be touched"); } },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  for (const [name, data] of [
    ["startUpload", {}],
    ["finalizeUpload", { reelId: "r1" }],
    ["retryProcessing", { reelId: "r1" }],
    ["cancelUpload", { reelId: "r1" }],
    ["deleteReel", { reelId: "r1" }],
    ["setCreatorMute", { creatorId: "bob" }],
    ["resetRecommendationProfile", {}],
    ["getCreatorAnalytics", {}],
    ["getSavedReels", {}],
    ["action", { reelId: "r1", kind: "like" }],
    ["addComment", { reelId: "r1", text: "hi" }],
    ["commentAction", { reelId: "r1", commentId: "c1", kind: "like" }],
    ["startPlayback", { reelId: "r1" }],
    ["recordPlayback", { reelId: "r1", sessionId: "s1", eventId: "e1" }],
    ["submitKirariAppeal", { reelId: "r1", reason: "please review" }],
    ["getKirariAppealStatus", { reelId: "r1" }],
    ["resolveKirariAppeal", { appealId: "a1", decision: "approved" }],
  ]) {
    await assert.rejects(
      domain[name]({ data }),
      (error) => error.code === "unauthenticated",
    );
  }
});

test("public Kirari reads are explicitly allowlisted for guests", () => {
  assert.deepEqual([...require("../src/kirariDomain").KIRARI_PUBLIC_READS].sort(), [
    "getAudioLibrary", "getAudioTrack", "getComments", "getCreatorReels", "getFeed",
    "getHashtagFeed", "getReel", "getReelsByAudio", "getReelsByEntity",
  ]);
});

test("editor settings are bounded and unsafe filter values fall back to original", () => {
  assert.deepEqual(normalizeEditSettings({
    trimStartSeconds: -10,
    trimEndSeconds: 999,
    speed: 9,
    filter: "arbitrary",
    overlayText: "x".repeat(100),
    coverTimeSeconds: -5,
  }), {
    trimStartSeconds: 0,
    trimEndSeconds: 60,
    speed: 2,
    filter: "none",
    overlayText: "x".repeat(80),
    coverTimeSeconds: 0,
    originalAudioVolume: 1,
    addedAudioVolume: 0.85,
    cropX: 0.5,
    cropY: 0.5,
    overlayStartSeconds: 0,
    overlayEndSeconds: 60,
  });
  const bounded = normalizeEditSettings({
    trimStartSeconds: 55, trimEndSeconds: 2, coverTimeSeconds: 0,
    originalAudioVolume: 4, addedAudioVolume: -2,
    overlayStartSeconds: 90, overlayEndSeconds: 1,
  });
  assert.equal(bounded.trimEndSeconds, 58);
  assert.equal(bounded.coverTimeSeconds, 55);
  assert.equal(bounded.originalAudioVolume, 1);
  assert.equal(bounded.addedAudioVolume, 0);
  assert.equal(bounded.overlayStartSeconds, 58);
  assert.equal(bounded.overlayEndSeconds, 58);
});

test("Kirari metadata accepts bounded catalog IDs and rejects malformed IDs and categories", () => {
  assert.deepEqual(require("../src/kirariDomain").normalizeEntityIds(
    ["jikan:1", "anilist:22", "jikan:1"], "animeIds", 5,
  ), ["jikan:1", "anilist:22"]);
  assert.deepEqual(require("../src/kirariDomain").normalizeEntityIds(
    ["1", "22"], "animeIds", 5,
  ), ["1", "22"]);
  assert.throws(() => require("../src/kirariDomain").normalizeEntityIds(
    ["not-a-catalog-id"], "animeIds", 5,
  ));
  assert.throws(() => require("../src/kirariDomain").normalizeEntityIds(
    new Array(6).fill("jikan:1"), "animeIds", 5,
  ));
  assert.throws(() => require("../src/kirariDomain").normalizeMentions(["bad id"]));
  assert.deepEqual(require("../src/kirariDomain").normalizeCatalogMetadata(
    [{ id: "jikan:1", title: "One Piece" }],
    ["jikan:1"], "animeMetadata", "title",
  ), [{ id: "jikan:1", title: "One Piece" }]);
  assert.throws(() => require("../src/kirariDomain").normalizeCatalogMetadata(
    [{ id: "jikan:2", title: "Wrong title" }],
    ["jikan:1"], "animeMetadata", "title",
  ));
});

test("new upload keeps original-audio reuse disabled unless the creator explicitly opts in", async () => {
  let created = null;
  const db = {
    collection(name) {
      if (name === "kirariUploadLocks" || name === "kirariUploadQuotas" || name === "kirariUploadKeys") {
        return { doc: () => ({ get: async () => ({ exists: false, data: () => ({}) }) }) };
      }
      if (name === "kirari") return { doc: () => ({}) };
      if (name === "public_profiles") return {
        doc: (id) => ({ get: async () => ({
          exists: id === "mentioned-user",
          data: () => ({ username: "canonical-fan" }),
        }) }),
      };
      if (name === "users") return {
        doc: () => ({ get: async () => ({ exists: false, data: () => ({}) }) }),
      };
      throw new Error("unexpected collection " + name);
    },
    runTransaction: async (fn) => fn({
      get: async (ref) => ({ exists: false, data: () => ({}) }),
      create: (ref, data) => {
        if (data && Object.prototype.hasOwnProperty.call(data, 'allowOriginalAudioReuse')) {
          created = data;
        }
      },
      set() {},
    }),
  };
  const domain = createKirariDomain({
    db, FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError, bucket: {},
    catalog: {
      getAnime: async (id) => ({ id, title: "Canonical Anime" }),
      getCharacter: async (id) => ({ id, name: "Canonical Character" }),
    },
  });
  await domain.startUpload({
    auth: { uid: "creator" },
    data: {
      caption: "", hashtags: [], idempotencyKey: "test-upload-key-1",
      animeIds: ["jikan:1"], animeMetadata: [{ id: "jikan:1", title: "One Piece" }],
      characterIds: ["anilist:22"], characterMetadata: [{ id: "anilist:22", name: "Luffy" }],
      mentions: ["mentioned-user"], mentionMetadata: [{ id: "mentioned-user", username: "fan" }],
      contentCategory: "amv",
    },
  });
  assert.equal(created.allowOriginalAudioReuse, false);
  assert.deepEqual(created.animeIds, ["jikan:1"]);
  assert.deepEqual(created.animeMetadata, [{ id: "jikan:1", title: "Canonical Anime" }]);
  assert.deepEqual(created.characterMetadata, [{ id: "anilist:22", name: "Canonical Character" }]);
  assert.deepEqual(created.mentions, ["mentioned-user"]);
  assert.deepEqual(created.mentionMetadata, [{ id: "mentioned-user", username: "canonical-fan" }]);
  assert.equal(created.contentCategory, "amv");
});

test("Kirari upload rejects unknown canonical Anime and Character IDs before writing", async () => {
  let transactionStarted = false;
  const db = {
    collection(name) {
      if (name === "kirariUploadLocks" || name === "kirariUploadQuotas" || name === "kirariUploadKeys") {
        return { doc: () => ({}) };
      }
      if (name === "kirari") return { doc: () => ({}) };
      throw new Error("unexpected collection " + name);
    },
    runTransaction: async () => { transactionStarted = true; },
  };
  const domain = createKirariDomain({
    db, FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError, bucket: {},
    catalog: {
      getAnime: async () => null,
      getCharacter: async () => null,
    },
  });
  await assert.rejects(domain.startUpload({
    auth: { uid: "creator" },
    data: {
      caption: "", hashtags: [], idempotencyKey: "unknown-catalog-id",
      animeIds: ["jikan:999999999"], characterIds: ["anilist:999999999"],
    },
  }), (error) => error.code === "invalid-argument");
  assert.equal(transactionStarted, false, "invalid catalog metadata must not reserve quota or create a reel");
});

test("Kirari idempotency keys cannot be reused for a different upload payload", async () => {
  const keyPath = "kirariUploadKeys/creator_same-key-123";
  const makeRef = (path) => ({
    path,
    collection: (name) => ({ doc: (id) => makeRef(path + "/" + name + "/" + id) }),
  });
  const db = {
    collection: (name) => ({ doc: (id) => makeRef(name + "/" + id) }),
    runTransaction: async (work) => work({
      get: async (ref) => ({
        exists: ref.path === keyPath,
        data: () => ref.path === keyPath ? {
          reelId: "existing-reel",
          storagePath: "kirari/creator/existing-reel/source.mp4",
          requestFingerprint: "different-payload-fingerprint",
        } : {},
      }),
      create: () => { throw new Error("a mismatched idempotency key must not create a reel"); },
      set: () => { throw new Error("a mismatched idempotency key must not write"); },
    }),
  };
  const domain = createKirariDomain({
    db, FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError, bucket: {},
  });
  await assert.rejects(domain.startUpload({
    auth: { uid: "creator" },
    data: { caption: "A different reel", hashtags: [], idempotencyKey: "same-key-123" },
  }), (error) => error.code === "already-exists");
});

test("Kirari upload requires group membership and event participation for context references", async () => {
  async function runCase({ groupId = null, eventId = null, documents }) {
    let writes = 0;
    const makeRef = (path) => ({
      path,
      collection: (name) => ({ doc: (id) => makeRef(path + "/" + name + "/" + id) }),
    });
    const db = {
      collection: (name) => ({ doc: (id) => makeRef(name + "/" + id) }),
      runTransaction: async (work) => work({
        get: async (ref) => {
          const data = documents[ref.path];
          return { exists: data != null, data: () => data || {} };
        },
        create: () => { writes += 1; },
        set: () => { writes += 1; },
        update: () => { writes += 1; },
      }),
    };
    const domain = createKirariDomain({
      db, FieldValue: { serverTimestamp: () => "now" },
      HttpsError: TestHttpsError, bucket: {},
    });
    await assert.rejects(domain.startUpload({
      auth: { uid: "creator" },
      data: {
        caption: "", hashtags: [], idempotencyKey: "context-check-key",
        ...(groupId ? { groupId } : {}),
        ...(eventId ? { eventId } : {}),
      },
    }), (error) => error.code === "permission-denied");
    assert.equal(writes, 0, "unauthorized context references must not create a reel or reserve quota");
  }

  await runCase({
    groupId: "group-1",
    documents: {
      "groups/group-1": { founderId: "someone-else", ownerId: "someone-else" },
    },
  });
  await runCase({
    eventId: "event-1",
    documents: {
      "events/event-1": { status: "ACTIVE", creatorId: "someone-else", scope: "global" },
    },
  });
  await runCase({
    documents: {
      "users/creator": {
        moderationState: "restricted",
        restrictedUntil: new Date(Date.now() + 60_000),
      },
    },
  });
});

test("Kirari upload rejects a Character unrelated to the selected Anime", async () => {
  const domain = createKirariDomain({
    db: { collection() { throw new Error("database must not be touched"); } },
    FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
    catalog: {
      getAnime: async (id) => ({ id, title: "Canonical Anime" }),
      getCharacter: async (id) => ({ id, name: "Canonical Character", animeIds: ["jikan:2"] }),
    },
  });
  await assert.rejects(domain.startUpload({
    auth: { uid: "creator" },
    data: {
      caption: "", hashtags: [], idempotencyKey: "mismatched-tags-1",
      animeIds: ["jikan:1"], characterIds: ["jikan:3"],
    },
  }), (error) => error.code === "invalid-argument" &&
    /does not belong/.test(error.message));
});

test("Kirari upload fails closed when the canonical catalog is unavailable", async () => {
  const domain = createKirariDomain({
    db: { collection() { throw new Error("database must not be touched"); } },
    FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
    catalog: { getAnime: async () => { throw new Error("provider unavailable"); }, getCharacter: async () => null },
  });
  await assert.rejects(domain.startUpload({
    auth: { uid: "creator" },
    data: { caption: "", hashtags: [], idempotencyKey: "catalog-offline-1", animeIds: ["jikan:1"] },
  }), (error) => error.code === "unavailable");
});

test("audio catalog returns only approved reusable tracks with a bounded page size", async () => {
  const filters = [];
  let requestedLimit = 0;
  const docs = [{
    id: "theme_1",
    data: () => ({
      title: "Opening theme", artist: "Artist", license: "CC BY 4.0",
      attribution: "Artist / label", audioPath: "kirari-audio/theme_1/audio.mp3",
      status: "approved", allowReuse: true,
    }),
  }];
  const query = {
    where(field, operator, value) { filters.push([field, operator, value]); return this; },
    orderBy(field, direction) { filters.push([field, direction]); return this; },
    limit(value) { requestedLimit = value; return this; },
    async get() { return { docs }; },
  };
  const domain = createKirariDomain({
    db: { collection: () => query },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const result = await domain.getAudioLibrary({
    auth: { uid: "viewer" }, data: { limit: 500 },
  });
  assert.equal(requestedLimit, 51);
  assert.deepEqual(filters.slice(0, 2), [
    ["status", "==", "approved"],
    ["allowReuse", "==", true],
  ]);
  assert.equal(result.items[0].id, "theme_1");
  assert.equal(result.hasMore, false);
  assert.equal(result.nextCursor, "theme_1");
});

test("audio publishing requires explicit reuse approval and preserves attribution", async () => {
  let saved = null;
  const domain = createKirariDomain({
    db: {
      collection: () => ({
        doc: () => ({
          set: async (data) => { saved = data; },
        }),
      }),
    },
    FieldValue: { serverTimestamp: () => "server-time" },
    HttpsError: TestHttpsError,
    bucket: {
      file: (path) => ({
        getMetadata: async () => [{
          size: "2048",
          contentType: path.endsWith(".mp3") ? "audio/mpeg" : "application/octet-stream",
        }],
      }),
    },
  });
  const result = await domain.publishAudioTrack({
    auth: { uid: "admin", token: { admin: true } },
    data: {
      audioId: "theme_1", title: "Opening theme", artist: "Artist",
      license: "CC BY 4.0", attribution: "Artist / label",
      creatorId: "source_creator",
      audioPath: "kirari-audio/theme_1/audio.mp3",
      approved: true, allowReuse: true,
    },
  });
  assert.deepEqual(result, { ok: true, audioId: "theme_1" });
  assert.equal(saved.status, "approved");
  assert.equal(saved.allowReuse, true);
  assert.equal(saved.license, "CC BY 4.0");
  assert.equal(saved.attribution, "Artist / label");
  assert.equal(saved.creatorId, "source_creator");
});

test("audio publishing rejects missing rights approval and oversized files", async () => {
  const makeDomain = (size) => createKirariDomain({
    db: { collection() { throw new Error("database must not be written"); } },
    FieldValue: { serverTimestamp: () => "server-time" },
    HttpsError: TestHttpsError,
    bucket: { file: () => ({
      getMetadata: async () => [{ size: String(size), contentType: "audio/mpeg" }],
    }) },
  });
  const request = {
    auth: { uid: "admin", token: { admin: true } },
    data: {
      audioId: "theme_1", title: "Opening theme", artist: "Artist",
      license: "CC BY 4.0", attribution: "Artist / label",
      audioPath: "kirari-audio/theme_1/audio.mp3",
      approved: true, allowReuse: true,
    },
  };
  await assert.rejects(
    makeDomain(1024).publishAudioTrack({
      ...request, data: { ...request.data, approved: false },
    }),
    (error) => error.code === "failed-precondition",
  );
  await assert.rejects(
    makeDomain(26 * 1024 * 1024).publishAudioTrack(request),
    (error) => error.code === "invalid-argument",
  );
});

test("admin moderation and audio catalog endpoints require the admin claim", async () => {
  const domain = createKirariDomain({
    db: { collection() { throw new Error("database must not be touched"); } },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  for (const name of ["publishAudioTrack", "reviewContent", "getModerationQueue"]) {
    await assert.rejects(
      domain[name]({ auth: { uid: "member", token: { admin: false } }, data: {} }),
      (error) => error.code === "permission-denied",
    );
  }
});


test("Kirari moderation workflows accept moderators while audio publishing stays admin-only", async () => {
  const reel = { status: "published", moderationStatus: "review_pending", creatorId: "creator" };
  const appeal = { status: "pending", reelId: "reel-1" };
  const queueWrites = [];
  const makeRef = (path) => ({
    path,
    async get() {
      const value = path === "kirari/reel-1" ? reel
        : path === "kirariAppeals/reel-1_creator" ? appeal : null;
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    async update(patch) {
      const value = path === "kirari/reel-1" ? reel : appeal;
      Object.assign(value, patch);
    },
    async set(data) { queueWrites.push({ path, data }); },
  });
  const db = {
    collection(name) {
      if (name === "kirariModerationQueue" || name === "kirariAppeals") return {
        doc: (id) => makeRef(name + "/" + id),
        where() { return this; },
        orderBy() { return this; },
        limit() { return this; },
        get: async () => ({
          docs: name === "kirariAppeals"
            ? [{ id: "reel-1_creator", data: () => ({ ...appeal, uid: "creator" }) }]
            : [],
        }),
      };
      return { doc: (id) => makeRef(name + "/" + id) };
    },
    runTransaction: async (work) => work({
      get: async (target) => target.get(),
      update: (target, patch) => Object.assign(
        target.path === "kirari/reel-1" ? reel : appeal, patch,
      ),
      set: (target, data) => queueWrites.push({ path: target.path, data }),
    }),
  };
  const domain = createKirariDomain({
    db,
    FieldValue: { serverTimestamp: () => "server-time", delete: () => "deleted" },
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const moderator = { uid: "moderator", token: { moderator: true, admin: false } };
  const queue = await domain.getModerationQueue({ auth: moderator, data: {} });
  assert.equal(queue.items.length, 1);
  assert.equal(queue.items[0].contentType, "appeal");
  assert.equal(queue.items[0].appealId, "reel-1_creator");
  assert.equal(queue.items[0].creatorId, "creator");
  await domain.reviewContent({
    auth: moderator, data: { reelId: "reel-1", decision: "approved" },
  });
  assert.equal(reel.moderationStatus, "approved");
  reel.moderationStatus = "review_pending";
  await domain.reviewContent({
    auth: moderator, data: { reelId: "reel-1", decision: "restricted" },
  });
  assert.equal(reel.status, "published");
  assert.equal(reel.moderationStatus, "restricted");
  // A moderator-approved appeal is the only path that restores a rejected reel.
  reel.status = "rejected";
  reel.moderationStatus = "rejected";
  await domain.resolveKirariAppeal({
    auth: moderator,
    data: { appealId: "reel-1_creator", decision: "approved", note: "appeal accepted" },
  });
  assert.equal(reel.status, "published");
  assert.equal(reel.moderationStatus, "approved");
  assert.equal(appeal.status, "approved");
  assert.ok(queueWrites.length >= 2);
  await assert.rejects(
    domain.publishAudioTrack({ auth: moderator, data: {} }),
    (error) => error.code === "permission-denied",
  );
});

test('feed cursor uses score descending and id ascending', () => {
  assert.equal(isFeedCursorAfter(9, 'b', 10, 'a'), true);
  assert.equal(isFeedCursorAfter(10, 'b', 10, 'a'), true);
  assert.equal(isFeedCursorAfter(10, 'a', 10, 'a'), false);
  assert.equal(isFeedCursorAfter(11, 'z', 10, 'a'), false);
  assert.equal(isFeedCursorAfter(9, 'z', NaN, null), true);
  assert.equal(isFeedCursorAfter(10, 'a', 10, null), true);
  assert.equal(isFeedCursorAfter(10, 'a', Infinity, 'b'), true);
  assert.equal(isFeedCursorAfter(10, 'c', 10, 'b'), true);
  assert.equal(isFeedCursorAfter(10, 'a', 10, 'c'), false);
});


test("Kirari feed fails closed when privacy-filter lookup fails", async () => {
  const db = {
    collection(name) {
      if (name === "users") return {
        doc: () => ({
          get: async () => ({ data: () => ({}) }),
          collection: () => {
            const query = {
              orderBy: () => query,
              limit: () => query,
              get: async () => ({ docs: [] }),
            };
            return query;
          },
        }),
      };
      if (name === "friendships") return {
        where: () => {
          const query = {
            limit: () => query,
            get: async () => { throw new Error("privacy lookup unavailable"); },
          };
          return query;
        },
      };
      if (name === "respects") return {
        where: () => {
          const query = {
            limit: () => query,
            get: async () => ({ docs: [] }),
          };
          return query;
        },
      };
      throw new Error("unexpected collection " + name);
    },
  };
  const domain = createKirariDomain({ db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {} });
  await assert.rejects(
    domain.getFeed({ auth: { uid: "viewer" }, data: { type: "forYou" } }),
    /privacy lookup unavailable/,
  );
});

test("For You ranking rewards verified watch time and completion with small-sample smoothing", () => {
  const now = Date.now();
  const base = {
    creatorId: "creator", durationSeconds: 20,
    createdAt: { toMillis: () => now },
    qualifiedViewsCount: 100, completionCount: 50,
    totalQualifiedWatchSeconds: 500, earlySkipCount: 0, replayCount: 0,
  };
  const highRetention = rankKirari({
    ...base, completionCount: 90, totalQualifiedWatchSeconds: 1700, replayCount: 20,
  }, { interests: [], creatorIds: [] }, now);
  const lowRetention = rankKirari({
    ...base, completionCount: 10, totalQualifiedWatchSeconds: 150, earlySkipCount: 70,
  }, { interests: [], creatorIds: [] }, now);
  assert.ok(highRetention > lowRetention);
});

test("For You diversity caps repeated creators and anime while retaining exploration", () => {
  const candidates = [
    { id: "r1", creatorId: "same", animeId: "one", _rank: 100, _relevant: true },
    { id: "r2", creatorId: "same", animeId: "one", _rank: 99, _relevant: true },
    { id: "r3", creatorId: "same", animeId: "one", _rank: 98, _relevant: true },
    { id: "r4", creatorId: "other", animeId: "one", _rank: 97, _relevant: true },
    { id: "e1", creatorId: "explorer", animeId: "new", _rank: 90, _relevant: false },
    { id: "e2", creatorId: "explorer-2", animeId: "new-2", _rank: 80, _relevant: false },
  ];
  const page = diversifyKirari(candidates, 5, 0.2);
  assert.equal(page.length, 4, "the page should preserve diversity when fewer unique candidates exist");
  assert.ok(page.some((item) => item._relevant === false), "one slot should explore outside interests");
  assert.ok(page.filter((item) => item.creatorId === "same").length <= 2);
  assert.ok(page.filter((item) => item.animeId === "one").length <= 2);
});

test("For You ranking does not consume client-supplied playback counters", () => {
  const now = Date.now();
  const base = {
    creatorId: "creator", durationSeconds: 20,
    createdAt: { toMillis: () => now },
    qualifiedViewsCount: 20, completionCount: 10,
    totalQualifiedWatchSeconds: 200, earlySkipCount: 2, replayCount: 1,
  };
  const normal = rankKirari(base, { interests: [], creatorIds: [] }, now);
  const forged = rankKirari({
    ...base, clientWatchSeconds: 999999, clientCompletionCount: 999999,
    clientReplayCount: 999999, clientEarlySkipCount: 0,
  }, { interests: [], creatorIds: [] }, now);
  assert.equal(forged, normal);
});

test("Kirari seen history expires after 30 days and can be refreshed", () => {
  const now = 200 * 24 * 60 * 60 * 1000;
  const active = {
    id: "reel-1",
    exists: true,
    data: () => ({ seenAt: { toMillis: () => now - 29 * 24 * 60 * 60 * 1000 } }),
  };
  const expired = {
    id: "reel-2",
    exists: true,
    data: () => ({ seenAt: { toMillis: () => now - 31 * 24 * 60 * 60 * 1000 } }),
  };
  assert.equal(isKirariSeenActive(active, now), true);
  assert.equal(isKirariSeenActive(expired, now), false);
  assert.equal(isKirariSeenActive({ exists: false }, now), false);
});

test("server early-skip policy only counts recent unqualified playback transitions", () => {
  const now = 100000;
  const valid = {
    viewerId: "viewer", uid: "viewer", qualified: false, skipCounted: false,
    creditedSeconds: 1, lastHeartbeatAt: now - 2000,
    creatorId: "creator", reelStatus: "published", now,
  };
  assert.equal(shouldCountEarlySkip(valid), true);
  assert.equal(shouldCountEarlySkip({ ...valid, qualified: true }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, skipCounted: true }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, creditedSeconds: 3 }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, viewerId: "attacker" }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, creatorId: "viewer" }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, reelStatus: "deleted" }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, lastHeartbeatAt: now - 16000 }), false);
  assert.equal(shouldCountEarlySkip({ ...valid, lastHeartbeatAt: now - 100 }), false);
});

test("feed pagination scans beyond a privacy-filtered candidate window without losing the next page", async () => {
  const now = Date.now();
  const blockedCreators = Array.from({ length: 100 }, (_, i) => "blocked_" + i);
  const blockedDocs = blockedCreators.map((creatorId) => ({
    id: "block_" + creatorId,
    data: () => ({ status: "blocked", userA: "viewer", userB: creatorId }),
  }));
  const rows = [
    ...blockedCreators.map((creatorId, i) => ({
      id: "blocked_reel_" + i,
      data: {
        creatorId, status: "published", moderationStatus: "approved",
        rankingScore: 1000 - i, velocityScore: 0, publishedAt: now - i,
        createdAt: now - i, durationSeconds: 20,
      },
    })),
    ...Array.from({ length: 5 }, (_, i) => ({
      id: "visible_" + i,
      data: {
        creatorId: "visible_creator_" + i, status: "published",
        moderationStatus: "approved", rankingScore: 100 - i,
        velocityScore: 0, publishedAt: now - 100 - i,
        createdAt: now - 100 - i, durationSeconds: 20,
      },
    })),
  ];
  const byId = new Map(rows.map((row) => [row.id, row]));
  const makeEmptyQuery = (docs = []) => ({
    where() { return this; }, orderBy() { return this; }, limit() { return this; },
    async get() { return { docs }; },
  });
  const db = {
    collection(name) {
      if (name === "users") return {
        doc: (uid) => ({
          async get() { return { data: () => ({}) }; },
          collection: (sub) => sub === "kirariSeen" ? {
            doc: (id) => ({ async get() { return { id, exists: false }; } }),
            ...makeEmptyQuery(),
          } : makeEmptyQuery(),
        }),
      };
      if (name === "friendships") return {
        where(field) { return makeEmptyQuery(field === "userA" ? blockedDocs : []); },
      };
      if (name === "respects") return { where() { return makeEmptyQuery(); } };
      if (name === "kirari") return {
        doc: (id) => ({
          async get() {
            const row = byId.get(id);
            return row ? { id, exists: true, data: () => row.data } : { exists: false };
          },
        }),
        where() {
          let pageSize = 100;
          let cursorId = null;
          const query = {
            where() { return this; },
            orderBy() { return this; },
            limit(value) { pageSize = value; return this; },
            startAfter(doc) { cursorId = doc.id; return this; },
            async get() {
              const sorted = [...rows].sort((a, b) =>
                b.data.rankingScore - a.data.rankingScore ||
                b.data.publishedAt - a.data.publishedAt ||
                a.id.localeCompare(b.id));
              const start = cursorId ? sorted.findIndex((row) => row.id === cursorId) + 1 : 0;
              return { docs: sorted.slice(start, start + pageSize).map((row) => ({
                id: row.id, data: () => row.data,
              })) };
            },
          };
          return query;
        },
      };
      throw new Error("unexpected collection " + name);
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  const first = await domain.getFeed({
    auth: { uid: "viewer" }, data: { type: "forYou", limit: 3 },
  });
  assert.deepEqual(first.items.map((item) => item.id), ["visible_0", "visible_1", "visible_2"]);
  assert.equal(first.hasMore, true);
  assert.equal(first.nextCursor.scanAfterId, "visible_2");
  const second = await domain.getFeed({
    auth: { uid: "viewer" }, data: { type: "forYou", limit: 3, ...first.nextCursor },
  });
  assert.deepEqual(second.items.map((item) => item.id), ["visible_3", "visible_4"]);
  assert.equal(second.hasMore, false);
});

test("playback retention ignores client claims and is capped by server elapsed time", () => {
  const progress = calculateVerifiedPlayback({
    previousCreditedSeconds: 4,
    lastHeartbeatAt: 1000,
    now: 6500,
    durationSeconds: 20,
  });
  assert.equal(progress.creditedSeconds, 9.5);
  assert.equal(progress.creditedDelta, 5.5);
  assert.equal(progress.verifiedPercent, 47.5);
  const capped = calculateVerifiedPlayback({
    previousCreditedSeconds: 2,
    lastHeartbeatAt: 1000,
    now: 30000,
    durationSeconds: 20,
  });
  assert.equal(capped.creditedSeconds, 12);
  const complete = calculateVerifiedPlayback({
    previousCreditedSeconds: 19,
    lastHeartbeatAt: 1000,
    now: 11000,
    durationSeconds: 20,
  });
  assert.equal(complete.creditedSeconds, 20);
  assert.equal(complete.verifiedPercent, 100);
});


test("Trending feed ranks by rolling velocity and paginates with a stable cursor", async () => {
  const now = Date.now();
  const makeRow = (id, amount, ageMinutes) => {
    const timestamp = now - ageMinutes * 60 * 1000;
    const score = velocityWindowPatch({
      velocityBuckets: {},
      qualifiedViewsCount: 20,
      completionCount: 15,
      negativeFeedbackCount: 0,
    }, amount, timestamp);
    return {
      id,
      data: {
        creatorId: "creator-" + id,
        status: "published",
        moderationStatus: "approved",
        publishedAt: timestamp,
        qualifiedViewsCount: 20,
        completionCount: 15,
        negativeFeedbackCount: 0,
        ...score,
      },
    };
  };
  const rows = [makeRow("hot", 40, 5), makeRow("warm", 10, 10), makeRow("cool", 3, 15)];
  const byId = new Map(rows.map((row) => [row.id, row]));
  const db = {
    collection(name) {
      assert.equal(name, "kirari");
      return {
        doc(id) {
          const row = byId.get(id);
          return {
            id,
            exists: Boolean(row),
            data: () => row?.data,
            async get() {
              return row
                ? { id, exists: true, data: () => row.data }
                : { id, exists: false };
            },
          };
        },
        where() {
          const filters = [];
          let cursorId = null;
          let pageSize = 100;
          return {
            where(field, operator, value) {
              filters.push([field, operator, value]);
              return this;
            },
            orderBy() { return this; },
            startAfter(doc) { cursorId = doc.id; return this; },
            limit(value) { pageSize = value; return this; },
            async get() {
              let selected = rows.filter((row) => filters.every(([field, operator, value]) => {
                if (operator === "==") return row.data[field] === value;
                if (operator === ">") return Number(row.data[field]) > Number(value);
                return true;
              }));
              selected.sort((a, b) =>
                b.data.velocityScore - a.data.velocityScore ||
                b.data.publishedAt - a.data.publishedAt ||
                a.id.localeCompare(b.id));
              if (cursorId) {
                const cursor = byId.get(cursorId);
                selected = selected.filter((row) =>
                  row.data.velocityScore < cursor.data.velocityScore ||
                  (row.data.velocityScore === cursor.data.velocityScore &&
                    (row.data.publishedAt < cursor.data.publishedAt ||
                      (row.data.publishedAt === cursor.data.publishedAt &&
                        row.id.localeCompare(cursorId) > 0))));
              }
              return {
                docs: selected.slice(0, pageSize).map((row) => ({
                  id: row.id, exists: true, data: () => row.data,
                })),
              };
            },
          };
        },
      };
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  const first = await domain.getFeed({ data: { type: "trending", limit: 2 } });
  assert.deepEqual(first.items.map((item) => item.id), ["hot", "warm"]);
  assert.equal(first.hasMore, true);
  const second = await domain.getFeed({
    data: { type: "trending", limit: 2, ...first.nextCursor },
  });
  assert.deepEqual(second.items.map((item) => item.id), ["cool"]);
  assert.equal(second.hasMore, false);
});

test("Following feed queries followed creators in bounded chunks and paginates without gaps", async () => {
  const creatorIds = Array.from({ length: 31 }, (_, index) =>
    "creator_" + String(index).padStart(2, "0"));
  const follows = creatorIds.map((toUserId) => ({
    id: "follow_" + toUserId, data: () => ({ toUserId, value: 5 }),
  }));
  const rows = creatorIds.map((creatorId, index) => ({
    id: "reel_" + String(index).padStart(2, "0"),
    data: {
      creatorId, status: "published", moderationStatus: "approved",
      rankingScore: 100 - index, publishedAt: 1000 - index,
    },
  }));
  const byId = new Map(rows.map((row) => [row.id, row]));
  const chunksSeen = [];
  const makeEmptyQuery = (docs = []) => ({
    orderBy() { return this; },
    limit() { return this; },
    async get() { return { docs }; },
  });
  const db = {
    collection(name) {
      if (name === "users") return {
        doc: () => ({
          async get() { return { data: () => ({}) }; },
          collection: () => makeEmptyQuery(),
        }),
      };
      if (name === "friendships") return {
        where() { return makeEmptyQuery(); },
      };
      if (name === "respects") return {
        where() { return makeEmptyQuery(follows); },
      };
      if (name === "kirari") return {
        doc: (id) => ({
          id,
          exists: byId.has(id),
          data: () => byId.get(id)?.data,
          async get() {
            const row = byId.get(id);
            return row
              ? { id, exists: true, data: () => row.data }
              : { id, exists: false };
          },
        }),
        where(field, operator, value) {
          const filters = [];
          let cursor = null;
          let pageSize = 100;
          const query = {
            where(nextField, nextOperator, nextValue) {
              filters.push([nextField, nextOperator, nextValue]);
              if (nextField === "creatorId" && nextOperator === "in") {
                chunksSeen.push(nextValue.length);
              }
              return this;
            },
            orderBy() { return this; },
            startAfter(doc) { cursor = doc; return this; },
            limit(value) { pageSize = value; return this; },
            async get() {
              let selected = rows.filter((row) => filters.every(([key, op, expected]) => {
                if (op === "in") return expected.includes(row.data[key]);
                return row.data[key] === expected;
              }));
              selected.sort((a, b) =>
                b.data.publishedAt - a.data.publishedAt ||
                a.id.localeCompare(b.id));
              if (cursor) {
                const cursorRow = byId.get(cursor.id);
                selected = selected.filter((row) =>
                  row.data.publishedAt < cursorRow.data.publishedAt ||
                  (row.data.publishedAt === cursorRow.data.publishedAt &&
                    row.id.localeCompare(cursor.id) > 0));
              }
              return {
                docs: selected.slice(0, pageSize).map((row) => ({
                  id: row.id, exists: true, data: () => row.data,
                })),
              };
            },
          };
          if (field) query.where(field, operator, value);
          return query;
        },
      };
      throw new Error("unexpected collection " + name);
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  const first = await domain.getFeed({
    auth: { uid: "viewer" }, data: { type: "following", limit: 3 },
  });
  assert.deepEqual(first.items.map((item) => item.id), ["reel_00", "reel_01", "reel_02"]);
  assert.equal(first.hasMore, true);
  assert.equal(first.nextCursor.scanAfterId, "reel_02");
  assert.ok(chunksSeen.length >= 2);
  assert.ok(chunksSeen.every((size) => size > 0 && size <= 30));

  const second = await domain.getFeed({
    auth: { uid: "viewer" }, data: { type: "following", limit: 3, ...first.nextCursor },
  });
  assert.deepEqual(second.items.map((item) => item.id), ["reel_03", "reel_04", "reel_05"]);
  assert.equal(second.nextCursor.scanAfterId, "reel_05");
  assert.equal(new Set([
    ...first.items.map((item) => item.id),
    ...second.items.map((item) => item.id),
  ]).size, 6);
});


test("saved Kirari reels paginate with a document cursor and never repeat entries", async () => {
  const savedIds = ["saved_1", "saved_2", "saved_3", "saved_4", "saved_5"];
  const savedById = new Map(savedIds.map((id) => [id, {
    id, exists: true, data: () => ({ savedAt: id }),
  }]));
  const reelById = new Map(savedIds.map((id) => [id, {
    id,
    exists: true,
    data: () => ({
      creatorId: "creator_" + id,
      status: "published",
      moderationStatus: "approved",
      caption: id,
    }),
  }]));
  const savedCollection = {
    doc(id) {
      return {
        async get() { return savedById.get(id) || { id, exists: false }; },
      };
    },
    orderBy() {
      let pageSize = 0;
      let cursorId = null;
      const query = {
        startAfter(snapshot) { cursorId = snapshot.id; return this; },
        limit(value) { pageSize = value; return this; },
        async get() {
          const start = cursorId ? savedIds.indexOf(cursorId) + 1 : 0;
          return {
            docs: savedIds.slice(start, start + pageSize)
              .map((id) => savedById.get(id)),
          };
        },
      };
      return query;
    },
  };
  const db = {
    collection(name) {
      if (name === "users") return {
        doc: () => ({ collection: (sub) => {
          assert.equal(sub, "kirariSaved");
          return savedCollection;
        } }),
      };
      if (name === "kirari") return {
        doc: (id) => ({
          async get() { return reelById.get(id) || { id, exists: false }; },
        }),
      };
      if (name === "friendships") return {
        doc: (id) => ({ async get() { return { id, exists: false }; } }),
      };
      if (name === "public_profiles") return {
        doc: (id) => ({ async get() { return { id, exists: false }; } }),
      };
      throw new Error("unexpected collection " + name);
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  const first = await domain.getSavedReels({
    auth: { uid: "viewer" }, data: { limit: 2 },
  });
  assert.deepEqual(first.items.map((item) => item.id), ["saved_1", "saved_2"]);
  assert.equal(first.hasMore, true);
  assert.equal(first.nextCursor, "saved_2");

  const second = await domain.getSavedReels({
    auth: { uid: "viewer" }, data: { limit: 2, cursor: first.nextCursor },
  });
  assert.deepEqual(second.items.map((item) => item.id), ["saved_3", "saved_4"]);
  assert.equal(second.hasMore, true);
  assert.equal(second.nextCursor, "saved_4");

  const third = await domain.getSavedReels({
    auth: { uid: "viewer" }, data: { limit: 2, cursor: second.nextCursor },
  });
  assert.deepEqual(third.items.map((item) => item.id), ["saved_5"]);
  assert.equal(third.hasMore, false);
  assert.equal(third.nextCursor, "saved_5");
  assert.equal(new Set([
    ...first.items, ...second.items, ...third.items,
  ].map((item) => item.id)).size, 5);
});

test("saved Kirari pagination rejects a cursor that is not owned by the viewer", async () => {
  const db = {
    collection(name) {
      if (name === "users") return {
        doc: () => ({ collection: () => ({
          doc: (id) => ({ async get() { return { id, exists: false }; } }),
          orderBy() { return { startAfter() { return this; }, limit() { return this; } }; },
        }) }),
      };
      throw new Error("database should not be queried beyond the saved cursor");
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  await assert.rejects(
    domain.getSavedReels({
      auth: { uid: "viewer" }, data: { limit: 2, cursor: "foreign_or_deleted_cursor" },
    }),
    (error) => error.code === "invalid-argument",
  );
});

test("deleting an unfinished upload refunds its daily quota exactly once", async () => {
  const records = {
    reel: {
      creatorId: "creator", status: "uploading", quotaDay: "2026-11-08",
      idempotencyKey: "upload-key-123", storagePath: "kirari/creator/reel-1/source.mp4",
      originalStoragePath: "kirari/creator/reel-1/source.mp4", renditions: {},
    },
    quota: { count: 4 },
    lock: { reelId: "reel-1" },
    key: { reelId: "reel-1" },
  };
  const refs = {
    reel: { kind: "reel" }, quota: { kind: "quota" },
    lock: { kind: "lock" }, key: { kind: "key" },
  };
  const db = {
    collection(name) {
      return {
        doc(id) {
          if (name === "kirari") return refs.reel;
          if (name === "kirariUploadQuotas") return refs.quota;
          if (name === "kirariUploadLocks") return refs.lock;
          if (name === "kirariUploadKeys") return refs.key;
          throw new Error("unexpected collection " + name);
        },
      };
    },
    async runTransaction(work) {
      const tx = {
        async get(ref) {
          const value = records[ref.kind];
          return { exists: value != null, data: () => value ? { ...value } : undefined };
        },
        update(ref, patch) { Object.assign(records[ref.kind], patch); },
        delete(ref) { delete records[ref.kind]; },
      };
      return work(tx);
    },
  };
  const deletedObjects = [];
  const domain = createKirariDomain({
    db,
    FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError,
    bucket: { file: (path) => ({
      delete: async () => { deletedObjects.push(path); },
    }) },
  });
  await domain.deleteReel({ auth: { uid: "creator" }, data: { reelId: "reel-1" } });
  await domain.deleteReel({ auth: { uid: "creator" }, data: { reelId: "reel-1" } });
  assert.equal(records.reel.status, "deleted");
  assert.equal(records.quota.count, 3);
  assert.equal(records.lock, undefined);
  assert.equal(records.key, undefined);
  assert.equal(deletedObjects.length, 4, "storage cleanup is retried while the quota refund remains single-use");
});


test("playback heartbeats from a superseded reel session cannot earn views or ranking credit", async () => {
  const now = Date.now();
  const refs = new Map();
  const makeRef = (path) => ({
    path,
    id: path.split("/").pop(),
    collection(name) {
      return { doc: (id) => makeRef(path + "/" + name + "/" + id) };
    },
  });
  const snapshots = new Map([
    ["kirari/reel-1", {
      exists: true,
      data: () => ({
        status: "published", moderationStatus: "approved",
        creatorId: "creator", durationSeconds: 20,
      }),
    }],
    ["kirari/reel-1/playbackSessions/session-1", {
      exists: true,
      data: () => ({
        viewerId: "viewer", creditedSeconds: 2,
        lastHeartbeatAt: { toMillis: () => now - 2000 },
        expiresAt: { toMillis: () => now + 60000 },
      }),
    }],
    ["kirari/reel-1/playbackSessions/session-1/events/event-1", {
      exists: false, data: () => ({}),
    }],
    ["kirari/reel-1/viewers/viewer", {
      exists: false, data: () => ({}),
    }],
    ["users/viewer/kirariSeen/reel-1", {
      exists: false, data: () => ({}),
    }],
    ["users/viewer/kirariPlaybackState/active", {
      exists: true,
      data: () => ({ reelId: "reel-2", sessionId: "session-2" }),
    }],
  ]);
  let writes = 0;
  const db = {
    collection(name) {
      return {
        doc: (id) => makeRef(name + "/" + id),
      };
    },
    async runTransaction(callback) {
      return callback({
        async get(reference) {
          return snapshots.get(reference.path) || { exists: false, data: () => ({}) };
        },
        update() { writes++; },
        set() { writes++; },
        create() { writes++; },
      });
    },
  };
  const domain = createKirariDomain({
    db,
    FieldValue: {
      serverTimestamp: () => now,
      increment: (value) => value,
    },
    HttpsError: TestHttpsError,
    bucket: {},
  });

  await assert.rejects(
    domain.recordPlayback({
      auth: { uid: "viewer" },
      data: { reelId: "reel-1", sessionId: "session-1", eventId: "event-1" },
    }),
    (error) => error.code === "failed-precondition",
  );
  assert.equal(writes, 0, "stale sessions must not write playback counters or events");
});

test("creator analytics refuses to read another creator's dashboard", async () => {
  const domain = createKirariDomain({
    db: { collection() { throw new Error("database must not be touched"); } },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  await assert.rejects(
    domain.getCreatorAnalytics({
      auth: { uid: "alice" },
      data: { creatorId: "bob" },
    }),
    (error) => error.code === "permission-denied",
  );
});

test("creator analytics returns honest zero state without published reels", async () => {
  let requestedLimit = 0;
  const filters = [];
  const query = {
    where(...args) { filters.push(args); return this; },
    orderBy(...args) { filters.push(args); return this; },
    limit(value) { requestedLimit = value; return this; },
    async get() { return { docs: [] }; },
  };
  const domain = createKirariDomain({
    db: { collection: () => query },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });

  const result = await domain.getCreatorAnalytics({
    auth: { uid: "alice" }, data: { limit: 99 },
  });

  assert.equal(requestedLimit, 201);
  assert.deepEqual(filters.slice(0, 3), [
    ["creatorId", "==", "alice"],
    ["status", "==", "published"],
    ["moderationStatus", "==", "approved"],
  ]);
  assert.equal(result.overview.reelCount, 0);
  assert.equal(result.overview.views, 0);
  assert.equal(result.overview.averageWatchSeconds, 0);
  assert.equal(result.overview.completionRate, 0);
  assert.deepEqual(result.items, []);
  assert.deepEqual(result.topReels, []);
  assert.deepEqual(result.topHashtags, []);
  assert.ok(result.unavailableMetrics.includes("uniqueViewers"));
  assert.ok(result.unavailableMetrics.includes("retentionCurve"));
});

test("creator analytics derives rates only from server-credited counters", async () => {
  const docs = [
    {
      id: "r1",
      data: () => ({
        caption: "First reel", coverPath: "c1",
        publishedAt: { toMillis: () => 1000 },
        durationSeconds: 30,
        impressionsCount: 200, viewsCount: 60, qualifiedViewsCount: 50,
        totalQualifiedWatchSeconds: 900, completionCount: 45, replayCount: 12,
        likesCount: 30, commentsCount: 6, savesCount: 5, sharesCount: 4,
        earlySkipCount: 20, negativeFeedbackCount: 2, velocityScore: 9,
        hashtags: ["anime"],
        animeMetadata: [{ title: "One Piece" }],
        characterMetadata: [{ name: "Zoro" }],
        audioAttribution: { title: "Theme" },
      }),
    },
    {
      id: "r2",
      data: () => ({
        caption: "Second reel", coverPath: "c2",
        publishedAt: { toMillis: () => 2000 },
        durationSeconds: 20,
        impressionsCount: 100, viewsCount: 40, qualifiedViewsCount: 30,
        totalQualifiedWatchSeconds: 600, completionCount: 20, replayCount: 8,
        likesCount: 10, commentsCount: 4, savesCount: 2, sharesCount: 1,
        earlySkipCount: 10, negativeFeedbackCount: 1, velocityScore: 5,
        hashtags: ["anime", "amv"],
        animeMetadata: [{ title: "One Piece" }],
        characterMetadata: [{ name: "Luffy" }],
        audioAttribution: { title: "Theme" },
      }),
    },
  ];
  const query = {
    where() { return this; },
    orderBy() { return this; },
    limit() { return this; },
    async get() { return { docs }; },
  };
  const domain = createKirariDomain({
    db: { collection: () => query },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });

  const result = await domain.getCreatorAnalytics({
    auth: { uid: "alice" }, data: { limit: 2 },
  });

  assert.equal(result.overview.impressions, 300);
  assert.equal(result.overview.views, 100);
  assert.equal(result.overview.qualifiedViews, 80);
  assert.equal(result.overview.watchSeconds, 1500);
  assert.equal(result.overview.averageWatchSeconds, 15);
  assert.equal(result.overview.completionRate, 65);
  assert.equal(result.overview.replayRate, 20);
  assert.equal(result.overview.earlySkipRate, 10);
  assert.equal(result.overview.engagementRate, 62);
  assert.equal(result.overview.negativeFeedback, 3);
  assert.deepEqual(result.topReels.map((reel) => reel.id), ["r1", "r2"]);
  assert.deepEqual(result.trending.map((reel) => reel.id), ["r1", "r2"]);
  assert.deepEqual(result.topHashtags[0], { label: "anime", reels: 2, views: 100 });
  assert.deepEqual(result.topAnime.map((tag) => tag.label), ["One Piece"]);
  assert.deepEqual(result.topCharacters.map((tag) => tag.label), ["Zoro", "Luffy"]);
  assert.deepEqual(result.topAudio.map((tag) => tag.label), ["Theme"]);
  const first = result.items.find((reel) => reel.id === "r1");
  assert.equal(first.publishedAtMs, 1000);
  assert.deepEqual(first.hashtags, ["anime"]);
});

test("creator analytics bounds the scan and reports truncation", async () => {
  let requestedLimit = 0;
  const docs = Array.from({ length: 201 }, (_, index) => ({
    id: `reel-${index}`,
    data: () => ({ viewsCount: 1 }),
  }));
  const query = {
    where() { return this; },
    orderBy() { return this; },
    limit(value) { requestedLimit = value; return this; },
    async get() { return { docs }; },
  };
  const domain = createKirariDomain({
    db: { collection: () => query },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });

  const result = await domain.getCreatorAnalytics({
    auth: { uid: "alice" }, data: { limit: 3 },
  });

  assert.equal(requestedLimit, 201);
  assert.equal(result.scope.reelCount, 200);
  assert.equal(result.scope.maxReels, 200);
  assert.equal(result.scope.truncated, true);
  assert.equal(result.items.length, 200);
});

test("only the reel creator can pin or unpin a comment, and unpin is idempotent", async () => {
  const comment = {
    status: "published", authorId: "viewer", text: "hello",
    pinned: false, likesCount: 0,
  };
  const values = new Map([
    ["kirari/reel-1", { status: "published", moderationStatus: "approved", creatorId: "creator" }],
    ["kirari/reel-1/comments/c1", comment],
  ]);
  const writes = [];
  const makeRef = (path) => ({
    path,
    id: path.split("/").pop(),
    async get() {
      const value = values.get(path);
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    collection(name) {
      const collectionPath = `${path}/${name}`;
      return {
        doc: (id) => makeRef(`${collectionPath}/${id}`),
        where(field, operator, expected) {
          const filters = [[field, operator, expected]];
          const query = {
            path: collectionPath,
            isQuery: true,
            where(nextField, nextOperator, nextExpected) {
              filters.push([nextField, nextOperator, nextExpected]);
              return query;
            },
            limit() { return query; },
            async get() {
              const docs = [...values.entries()]
                .filter(([key, value]) => key.startsWith(collectionPath + "/") &&
                  filters.every(([filterField, filterOperator, filterExpected]) =>
                    filterOperator !== "==" || value?.[filterField] === filterExpected))
                .map(([key, value]) => ({
                  id: key.split("/").pop(),
                  data: () => ({ ...value }),
                }));
              return { docs };
            },
          };
          return query;
        },
      };
    },
  });
  const db = {
    collection(name) { return { doc: (id) => makeRef(`${name}/${id}`) }; },
    async runTransaction(work) {
      return work({
        async get(ref) {
          if (ref.isQuery) return ref.get();
          const value = values.get(ref.path);
          return { exists: value != null, data: () => value ? { ...value } : undefined };
        },
        update(ref, patch) {
          writes.push({ path: ref.path, patch });
          const target = values.get(ref.path);
          if (target) {
            const resolved = Object.fromEntries(Object.entries(patch).map(([key, value]) => [
              key,
              value && typeof value === "object" && "__increment" in value
                ? (Number(target[key]) || 0) + value.__increment
                : value,
            ]));
            Object.assign(target, resolved);
          }
        },
        create(ref, data) {
          writes.push({ kind: "create", path: ref.path });
          values.set(ref.path, data);
        },
        set(ref, data, options) {
          writes.push({ kind: "set", path: ref.path, data });
          values.set(ref.path, options?.merge
            ? { ...(values.get(ref.path) || {}), ...data }
            : data);
        },
        delete(ref) {
          writes.push({ kind: "delete", path: ref.path });
          values.delete(ref.path);
        },
      });
    },
  };
  const domain = createKirariDomain({
    db,
    FieldValue: {
      serverTimestamp: () => "now",
      increment: (value) => ({ __increment: value }),
    },
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const act = (uid, kind) => domain.commentAction({
    auth: { uid }, data: { reelId: "reel-1", commentId: "c1", kind },
  });

  await assert.rejects(act("viewer", "pin"), (error) => error.code === "permission-denied");
  await assert.rejects(act("viewer", "unpin"), (error) => error.code === "permission-denied");
  assert.equal(writes.length, 0, "a non-creator must not write pin state");

  await act("creator", "pin");
  assert.equal(comment.pinned, true);
  assert.equal(writes.at(-1).patch.pinnedAt, "now");

  await act("creator", "unpin");
  assert.equal(comment.pinned, false);
  assert.equal(writes.at(-1).patch.unpinnedAt, "now");

  const countAfterUnpin = writes.length;
  await act("creator", "unpin");
  assert.equal(writes.length, countAfterUnpin, "repeated unpin must not write again");

  for (let index = 0; index < 3; index++) {
    values.set(`kirari/reel-1/comments/pinned-${index}`, {
      status: "published", pinned: true, authorId: "viewer",
    });
  }
  await assert.rejects(
    act("creator", "pin"),
    (error) => error.code === "resource-exhausted",
  );
  assert.equal(comment.pinned, false, "a fourth pin must not be written");

  await act("reporter-1", "report");
  await act("reporter-2", "report");
  await act("reporter-3", "report");
  assert.equal(comment.status, "review_pending");
  const reportWrites = writes.length;
  await act("reporter-3", "report");
  assert.equal(writes.length, reportWrites, "retrying a report after moderation queueing must be idempotent");
});

test("sticker comments are stored server-side with a validated catalog key", async () => {
  const created = [];
  const values = new Map([
    ["kirari/reel-1", { status: "published", moderationStatus: "approved", creatorId: "creator" }],
  ]);
  const makeRef = (path) => ({
    path,
    id: path.split("/").pop(),
    async get() {
      const value = values.get(path);
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    collection(name) { return { doc: (id) => makeRef(`${path}/${name}/${id}`) }; },
  });
  const domain = createKirariDomain({
    db: {
      collection(name) { return { doc: (id) => makeRef(`${name}/${id}`) }; },
      async runTransaction(work) {
        return work({
          async get(ref) {
            const value = values.get(ref.path);
            return { exists: value != null, data: () => value ? { ...value } : undefined };
          },
          create(ref, data) { created.push({ path: ref.path, data }); },
          update() {},
          set() {},
        });
      },
    },
    FieldValue: {
      serverTimestamp: () => "now",
      increment: (value) => value,
    },
    HttpsError: TestHttpsError,
    bucket: {},
  });
  await assert.rejects(
    domain.addComment({
      auth: { uid: "viewer" },
      data: {
        reelId: "reel-1",
        stickerKey: "user/not-approved",
        idempotencyKey: "invalid-sticker-key-001",
      },
    }),
    (error) => error.code === "invalid-argument",
  );
  await domain.addComment({
    auth: { uid: "viewer" },
    data: {
      reelId: "reel-1",
      stickerKey: "reactions/heart",
      idempotencyKey: "sticker-comment-001",
    },
  });
  const comment = created.find((entry) => entry.path.startsWith("kirari/reel-1/comments/"));
  assert.ok(comment, "a sticker comment must be created");
  assert.equal(comment.data.stickerKey, "reactions/heart");
  assert.equal(comment.data.commentType, "sticker");
  assert.equal(comment.data.text, "");
});

test("getComments projects pinned comments first without duplicating them in later pages", async () => {
  const docs = [
    {
      id: "new",
      data: () => ({ status: "published", authorId: "viewer", text: "new", createdAt: { toMillis: () => 200 } }),
    },
    {
      id: "old-pinned",
      data: () => ({
        status: "published", authorId: "viewer", text: "pinned",
        createdAt: { toMillis: () => 100 }, pinned: true, pinnedAt: { toMillis: () => 10 },
      }),
    },
    {
      id: "middle",
      data: () => ({ status: "published", authorId: "viewer", text: "middle", createdAt: { toMillis: () => 150 } }),
    },
  ].map((doc) => ({
    ...doc,
    ref: {
      collection: () => ({ doc: () => ({ get: async () => ({ exists: false }) }) }),
    },
  }));
  let pinnedQueries = 0;
  const makeCommentsQuery = () => {
    const filters = [];
    let cursorAt = null;
    return {
      where(...args) { filters.push(args); return this; },
      orderBy(...args) { filters.push(args); return this; },
      limit() { return this; },
      startAfter(snapshot) {
        cursorAt = snapshot.data()?.createdAt?.toMillis?.() ?? 0;
        return this;
      },
      doc: (id) => ({
        get: async () => {
          const found = docs.find((doc) => doc.id === id);
          return { exists: Boolean(found), data: () => found ? found.data() : undefined };
        },
      }),
      async get() {
        const wantsPinned = filters.some(([field, , value]) => field === "pinned" && value === true);
        if (wantsPinned) pinnedQueries++;
        const chronological = cursorAt === null
          ? docs
          : docs.filter((doc) => (doc.data().createdAt?.toMillis?.() || 0) < cursorAt);
        return { docs: wantsPinned ? docs.filter((doc) => doc.data().pinned === true) : chronological };
      },
    };
  };
  const makeRef = (path) => ({
    path,
    id: path.split("/").pop(),
    async get() {
      if (path === "kirari/reel-1") {
        return {
          exists: true,
          data: () => ({ status: "published", moderationStatus: "approved", creatorId: "creator" }),
        };
      }
      return { exists: false, data: () => ({}) };
    },
    collection(name) {
      if (name === "comments") return makeCommentsQuery();
      return { doc: (id) => makeRef(`${path}/${name}/${id}`) };
    },
  });
  const domain = createKirariDomain({
    db: { collection: (name) => ({ doc: (id) => makeRef(`${name}/${id}`) }) },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });

  const first = await domain.getComments({ auth: { uid: "viewer" }, data: { reelId: "reel-1" } });
  assert.equal(pinnedQueries, 1);
  assert.deepEqual(first.items.map((item) => item.id), ["old-pinned", "new", "middle"]);
  assert.equal(first.items[0].pinned, true);
  assert.equal(first.nextCursor, "middle", "the cursor must remain the last chronological item");

  const second = await domain.getComments({
    auth: { uid: "viewer" }, data: { reelId: "reel-1", before: "middle" },
  });
  assert.equal(pinnedQueries, 2, "later pages still exclude the pinned set from the chronological stream");
  assert.ok(!second.items.some((item) => item.id === "old-pinned"));
});


test("owners can read an appealable reel while guests and other users get not-found", async () => {
  const reel = {
    status: "published",
    moderationStatus: "restricted",
    moderationReason: "rights review",
    creatorId: "owner",
    renditions: { "540": { path: "kirari/owner/reel/540.mp4" } },
  };
  const domain = createKirariDomain({
    db: {
      collection(name) {
        return {
          doc: (id) => ({
            async get() {
              if (name === "kirari" && id === "reel-1") {
                return { exists: true, id, data: () => ({ ...reel }) };
              }
              return { exists: false, data: () => ({}) };
            },
          }),
        };
      },
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const owner = await domain.getReel({ auth: { uid: "owner" }, data: { reelId: "reel-1" } });
  assert.equal(owner.state, "restricted");
  assert.equal(owner.moderationStatus, "restricted");
  assert.equal(owner.moderationReason, "rights review");
  assert.equal(owner.appealEligible, true);
  for (const auth of [undefined, { uid: "stranger" }]) {
    await assert.rejects(
      domain.getReel({ auth, data: { reelId: "reel-1" } }),
      (error) => error.code === "not-found",
    );
  }
});

test("concurrent Kirari processing retries claim the failed reel only once", async () => {
  const reel = {
    creatorId: "alice", status: "failed",
    originalStoragePath: "kirari/alice/reel-retry/source.mp4",
    storagePath: "kirari/alice/reel-retry/source.mp4",
  };
  const ref = {
    get: async () => ({ exists: true, data: () => ({ ...reel }) }),
  };
  let transactionQueue = Promise.resolve();
  let processingClaims = 0;
  const db = {
    collection: (name) => ({
      doc: () => name === "kirari" ? ref : {},
    }),
    runTransaction: async (work) => {
      let release;
      const previous = transactionQueue;
      transactionQueue = new Promise((resolve) => { release = resolve; });
      await previous;
      try {
        return await work({
          get: async () => ({ exists: true, data: () => ({ ...reel }) }),
          update: (_target, patch) => {
            if (patch.status === "processing") processingClaims += 1;
            Object.assign(reel, patch);
          },
        });
      } finally {
        release();
      }
    },
  };
  const domain = createKirariDomain({
    db,
    FieldValue: {
      serverTimestamp: () => new Date(),
      delete: () => ({ __fieldValue: "delete" }),
    },
    HttpsError: TestHttpsError,
    bucket: {
      file: () => ({
        exists: async () => [true],
        getMetadata: async () => [{ size: 4096, contentType: "video/mp4" }],
      }),
    },
  });
  const request = { auth: { uid: "alice" }, data: { reelId: "reel-retry" } };
  const results = await Promise.all([
    domain.retryProcessing(request),
    domain.retryProcessing(request),
  ]);
  assert.deepEqual(results.map((item) => item.status), ["processing", "processing"]);
  assert.equal(processingClaims, 1, "only one retry may claim the processing transition");
  assert.equal(reel.status, "processing");
});

test("free-plan source fallback publishes an unedited R2 source without waiting for FFmpeg", async () => {
  const sourcePath = "kirari/alice/reel-1/source.mp4";
  const coverPath = "kirari/alice/reel-1/cover-source.jpg";
  const reel = {
    creatorId: "alice",
    status: "uploading",
    originalStoragePath: sourcePath,
    storagePath: sourcePath,
    durationSeconds: 12,
    caption: "My new anime edit",
    hashtags: ["anime"],
    editSettings: {
      trimStartSeconds: 0,
      trimEndSeconds: 12,
      speed: 1,
      filter: "none",
      overlayText: "",
      originalAudioVolume: 1,
    },
  };
  const updates = [];
  const queued = [];
  const reelRef = {
    get: async () => ({ exists: true, data: () => reel }),
    update: async (patch) => {
      updates.push(patch);
      Object.assign(reel, patch);
    },
  };
  const db = {
    collection: (name) => ({
      doc: (id) => name === "kirari"
        ? reelRef
        : { set: async (data) => queued.push({ id, data }) },
    }),
    runTransaction: async (work) => work({
      get: async () => ({ exists: true, data: () => reel }),
      update: (_ref, patch) => {
        updates.push(patch);
        Object.assign(reel, patch);
      },
    }),
  };
  const bucket = {
    file: (key) => ({
      exists: async () => [key === sourcePath || key === coverPath],
      getMetadata: async () => [{ size: 4096, contentType: "video/mp4" }],
    }),
  };
  const domain = createKirariDomain({
    db,
    FieldValue: {
      serverTimestamp: () => new Date(),
      delete: () => ({ __fieldValue: "delete" }),
    },
    HttpsError: TestHttpsError,
    bucket,
    sourceFallback: true,
  });

  const result = await domain.finalizeUpload({
    auth: { uid: "alice" },
    data: { reelId: "reel-1" },
  });

  assert.equal(result.status, "published");
  assert.equal(result.moderationStatus, "approved");
  assert.equal(result.processingMode, "source-fallback");
  assert.equal(reel.status, "published");
  assert.equal(reel.mediaBackend, "r2");
  assert.equal(reel.renditions["540"].path, sourcePath);
  assert.equal(reel.renditions["540"].sourceFallback, true);
  assert.equal(reel.coverPath, coverPath);
  assert.equal(reel.durationSeconds, 12);
  assert.equal(queued.length, 0);
  assert.deepEqual(updates.map((patch) => patch.status), ["processing", "preparing", "published"]);
});

test("free-plan source fallback refuses edits that require FFmpeg", async () => {
  const reel = {
    creatorId: "alice",
    status: "uploading",
    originalStoragePath: "kirari/alice/reel-2/source.mp4",
    storagePath: "kirari/alice/reel-2/source.mp4",
    durationSeconds: 12,
    caption: "A clean caption",
    hashtags: [],
    editSettings: {
      trimStartSeconds: 0,
      trimEndSeconds: 12,
      speed: 1.5,
      filter: "none",
      overlayText: "",
      originalAudioVolume: 1,
    },
  };
  const db = {
    collection: (name) => ({
      doc: () => ({
        get: async () => ({ exists: true, data: () => reel }),
        update: async () => {},
        set: async () => {},
      }),
    }),
  };
  const bucket = {
    file: (key) => ({
      exists: async () => [key.endsWith("/source.mp4")],
      getMetadata: async () => [{ size: 4096, contentType: "video/mp4" }],
    }),
  };
  const domain = createKirariDomain({
    db,
    FieldValue: {
      serverTimestamp: () => new Date(),
      delete: () => ({ __fieldValue: "delete" }),
    },
    HttpsError: TestHttpsError,
    bucket,
    sourceFallback: true,
  });

  await assert.rejects(
    domain.finalizeUpload({ auth: { uid: "alice" }, data: { reelId: "reel-2" } }),
    (error) => error.code === "failed-precondition" &&
      /original videos only/i.test(error.message),
  );
});

test("anime and character context rails return only approved published Kirari reels", async () => {
  const queryCalls = [];
  const rows = [
    { id: "reel-1", data: () => ({ creatorId: "creator-1", status: "published", moderationStatus: "approved", caption: "A tagged reel" }) },
    { id: "reel-blocked", data: () => ({ creatorId: "blocked-creator", status: "published", moderationStatus: "approved" }) },
    { id: "reel-muted", data: () => ({ creatorId: "muted-creator", status: "published", moderationStatus: "approved" }) },
  ];
  const reelCollection = {
    where(field, operator, value) {
      queryCalls.push([field, operator, value]);
      return reelCollection;
    },
    orderBy() { return reelCollection; },
    limit() { return reelCollection; },
    get: async () => ({ docs: rows }),
    doc: () => ({ collection: () => ({ doc: () => ({ get: async () => ({ exists: false }) }) }) }),
  };
  const blockedDoc = {
    data: () => ({ status: "blocked", userA: "viewer", userB: "blocked-creator", userIds: ["viewer", "blocked-creator"] }),
  };
  const friendshipQuery = {
    where(field) {
      return { get: async () => ({ docs: field === "userA" ? [blockedDoc] : [] }) };
    },
  };
  const db = {
    collection(name) {
      if (name === "kirari") return reelCollection;
      if (name === "friendships") return friendshipQuery;
      if (name === "users") {
        return { doc: () => ({ collection: () => ({ get: async () => ({ docs: [{ id: "muted-creator" }] }) }) }) };
      }
      if (name === "public_profiles") {
        return {
          doc: () => ({
            get: async () => ({
              exists: true,
              data: () => ({ username: "creator" }),
            }),
          }),
        };
      }
      throw new Error("unexpected guest collection " + name);
    },
  };
  const domain = createKirariDomain({
    db,
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });

  const anime = await domain.getReelsByEntity({
    auth: { uid: "viewer" },
    data: { entityType: "anime", entityId: "jikan:21", limit: 8 },
  });
  assert.equal(anime.items.length, 1);
  assert.equal(anime.items[0].id, "reel-1");
  assert.equal(anime.items[0].creatorUsername, "creator");
  assert.ok(queryCalls.some(([field, op, value]) =>
    field === "animeIds" && op === "array-contains" && value === "jikan:21"));
  assert.ok(queryCalls.some(([field, op, value]) =>
    field === "status" && op === "==" && value === "published"));
  assert.ok(queryCalls.some(([field, op, value]) =>
    field === "moderationStatus" && op === "==" && value === "approved"));

  queryCalls.length = 0;
  const guestAnime = await domain.getReelsByEntity({
    data: { entityType: "anime", entityId: "jikan:21", limit: 8 },
  });
  // Guests have no viewer-specific block/mute graph; only public publication
  // and moderation state can be applied without an authenticated identity.
  assert.equal(guestAnime.items.length, 3);

  queryCalls.length = 0;
  const character = await domain.getReelsByEntity({
    auth: { uid: "viewer" },
    data: { entityType: "character", entityId: "anilist:22", limit: 8 },
  });
  assert.equal(character.items.length, 1);
  assert.ok(queryCalls.some(([field, op, value]) =>
    field === "characterIds" && op === "array-contains" && value === "anilist:22"));

  await assert.rejects(
    domain.getReelsByEntity({ auth: { uid: "viewer" }, data: { entityType: "profile", entityId: "creator" } }),
    (error) => error.code === "invalid-argument",
  );
  await assert.rejects(
    domain.getReelsByEntity({ auth: { uid: "viewer" }, data: { entityType: "anime", entityId: "bad id" } }),
    (error) => error.code === "invalid-argument",
  );
});

test("guest audio catalog reads do not require a Firebase identity", async () => {
  const query = {
    where: () => query,
    orderBy: () => query,
    limit: () => query,
    get: async () => ({ docs: [] }),
  };
  const domain = createKirariDomain({
    db: {
      collection(name) {
        if (name === "kirariAudio") return query;
        throw new Error("guest read touched a private collection: " + name);
      },
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const result = await domain.getAudioLibrary({ data: { limit: 5 } });
  assert.deepEqual(result, { items: [], hasMore: false, nextCursor: null });
});

test("guest For You feed reads only the public reel stream", async () => {
  const reelQuery = {
    where: () => reelQuery,
    orderBy: () => reelQuery,
    startAfter: () => reelQuery,
    limit: () => reelQuery,
    get: async () => ({ docs: [] }),
  };
  const domain = createKirariDomain({
    db: {
      collection(name) {
        if (name === "kirari") return reelQuery;
        throw new Error("guest feed touched a private collection: " + name);
      },
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const page = await domain.getFeed({ data: { type: "forYou" } });
  assert.deepEqual(page, { items: [], hasMore: false, nextCursor: null });
});

test("For You keeps a bounded top-signal interest profile without failing at 500 interests", async () => {
  const interestDocs = Array.from({ length: 500 }, (_, index) => ({
    id: "hashtag:tag-" + index,
    data: () => ({ score: 2, signalCount: 5 }),
  }));
  const emptyQuery = {
    where() { return this; },
    orderBy() { return this; },
    limit() { return this; },
    async get() { return { docs: [] }; },
  };
  const interestsQuery = {
    orderBy() { return this; },
    limit() { return this; },
    async get() { return { docs: interestDocs }; },
  };
  const db = {
    collection(name) {
      if (name === "users") return {
        doc() {
          return {
            async get() { return { data: () => ({}) }; },
            collection(sub) {
              return sub === "kirariInterests" ? interestsQuery : emptyQuery;
            },
          };
        },
      };
      if (name === "friendships" || name === "respects") return {
        where() { return emptyQuery; },
      };
      if (name === "kirari") return emptyQuery;
      throw new Error("unexpected collection " + name);
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  const result = await domain.getFeed({
    auth: { uid: "viewer" }, data: { type: "forYou", limit: 8 },
  });
  assert.deepEqual(result, { items: [], hasMore: false, nextCursor: null });
});

test("Trending uses real rolling 1-hour and 24-hour velocity buckets", () => {
  const now = Date.now();
  const bucket = 15 * 60 * 1000;
  const base = {
    qualifiedViewsCount: 20,
    completionCount: 15,
    negativeFeedbackCount: 0,
  };
  const recent = trendingScore({
    ...base,
    velocityBuckets: {
      [String(Math.floor((now - 15 * 60 * 1000) / bucket) * bucket)]: 40,
      [String(Math.floor((now - 2 * 60 * 60 * 1000) / bucket) * bucket)]: 80,
      [String(Math.floor((now - 25 * 60 * 60 * 1000) / bucket) * bucket)]: 5000,
    },
  }, now);
  const stale = trendingScore({
    ...base,
    velocityBuckets: {
      [String(Math.floor((now - 25 * 60 * 60 * 1000) / bucket) * bucket)]: 5000,
    },
  }, now);
  const reported = trendingScore({
    ...base,
    negativeFeedbackCount: 60,
    velocityBuckets: {
      [String(Math.floor((now - 15 * 60 * 1000) / bucket) * bucket)]: 40,
      [String(Math.floor((now - 2 * 60 * 60 * 1000) / bucket) * bucket)]: 80,
    },
  }, now);
  assert.ok(recent > stale, "activity older than 24 hours must not contribute");
  assert.ok(recent > reported, "negative feedback should reduce Trending rank");
  assert.ok(recent > 0 && stale === 0);
});

test("rolling velocity updates prune expired buckets and maintain both windows", () => {
  const now = Date.now();
  const bucket = 15 * 60 * 1000;
  const old = String(Math.floor((now - 26 * 60 * 60 * 1000) / bucket) * bucket);
  const recent = String(Math.floor((now - 30 * 60 * 1000) / bucket) * bucket);
  const next = velocityWindowPatch({
    velocityBuckets: { [old]: 99, [recent]: 4 },
    qualifiedViewsCount: 20,
    completionCount: 15,
  }, 2, now);
  assert.equal(Object.prototype.hasOwnProperty.call(next.velocityBuckets, old), false);
  assert.equal(next.velocity1hScore, 6);
  assert.equal(next.velocity24hScore, 6);
  assert.equal(next.velocityScore, 11.025);
});

test("weighted recommendation interests respond to Anime, Character, Audio and category signals", () => {
  const item = {
    creatorId: "creator-a",
    animeIds: ["anime-1"],
    characterIds: ["character-1"],
    audioId: "audio-1",
    contentCategory: "amv",
    hashtags: ["one_piece"],
    createdAt: { toMillis: () => Date.now() },
  };
  const learned = rankKirari(item, {
    interests: [],
    interestWeights: {
      "anime:anime-1": 5,
      "character:character-1": 3,
      "audio:audio-1": 2,
      "category:amv": 1,
      "hashtag:one_piece": 4,
    },
  });
  const unrelated = rankKirari(item, {
    interests: [],
    interestWeights: { "anime:bleach": 5 },
  });
  const disliked = rankKirari(item, {
    interests: [],
    interestWeights: { "anime:anime-1": 5 },
    negativeInterestWeights: { "anime:anime-1": 5 },
  });
  assert.ok(learned > unrelated);
  assert.ok(learned > disliked, "early skips and negative feedback must reduce matching interests");
});

test("For You diversity caps character, audio and hashtag runs as well as creator and anime", () => {
  const favourites = Array.from({ length: 12 }, (_, index) => ({
    id: "f" + index,
    creatorId: "same-creator",
    animeId: "same-anime",
    characterIds: ["same-character"],
    audioId: "same-audio",
    hashtags: ["same-tag"],
    _rank: 100 - index,
    _relevant: true,
  }));
  const explorers = Array.from({ length: 4 }, (_, index) => ({
    id: "e" + index,
    creatorId: "explorer-" + index,
    animeId: "new-anime-" + index,
    characterIds: ["new-character-" + index],
    audioId: "new-audio-" + index,
    hashtags: ["new-tag-" + index],
    _rank: 50 - index,
    _relevant: false,
  }));
  const page = diversifyKirari([...favourites, ...explorers], 8, 0.2);
  assert.equal(page.length, 6, "a narrow pool should shrink rather than break a diversity cap");
  assert.ok(page.filter((item) => item._relevant === false).length >= 2);
  assert.ok(page.filter((item) => item.creatorId === "same-creator").length <= 2);
  assert.ok(page.filter((item) => item.animeId === "same-anime").length <= 2);
  assert.ok(page.filter((item) => (item.characterIds || []).includes("same-character")).length <= 3);
  assert.ok(page.filter((item) => item.audioId === "same-audio").length <= 2);
  assert.ok(page.filter((item) => (item.hashtags || []).includes("same-tag")).length <= 3);
});

test("For You diversity caps every Anime, Character and Hashtag tag, not only the first", () => {
  const candidates = Array.from({ length: 6 }, (_, index) => ({
    id: "multi-" + index,
    creatorId: "creator-" + index,
    animeIds: ["shared-anime", "anime-" + index],
    characterIds: ["shared-character", "character-" + index],
    hashtags: ["shared-tag", "tag-" + index],
    audioId: "audio-" + index,
    _rank: 100 - index,
    _relevant: true,
  }));
  const page = diversifyKirari(candidates, 6, 0.2);
  assert.ok(page.length <= 2, "the shared Anime cap applies even when it is not the first animeId");
  assert.ok(page.every((item) => item.characterIds.includes("shared-character")));
  assert.ok(page.every((item) => item.hashtags.includes("shared-tag")));
});

test("canonical Kirari state projects the locked state names", () => {
  assert.equal(kirariState({ status: "published", moderationStatus: "approved" }), "published");
  assert.equal(kirariState({ status: "published", moderationStatus: "review_pending" }), "moderation_pending");
  assert.equal(kirariState({ status: "published", moderationStatus: "restricted" }), "restricted");
  assert.equal(kirariState({ status: "published", moderationStatus: "removed" }), "removed");
  assert.equal(kirariState({ status: "preparing", moderationStatus: "pending" }), "moderation_pending");
  assert.equal(kirariState({ status: "archived" }), "archived");
});

test("hashtag context derives related tags and catalog aggregates from approved reels only", () => {
  const context = hashtagContextFromReels([
    {
      hashtags: ["one_piece", "luffy"],
      animeMetadata: [{ id: "jikan:21", title: "One Piece" }],
      characterMetadata: [{ id: "anilist:1", name: "Luffy" }],
    },
    {
      hashtags: ["one_piece", "luffy", "zoro"],
      animeMetadata: [{ id: "jikan:21", title: "One Piece" }],
      characterMetadata: [{ id: "anilist:2", name: "Zoro" }],
    },
  ], "one_piece", 2);
  assert.equal(context.reelCount, 2);
  assert.equal(context.complete, true);
  assert.deepEqual(context.relatedHashtags[0], { id: "luffy", label: "luffy", count: 2 });
  assert.deepEqual(context.anime[0], { id: "jikan:21", label: "One Piece", count: 2 });
  assert.equal(context.characters.length, 2);
  const bounded = hashtagContextFromReels([{ hashtags: ["one_piece"] }], "one_piece", 101);
  assert.equal(bounded.complete, false, "a truncated scan must not claim complete aggregates");
});

test("creator appeals are idempotent, owner-only and moderator-resolved", async () => {
  const values = new Map([
    ["kirari/reel-1", {
      creatorId: "alice", status: "published", moderationStatus: "review_pending",
    }],
  ]);
  const makeRef = (path) => ({
    path,
    id: path.split("/").pop(),
    async get() {
      const value = values.get(path);
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    async set(data, options) {
      const merged = options?.merge ? { ...(values.get(path) || {}), ...data } : { ...data };
      values.set(path, merged);
    },
    async update(patch) {
      values.set(path, { ...(values.get(path) || {}), ...patch });
    },
  });
  const db = {
    collection: (name) => ({ doc: (id) => makeRef(`${name}/${id}`) }),
    runTransaction: async (work) => work({
      get: (ref) => ref.get(),
      set: (ref, data, options) => ref.set(data, options),
      update: (ref, patch) => ref.update(patch),
    }),
  };
  const domain = createKirariDomain({
    db,
    FieldValue: { serverTimestamp: () => "now", delete: () => "__delete__" },
    HttpsError: TestHttpsError,
    bucket: {},
  });

  await assert.rejects(
    domain.submitKirariAppeal({ auth: { uid: "bob" }, data: { reelId: "reel-1", reason: "please" } }),
    (error) => error.code === "not-found",
  );
  const first = await domain.submitKirariAppeal({
    auth: { uid: "alice" }, data: { reelId: "reel-1", reason: "please review" },
  });
  assert.equal(first.status, "pending");
  assert.equal(first.reused, false);
  const second = await domain.submitKirariAppeal({
    auth: { uid: "alice" }, data: { reelId: "reel-1", reason: "again" },
  });
  assert.equal(second.reused, true, "repeated appeals must not create a second case");

  const status = await domain.getKirariAppealStatus({
    auth: { uid: "alice" }, data: { reelId: "reel-1" },
  });
  assert.equal(status.status, "pending");
  await assert.rejects(
    domain.resolveKirariAppeal({
      auth: { uid: "alice" }, data: { appealId: first.appealId, decision: "approved" },
    }),
    (error) => error.code === "permission-denied",
  );
  const resolved = await domain.resolveKirariAppeal({
    auth: { uid: "mod", token: { admin: true } },
    data: { appealId: first.appealId, decision: "approved", note: "caption was misflagged" },
  });
  assert.equal(resolved.status, "approved");
  assert.equal(values.get("kirari/reel-1").moderationStatus, "approved");
  assert.equal(values.get("kirari/reel-1").moderationResolutionSource, "appeal");
  assert.equal(values.get("kirariAppeals/reel-1_alice").reviewNote, "caption was misflagged");
});

test("a pending Kirari appeal cannot restore a permanently deleted reel", async () => {
  const values = new Map([
    ["kirari/reel-deleted", {
      creatorId: "alice", status: "deleted", moderationStatus: "removed",
    }],
    ["kirariAppeals/reel-deleted_alice", {
      reelId: "reel-deleted", uid: "alice", status: "pending",
    }],
  ]);
  const makeRef = (path) => ({
    path,
    async get() {
      const value = values.get(path);
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    async update(patch) {
      values.set(path, { ...(values.get(path) || {}), ...patch });
    },
    async set(data, options) {
      values.set(path, options?.merge
        ? { ...(values.get(path) || {}), ...data } : { ...data });
    },
  });
  const db = {
    collection: (name) => ({ doc: (id) => makeRef(`${name}/${id}`) }),
    runTransaction: async (work) => work({
      get: (ref) => ref.get(),
      update: (ref, patch) => ref.update(patch),
      set: (ref, data, options) => ref.set(data, options),
    }),
  };
  const domain = createKirariDomain({
    db,
    FieldValue: { serverTimestamp: () => "now", delete: () => "__delete__" },
    HttpsError: TestHttpsError,
    bucket: {},
  });
  await assert.rejects(
    domain.resolveKirariAppeal({
      auth: { uid: "moderator", token: { moderator: true } },
      data: { appealId: "reel-deleted_alice", decision: "approved" },
    }),
    (error) => error.code === "failed-precondition",
  );
  assert.equal(values.get("kirariAppeals/reel-deleted_alice").status, "pending");
  assert.equal(values.get("kirari/reel-deleted").status, "deleted");
});

test("Kirari upload enforces one active upload per creator transactionally", async () => {
  const records = {
    "kirariUploadLocks/creator": {
      reelId: "existing-reel",
      expiresAt: { toMillis: () => Date.now() + 60_000 },
    },
    "kirariUploadQuotas/creator_2027-01-01": { count: 0 },
  };
  let writes = 0;
  const db = {
    collection: (name) => ({ doc: (id) => ({ path: name + "/" + id, id }) }),
    runTransaction: async (work) => work({
      get: async (ref) => ({
        exists: records[ref.path] != null,
        data: () => records[ref.path] || {},
      }),
      create: () => { writes++; },
      set: () => { writes++; },
    }),
  };
  const domain = createKirariDomain({
    db, FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError, bucket: {},
  });
  await assert.rejects(domain.startUpload({
    auth: { uid: "creator" },
    data: { caption: "", hashtags: [], idempotencyKey: "active-lock-test-1" },
  }), (error) => error.code === "resource-exhausted");
  assert.equal(writes, 0);
});

test("Kirari upload enforces the ten-per-UTC-day quota transactionally", async () => {
  const today = new Date().toISOString().slice(0, 10);
  const records = {
    ["kirariUploadQuotas/creator_" + today]: { count: 10 },
  };
  let writes = 0;
  const db = {
    collection: (name) => ({ doc: (id) => ({ path: name + "/" + id, id }) }),
    runTransaction: async (work) => work({
      get: async (ref) => ({
        exists: records[ref.path] != null,
        data: () => records[ref.path] || {},
      }),
      create: () => { writes++; },
      set: () => { writes++; },
    }),
  };
  const domain = createKirariDomain({
    db, FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError, bucket: {},
  });
  await assert.rejects(domain.startUpload({
    auth: { uid: "creator" },
    data: { caption: "", hashtags: [], idempotencyKey: "daily-quota-test-1" },
  }), (error) => error.code === "resource-exhausted");
  assert.equal(writes, 0);
});

test("scheduled Trending refresh prunes expired buckets and updates indexed velocity scores", async () => {
  const now = Date.now();
  const bucket = 15 * 60 * 1000;
  const staleKey = String(Math.floor((now - 26 * 60 * 60 * 1000) / bucket) * bucket);
  const activeKey = String(Math.floor((now - 15 * 60 * 1000) / bucket) * bucket);
  const rows = [
    {
      id: "stale",
      ref: { id: "stale" },
      data: () => ({ velocityScore: 99, velocityBuckets: { [staleKey]: 99 } }),
    },
    {
      id: "active",
      ref: { id: "active" },
      data: () => ({ velocityScore: 4, velocityBuckets: { [activeKey]: 4 } }),
    },
  ];
  const updates = [];
  const query = {
    where() { return this; },
    orderBy() { return this; },
    startAfter() { return this; },
    limit() { return this; },
    async get() { return { docs: rows }; },
  };
  let refreshState = null;
  const db = {
    collection(name) {
      if (name === "kirari") return {
        ...query,
        doc(id) {
          const row = rows.find((item) => item.id === id);
          return row
            ? { exists: true, id, data: row.data }
            : { exists: false, id };
        },
      };
      if (name === "kirariSystem") return {
        doc() {
          return {
            exists: refreshState != null,
            data: () => refreshState || {},
            async get() {
              return { exists: refreshState != null, data: () => refreshState || {} };
            },
            async set(value) { refreshState = value; },
          };
        },
      };
      throw new Error("unexpected collection " + name);
    },
    batch() {
      const pending = [];
      return {
        update(ref, value) { pending.push({ id: ref.id, value }); },
        async commit() { updates.push(...pending); },
      };
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: { serverTimestamp: () => "now" },
    HttpsError: TestHttpsError, bucket: {},
  });
  const result = await domain.refreshTrendingVelocity();
  assert.equal(result.processed, 2);
  assert.equal(result.hasMore, false);
  assert.equal(refreshState.cursorId, null);
  const stale = updates.find((item) => item.id === "stale");
  const active = updates.find((item) => item.id === "active");
  assert.equal(stale.value.velocityScore, 0);
  assert.deepEqual(stale.value.velocityBuckets, {});
  assert.ok(active.value.velocityScore > 0);
  assert.equal(active.value.velocity24hScore, 4);
});

test("recommendation profile reset deletes learned interests and seen history but preserves explicit controls", async () => {
  const stores = {
    kirariInterests: [{ id: "anime:1" }, { id: "hashtag:one_piece" }],
    kirariSeen: [{ id: "reel-1" }],
    kirariMutedCreators: [{ id: "creator-1" }],
    kirariNotInterested: [{ id: "reel-2" }],
  };
  let activeDeleted = false;
  const userRef = {
    collection(name) {
      return {
        limit() {
          return {
            async get() {
              return {
                docs: (stores[name] || []).map((item) => ({
                  id: item.id, ref: { collection: name, id: item.id },
                })),
              };
            },
          };
        },
        doc() {
          return { async delete() { activeDeleted = true; } };
        },
      };
    },
  };
  const db = {
    collection(name) {
      assert.equal(name, "users");
      return { doc(uid) { assert.equal(uid, "viewer"); return userRef; } };
    },
    batch() {
      const pending = [];
      return {
        delete(ref) { pending.push(ref); },
        async commit() {
          for (const ref of pending) {
            stores[ref.collection] = stores[ref.collection].filter((item) => item.id !== ref.id);
          }
        },
      };
    },
  };
  const domain = createKirariDomain({
    db, FieldValue: {}, HttpsError: TestHttpsError, bucket: {},
  });
  const result = await domain.resetRecommendationProfile({ auth: { uid: "viewer" }, data: {} });
  assert.deepEqual(result, { ok: true, deletedInterests: 2, deletedSeen: 1 });
  assert.deepEqual(stores.kirariInterests, []);
  assert.deepEqual(stores.kirariSeen, []);
  assert.equal(stores.kirariMutedCreators.length, 1);
  assert.equal(stores.kirariNotInterested.length, 1);
  assert.equal(activeDeleted, true);
});



test("comment creation is idempotent across retries and resolves canonical mentions", async () => {
  const values = new Map([
    ["kirari/reel-1", {
      status: "published", moderationStatus: "approved", creatorId: "creator",
      hashtags: ["anime"], contentCategory: "amv",
    }],
    ["public_profiles/mentioned-user", { username: "canonical_fan" }],
  ]);
  const created = [];
  const makeRef = (path) => ({
    path,
    id: path.split("/").pop(),
    async get() {
      const value = values.get(path);
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    collection(name) {
      return { doc: (id) => makeRef(`${path}/${name}/${id}`) };
    },
  });
  const db = {
    collection(name) { return { doc: (id) => makeRef(`${name}/${id}`) }; },
    async runTransaction(work) {
      return work({
        async get(ref) {
          const value = values.get(ref.path);
          return { exists: value != null, data: () => value ? { ...value } : undefined };
        },
        create(ref, data) {
          created.push({ path: ref.path, data });
          values.set(ref.path, data);
        },
        update(ref, patch) {
          values.set(ref.path, { ...(values.get(ref.path) || {}), ...patch });
        },
        set(ref, patch) {
          values.set(ref.path, { ...(values.get(ref.path) || {}), ...patch });
        },
        delete(ref) { values.delete(ref.path); },
      });
    },
  };
  const domain = createKirariDomain({
    db,
    FieldValue: { serverTimestamp: () => "now", increment: (value) => value },
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const request = {
    auth: { uid: "viewer" },
    data: {
      reelId: "reel-1",
      text: "Great edit!",
      mentions: ["mentioned-user"],
      idempotencyKey: "comment-retry-key-001",
    },
  };
  const first = await domain.addComment(request);
  const retry = await domain.addComment(request);
  assert.equal(first.commentId, retry.commentId);
  await assert.rejects(
    domain.addComment({
      ...request,
      data: { ...request.data, text: "A different payload" },
    }),
    (error) => error.code === "already-exists",
  );
  assert.equal(created.length, 1);
  const comment = values.get(`kirari/reel-1/comments/${first.commentId}`);
  assert.deepEqual(comment.mentions, ["mentioned-user"]);
  assert.deepEqual(comment.mentionMetadata, [
    { id: "mentioned-user", username: "canonical_fan" },
  ]);
});

test("audio detail resolves one approved reusable track and rejects hidden tracks", async () => {
  const records = new Map([
    ["kirariAudio/track-a", {
      status: "approved", allowReuse: true, title: "Track A",
      audioPath: "kirari-audio/track-a/audio.mp3",
    }],
    ["kirariAudio/track-hidden", {
      status: "review_pending", allowReuse: false, title: "Hidden",
    }],
  ]);
  const domain = createKirariDomain({
    db: {
      collection(name) {
        return {
          doc(id) {
            return {
              async get() {
                const data = records.get(name + "/" + id);
                return { id, exists: data != null, data: () => data };
              },
            };
          },
        };
      },
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const track = await domain.getAudioTrack({ data: { audioId: "track-a" } });
  assert.equal(track.id, "track-a");
  assert.equal(track.title, "Track A");
  await assert.rejects(
    domain.getAudioTrack({ data: { audioId: "track-hidden" } }),
    (error) => error.code === "not-found",
  );
});
test("audio reports are idempotent per account and suspend reuse at the review threshold", async () => {
  const values = new Map([
    ["kirariAudio/track-a", { status: "approved", allowReuse: true, reportsCount: 2 }],
  ]);
  const makeRef = (path) => ({
    path,
    async get() {
      const value = values.get(path);
      return { exists: value != null, data: () => value ? { ...value } : undefined };
    },
    collection(name) { return { doc: (id) => makeRef(`${path}/${name}/${id}`) }; },
  });
  const db = {
    collection(name) { return { doc: (id) => makeRef(`${name}/${id}`) }; },
    async runTransaction(work) {
      return work({
        async get(ref) {
          const value = values.get(ref.path);
          return { exists: value != null, data: () => value ? { ...value } : undefined };
        },
        create(ref, data) { values.set(ref.path, data); },
        update(ref, patch) {
          const current = values.get(ref.path) || {};
          const resolved = Object.fromEntries(Object.entries(patch).map(([key, value]) => [
            key,
            value && typeof value === "object" && "__increment" in value
              ? (Number(current[key]) || 0) + value.__increment
              : value,
          ]));
          values.set(ref.path, { ...current, ...resolved });
        },
        set(ref, patch) { values.set(ref.path, { ...(values.get(ref.path) || {}), ...patch }); },
      });
    },
  };
  const domain = createKirariDomain({
    db,
    FieldValue: { serverTimestamp: () => "now", increment: (value) => ({ __increment: value }) },
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const request = {
    auth: { uid: "viewer" },
    data: { audioId: "track-a", reason: "Rights unclear" },
  };
  await domain.reportAudioTrack(request);
  await domain.reportAudioTrack(request);
  const audio = values.get("kirariAudio/track-a");
  assert.equal(audio.reportsCount, 3);
  assert.equal(audio.status, "review_pending");
  assert.equal(audio.allowReuse, false);
  assert.equal(values.has("kirariAudio/track-a/reports/viewer"), true);
  const queue = values.get("kirariModerationQueue/audio_track-a");
  assert.equal(queue.contentType, "audio");
  assert.equal(queue.reason, "Rights unclear");

  await domain.reviewAudioTrack({
    auth: { uid: "admin", token: { admin: true } },
    data: { audioId: "track-a", decision: "approved" },
  });
  assert.equal(values.get("kirariAudio/track-a").status, "approved");
  assert.equal(values.get("kirariAudio/track-a").allowReuse, true);
  assert.equal(values.get("kirariModerationQueue/audio_track-a").status, "resolved");

  values.get("kirariAudio/track-a").status = "review_pending";
  await domain.reviewAudioTrack({
    auth: { uid: "admin", token: { admin: true } },
    data: { audioId: "track-a", decision: "restricted" },
  });
  const restrictedAudio = values.get("kirariAudio/track-a");
  assert.equal(restrictedAudio.status, "restricted");
  assert.equal(restrictedAudio.allowReuse, false);
  assert.equal(restrictedAudio.moderationStatus, "restricted");
});


test("audio library cursor pages approved tracks without repeating the boundary", async () => {
  const all = ["a1", "a2", "a3"].map((id, index) => ({
    id,
    data: () => ({
      title: id, status: "approved", allowReuse: true,
      publishedAt: { toMillis: () => 300 - index * 100 },
    }),
  }));
  let cursorId = null;
  const query = {
    where() { return this; },
    orderBy() { return this; },
    limit() { return this; },
    startAfter(doc) { cursorId = doc.id; return this; },
    async get() {
      const index = cursorId ? all.findIndex((doc) => doc.id === cursorId) + 1 : 0;
      return { docs: all.slice(index, index + 3) };
    },
  };
  const domain = createKirariDomain({
    db: {
      collection(name) {
        if (name !== "kirariAudio") throw new Error("unexpected collection " + name);
        return {
          ...query,
          doc(id) {
            return {
              async get() {
                const doc = all.find((item) => item.id === id);
                return { id, exists: Boolean(doc), data: () => doc?.data() };
              },
            };
          },
        };
      },
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const first = await domain.getAudioLibrary({ data: { limit: 2 } });
  assert.deepEqual(first.items.map((item) => item.id), ["a1", "a2"]);
  assert.equal(first.hasMore, true);
  assert.equal(first.nextCursor, "a2");
  cursorId = null;
  const second = await domain.getAudioLibrary({
    data: { limit: 2, before: first.nextCursor },
  });
  assert.deepEqual(second.items.map((item) => item.id), ["a3"]);
  assert.equal(second.hasMore, false);
  assert.equal(second.nextCursor, "a3");
});


test("hashtag feed cursor pages reels and returns related-tag context", async () => {
  const docs = [
    { id: "r1", data: () => ({
      status: "published", moderationStatus: "approved", creatorId: "one",
      hashtags: ["anime", "luffy"], rankingScore: 30,
      publishedAt: { toMillis: () => 300 },
    }) },
    { id: "r2", data: () => ({
      status: "published", moderationStatus: "approved", creatorId: "two",
      hashtags: ["anime", "zoro"], rankingScore: 20,
      publishedAt: { toMillis: () => 200 },
    }) },
    { id: "r3", data: () => ({
      status: "published", moderationStatus: "approved", creatorId: "three",
      hashtags: ["anime", "luffy"], rankingScore: 10,
      publishedAt: { toMillis: () => 100 },
    }) },
  ];
  let nextCursorId = null;
  const makeReelRef = (id) => ({
    id,
    async get() {
      const doc = docs.find((item) => item.id === id);
      return { id, exists: Boolean(doc), data: () => doc?.data() };
    },
    collection() { return { doc: () => ({ get: async () => ({ exists: false }) }) }; },
  });
  const makeQuery = () => {
    let cursor = null;
    let limit = 0;
    return {
      where() { return this; },
      orderBy() { return this; },
      startAfter(doc) { cursor = doc.id; return this; },
      limit(value) { limit = value; return this; },
      async get() {
        if (limit === KIRARI.hashtagContextScan) return { docs };
        const start = cursor ? docs.findIndex((item) => item.id === cursor) + 1 : 0;
        return { docs: docs.slice(start, start + limit) };
      },
    };
  };
  const domain = createKirariDomain({
    db: {
      collection(name) {
        if (name === "kirari") {
          return {
            ...makeQuery(),
            doc: (id) => makeReelRef(id),
          };
        }
        if (name === "public_profiles") {
          return { doc: () => ({ get: async () => ({ exists: false }) }) };
        }
        throw new Error("unexpected collection " + name);
      },
    },
    FieldValue: {},
    HttpsError: TestHttpsError,
    bucket: {},
  });
  const first = await domain.getHashtagFeed({ data: { hashtag: "anime", limit: 2 } });
  assert.deepEqual(first.items.map((item) => item.id), ["r1", "r2"]);
  assert.equal(first.hasMore, true);
  assert.equal(first.nextCursor, "r2");
  assert.equal(first.context.relatedHashtags[0].id, "luffy");

  const second = await domain.getHashtagFeed({
    data: { hashtag: "anime", limit: 2, before: first.nextCursor },
  });
  assert.deepEqual(second.items.map((item) => item.id), ["r3"]);
  assert.equal(second.hasMore, false);
});
