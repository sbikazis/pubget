"use strict";

const { moderateEditCopy } = require("./contentFilter");
const { createHash, randomUUID } = require("node:crypto");

const KIRARI = Object.freeze({
  schemaVersion: 1,
  minDurationSeconds: 3,
  maxDurationSeconds: 60,
  maxBytes: 500 * 1024 * 1024,
  dailyUploadLimit: 10,
  qualifiedViewSeconds: 3,
  completionPercent: 95,
  feedPageSize: 8,
  maxCaption: 2200,
  maxHashtags: 12,
  maxComment: 500,
  uploadLockMs: 2 * 60 * 60 * 1000,
  playbackSessionMs: 10 * 60 * 1000,
  maxWatchEventSeconds: 10,
  explorationRatio: 0.2,
  hashtagContextScan: 100,
  feedScanLimit: 1000,
  maxFeedScanLimit: 5000,
  seenRetentionMs: 30 * 24 * 60 * 60 * 1000,
});

const PINNED_COMMENT_LIMIT = 3;

// Only the original Pubget sticker catalog may be used as a comment. Client
// keys are untrusted input; arbitrary keys would render as broken stickers.
// Keep this list in sync with lib/features/groups/data/sticker_catalog.dart.
const KIRARI_STICKER_KEYS = new Set([
  "reactions/heart", "reactions/laugh", "reactions/wow", "reactions/sad",
  "reactions/fire", "gestures/wave", "gestures/thumbsup", "gestures/clap",
  "gestures/bow", "pubget/torii", "pubget/spark", "pubget/moon",
]);

const KIRARI_APPEALABLE_MODERATION = new Set([
  "review_pending", "removed", "restricted",
]);

// Public reads are allowed without an account. Writes, private reads and
// personalized feeds always require an authenticated viewer.
const KIRARI_PUBLIC_READS = new Set([
  "getFeed", "getHashtagFeed", "getReel", "getReelsByAudio",
  "getCreatorReels", "getReelsByEntity", "getAudioLibrary", "getAudioTrack", "getComments",
]);

const DIVERSITY_CAPS = Object.freeze({
  creator: 2, anime: 2, character: 3, audio: 2, hashtag: 3,
});

const TERMINAL = new Set(["published", "failed", "rejected", "deleted"]);
const TRANSITIONS = Object.freeze({
  uploading: new Set(["processing", "failed", "rejected", "deleted"]),
  processing: new Set(["preparing", "failed", "rejected", "deleted"]),
  preparing: new Set(["published", "failed", "rejected", "deleted"]),
  published: new Set(["rejected", "deleted"]),
  failed: new Set(["uploading", "processing", "deleted"]),
  // A moderator-approved appeal may restore a rejected publication.
  rejected: new Set(["published", "deleted"]),
  deleted: new Set(),
});

function cleanString(value, max, field) {
  if (typeof value !== "string") throw new Error(`${field} must be a string`);
  const result = value.trim();
  if (result.length > max) throw new Error(`${field} is too long`);
  return result;
}

function normalizeTags(value) {
  if (value == null) return [];
  if (!Array.isArray(value) || value.length > KIRARI.maxHashtags) {
    throw new Error("hashtags are invalid");
  }
  return [...new Set(value.map((item) =>
    cleanString(String(item).replace(/^#/, "").toLowerCase(), 40, "hashtag")
      .replace(/[^a-z0-9_\u0600-\u06ff]/g, ""),
  ).filter(Boolean))];
}

const KIRARI_CONTENT_CATEGORIES = new Set([
  "anime_edit", "amv", "cosplay", "meme", "review",
  "theory", "recommendation", "fan_art", "other",
]);

function normalizeEntityIds(value, field, maxItems) {
  if (value == null) return [];
  if (!Array.isArray(value) || value.length > maxItems) {
    throw new Error(field + " must be a bounded list.");
  }
  const result = [];
  for (const raw of value) {
    if (typeof raw !== "string") throw new Error(field + " contains an invalid ID.");
    const id = raw.trim();
    if (!/^(?:(?:jikan|anilist):)?[1-9]\d{0,12}$/.test(id)) {
      throw new Error(field + " contains an invalid catalog ID.");
    }
    if (!result.includes(id)) result.push(id);
  }
  return result;
}

function normalizeCatalogMetadata(value, ids, field, labelField) {
  if (value == null) return [];
  if (!Array.isArray(value) || value.length > ids.length) {
    throw new Error(field + " does not match the selected catalog IDs.");
  }
  const seen = new Set();
  return value.map((item) => {
    if (!item || typeof item !== "object" ||
        typeof item.id !== "string" || !ids.includes(item.id) ||
        seen.has(item.id) || typeof item[labelField] !== "string") {
      throw new Error(field + " contains invalid metadata.");
    }
    const label = item[labelField].trim();
    if (!label || label.length > 120) throw new Error(field + " contains an invalid label.");
    seen.add(item.id);
    return { id: item.id, [labelField]: label };
  });
}

function normalizeKirariStickerKey(value) {
  if (value == null) return null;
  const key = cleanString(value, 64, "stickerKey");
  if (!KIRARI_STICKER_KEYS.has(key)) {
    throw new Error("stickerKey is not a supported Pubget sticker.");
  }
  return key;
}

function normalizeMentions(value) {
  if (value == null) return [];
  if (!Array.isArray(value) || value.length > 20) {
    throw new Error("mentions must be a bounded list.");
  }
  return [...new Set(value.map((item) => {
    if (typeof item !== "string" || !/^[A-Za-z0-9_-]{1,128}$/.test(item.trim())) {
      throw new Error("mentions contains an invalid user ID.");
    }
    return item.trim();
  }))];
}

function normalizeEditSettings(value) {
  const input = value && typeof value === "object" ? value : {};
  const speed = clamp(input.speed ?? 1, 0.5, 2);
  const filter = ["none", "warm", "cool", "mono", "vivid"].includes(input.filter)
    ? input.filter : "none";
  // Prevent control characters from altering FFmpeg drawtext/filter parsing.
  const overlayText = typeof input.overlayText === "string"
    ? input.overlayText.replace(/[\u0000-\u001f\u007f]/g, " ").trim().slice(0, 80) : "";
  const trimStartSeconds = clamp(input.trimStartSeconds ?? 0, 0, 57);
  const trimEndSeconds = clamp(input.trimEndSeconds ?? 60, trimStartSeconds + 3, 60);
  const coverTimeSeconds = clamp(input.coverTimeSeconds ?? trimStartSeconds, trimStartSeconds, trimEndSeconds);
  const originalAudioVolume = clamp(input.originalAudioVolume ?? 1.0, 0, 1);
  const addedAudioVolume = clamp(input.addedAudioVolume ?? 0.85, 0, 1);
  // Normalized crop focus: 0 = left/top, 0.5 = center, 1 = right/bottom.
  const cropX = clamp(input.cropX ?? 0.5, 0, 1);
  const cropY = clamp(input.cropY ?? 0.5, 0, 1);
  const overlayStartSeconds = clamp(input.overlayStartSeconds ?? trimStartSeconds, trimStartSeconds, trimEndSeconds);
  const overlayEndSeconds = clamp(input.overlayEndSeconds ?? trimEndSeconds, overlayStartSeconds, trimEndSeconds);
  return {
    trimStartSeconds, trimEndSeconds, speed, filter, overlayText,
    coverTimeSeconds, originalAudioVolume, addedAudioVolume, cropX, cropY,
    overlayStartSeconds, overlayEndSeconds,
  };
}

function transitionStatus(current, next) {
  if (!Object.prototype.hasOwnProperty.call(TRANSITIONS, current)) return false;
  if (current === next) return true;
  return TRANSITIONS[current].has(next);
}

function clamp(value, min, max) {
  const number = Number(value);
  return Number.isFinite(number) ? Math.max(min, Math.min(max, number)) : min;
}

function rankKirari(item, profile, now = Date.now()) {
  const created = item.publishedAt && typeof item.publishedAt.toMillis === "function"
    ? item.publishedAt.toMillis()
    : (item.createdAt && typeof item.createdAt.toMillis === "function"
      ? item.createdAt.toMillis() : Number(item.createdAt) || now);
  const ageHours = Math.max(0, (now - created) / 3600000);
  const freshness = 100 * Math.pow(0.5, ageHours / 72);
  const views = Math.max(0, Number(item.qualifiedViewsCount) || 0);
  const priorViews = 5;
  const completion = clamp(
    ((Number(item.completionCount) || 0) + 0.5 * priorViews) / (views + priorViews) * 100,
    0, 100,
  );
  const engagement = clamp(
    (Number(item.likesCount) || 0) * 2 +
    (Number(item.commentsCount) || 0) * 3 +
    (Number(item.savesCount) || 0) * 4 +
    (Number(item.sharesCount) || 0) * 3,
    0, 100,
  );
  const negative = clamp((Number(item.negativeFeedbackCount) || 0) * 5, 0, 40);
  const interests = new Set(profile.interests || []);
  const weights = profile.interestWeights || {};
  const negativeWeights = profile.negativeInterestWeights || {};
  const weightedTags = [
    ...(item.hashtags || []).map((tag) => [tag, `hashtag:${tag}`]),
    ...(item.animeIds || []).map((id) => [id, `anime:${id}`]),
    ...(item.characterIds || []).map((id) => [id, `character:${id}`]),
    ...(item.animeId ? [[item.animeId, `anime:${item.animeId}`]] : []),
    ...(item.audioId ? [[item.audioId, `audio:${item.audioId}`]] : []),
    ...(item.contentCategory ? [[item.contentCategory, `category:${item.contentCategory}`]] : []),
  ];
  const relevance = weightedTags.length
    ? clamp(weightedTags.reduce((total, [legacyKey, key]) => total +
      Math.max(0,
        Math.max(
          interests.has(legacyKey) ? 2 : 0,
          clamp(Number(weights[key]) || 0, 0, 5),
          clamp(Number(weights[legacyKey]) || 0, 0, 5),
        ) - Math.max(
          clamp(Number(negativeWeights[key]) || 0, 0, 5),
          clamp(Number(negativeWeights[legacyKey]) || 0, 0, 5),
        ),
      ), 0) / weightedTags.length * 20, 0, 100)
    : 25;
  const social = new Set(profile.creatorIds || []).has(item.creatorId) ? 100 : 0;
  const creatorQuality = clamp(item.creatorQuality || 0, 0, 100);
  // Only server-maintained aggregates are consumed here. Client-provided
  // playback percentages and counters are never ranking inputs.
  const watchSeconds = Math.max(0, Number(item.totalQualifiedWatchSeconds) || 0);
  const averageWatch = views > 0 ? watchSeconds / views : 0;
  const watchQuality = clamp(
    averageWatch / Math.max(3, Number(item.durationSeconds) || 15) * 100, 0, 100,
  );
  const skips = Math.max(0, Number(item.earlySkipCount) || 0);
  const skipRate = clamp(skips / Math.max(1, views) * 100, 0, 100);
  const replays = Math.max(0, Number(item.replayCount) || 0);
  const replayRate = clamp(replays / Math.max(1, views) * 100, 0, 100);
  return clamp(
    relevance * 0.24 + freshness * 0.10 + completion * 0.14 +
    watchQuality * 0.18 + replayRate * 0.07 + engagement * 0.10 +
    social * 0.07 + creatorQuality * 0.10 -
    negative * 0.10 - skipRate * 0.12,
    0, 100,
  );
}

function diversityKeys(item) {
  const unique = (values) => [...new Set((values || [])
    .filter((value) => typeof value === "string" && value.length > 0))];
  return {
    creator: unique([item.creatorId || item.id]),
    anime: unique([item.animeId, ...(item.animeIds || [])]),
    character: unique(item.characterIds || []),
    audio: unique([item.audioId]),
    hashtag: unique(item.hashtags || []),
  };
}

function diversifyKirari(items, limit, explorationRatio = KIRARI.explorationRatio) {
  if (!(limit > 0)) return [];
  // The locked spec allows a calibrated 10-30% exploration band, not a binary
  // on/off switch. Clamp callers into that band so a single tuning value
  // cannot silently turn discovery into pure exploitation.
  const ratio = clamp(explorationRatio, 0.1, 0.3);
  const sorted = [...items].sort((a, b) =>
    (Number(b._rank) || 0) - (Number(a._rank) || 0) ||
    String(a.id).localeCompare(String(b.id)));
  const relevant = sorted.filter((item) => item._relevant === true);
  const explore = sorted.filter((item) => item._relevant !== true);
  const exploreTarget = Math.min(limit, Math.max(1, Math.round(limit * ratio)));
  const exploitTarget = limit - exploreTarget;
  const selected = [];
  const counts = new Map();
  const selectedIds = new Set();

  const canAdd = (item) => Object.entries(diversityKeys(item)).every(([dimension, values]) =>
    values.every((value) =>
      (counts.get(`${dimension}:${value}`) || 0) < DIVERSITY_CAPS[dimension]));
  const add = (item) => {
    selected.push(item);
    selectedIds.add(item.id);
    for (const [dimension, values] of Object.entries(diversityKeys(item))) {
      for (const value of values) {
        const key = `${dimension}:${value}`;
        counts.set(key, (counts.get(key) || 0) + 1);
      }
    }
  };
  const fill = (pool, target) => {
    let added = 0;
    for (const item of pool) {
      if (added >= target || selected.length >= limit) break;
      if (selectedIds.has(item.id) || !canAdd(item)) continue;
      add(item);
      added += 1;
    }
  };

  fill(relevant, exploitTarget);
  fill(explore, exploreTarget);
  // Backfill only with candidates that still respect every diversity cap.
  // Dropping a cap here is what previously allowed long runs from one anime
  // or creator when a pool was thin.
  for (const item of sorted) {
    if (selected.length >= limit) break;
    if (selectedIds.has(item.id) || !canAdd(item)) continue;
    add(item);
  }
  return selected;
}

function velocityWindowPatch(item, amount, now = Date.now()) {
  const bucketMs = 15 * 60 * 1000;
  const currentBucket = Math.floor(now / bucketMs) * bucketMs;
  const cutoff = now - 24 * 60 * 60 * 1000;
  const buckets = {};
  for (const [rawKey, rawValue] of Object.entries(item.velocityBuckets || {})) {
    const timestamp = Number(rawKey);
    if (Number.isFinite(timestamp) && timestamp >= cutoff &&
        timestamp <= currentBucket) {
      buckets[String(timestamp)] = Math.max(0, Number(rawValue) || 0);
    }
  }
  const key = String(currentBucket);
  const increment = Number(amount) || 0;
  // A scheduled cleanup passes zero to prune expired buckets. Do not create
  // a fresh zero-valued bucket during cleanup; it would keep stale records
  // looking active and make the stored bucket map grow without engagement.
  if (increment !== 0 || Object.prototype.hasOwnProperty.call(buckets, key)) {
    buckets[key] = Math.max(0, (Number(buckets[key]) || 0) + increment);
  }
  const entries = Object.entries(buckets);
  const oneHour = entries.reduce((sum, [timestamp, value]) =>
    Number(timestamp) >= now - 60 * 60 * 1000 ? sum + value : sum, 0);
  const twentyFourHours = entries.reduce((sum, [, value]) => sum + value, 0);
  const quality = trendingQuality(item);
  return {
    velocityBuckets: buckets,
    velocity1hScore: oneHour,
    velocity24hScore: twentyFourHours,
    // A recent hour is weighted more heavily, while the 24-hour window
    // prevents a single short burst from defining the whole trend.
    velocityScore: (oneHour * 2 + twentyFourHours / 24) * quality,
  };
}

function trendingQuality(item) {
  const views = Math.max(0, Number(item.qualifiedViewsCount) || 0);
  const completions = Math.max(0, Number(item.completionCount) || 0);
  const negatives = Math.max(0, Number(item.negativeFeedbackCount) || 0);
  return clamp(
    0.6 + 0.4 * (completions / Math.max(5, views)) - 0.5 * (negatives / Math.max(5, views)),
    0.2, 1,
  );
}

function trendingScore(item, now = Date.now()) {
  const buckets = item.velocityBuckets;
  if (!buckets || typeof buckets !== "object") return 0;
  const cutoff = now - 24 * 60 * 60 * 1000;
  let oneHour = 0;
  let twentyFourHours = 0;
  for (const [rawKey, rawValue] of Object.entries(buckets)) {
    const timestamp = Number(rawKey);
    if (!Number.isFinite(timestamp) || timestamp < cutoff || timestamp > now) continue;
    const value = Math.max(0, Number(rawValue) || 0);
    twentyFourHours += value;
    if (timestamp >= now - 60 * 60 * 1000) oneHour += value;
  }
  return (oneHour * 2 + twentyFourHours / 24) * trendingQuality(item);
}

// The locked state names are exposed as one canonical projection while the
// stored document keeps the orthogonal `status` and `moderationStatus`
// fields. This avoids a destructive data migration and still gives clients
// a single, honest state value.
function kirariState(reel) {
  const status = String(reel?.status || "");
  const moderation = String(reel?.moderationStatus || "");
  if (status === "deleted" || moderation === "removed") return "removed";
  if (status === "archived" || moderation === "archived") return "archived";
  if (moderation === "restricted") return "restricted";
  if (status === "published" && moderation === "approved") return "published";
  if (moderation === "review_pending" || moderation === "pending") return "moderation_pending";
  if (status === "preparing") return "ready";
  return status || "unknown";
}

// Hashtag context is derived only from approved, published reels. Counts are
// bounded so a large hashtag cannot turn a page request into an unbounded
// scan; the response never claims completeness beyond the scanned window.
function hashtagContextFromReels(items, hashtag, scanned) {
  const tags = new Map();
  const anime = new Map();
  const characters = new Map();
  const bump = (map, key, label) => {
    if (!key) return;
    const current = map.get(key) || { id: key, label, count: 0 };
    current.count += 1;
    map.set(key, current);
  };
  for (const item of items) {
    for (const tag of item.hashtags || []) {
      if (tag !== hashtag) bump(tags, tag, tag);
    }
    for (const entry of item.animeMetadata || []) {
      if (entry?.id) bump(anime, entry.id, entry.title || entry.id);
    }
    for (const entry of item.characterMetadata || []) {
      if (entry?.id) bump(characters, entry.id, entry.name || entry.id);
    }
  }
  const top = (map) => [...map.values()]
    .sort((a, b) => b.count - a.count || String(a.id).localeCompare(String(b.id)))
    .slice(0, 8);
  return {
    hashtag,
    reelCount: items.length,
    scanned,
    complete: scanned <= KIRARI.hashtagContextScan,
    relatedHashtags: top(tags),
    anime: top(anime),
    characters: top(characters),
  };
}

function shouldCountEarlySkip({
  viewerId, uid, qualified, skipCounted, creditedSeconds,
  lastHeartbeatAt, creatorId, reelStatus, now = Date.now(),
}) {
  const heartbeat = Number(lastHeartbeatAt) || 0;
  const ageMs = now - heartbeat;
  return viewerId === uid && qualified !== true && skipCounted !== true &&
    Math.max(0, Number(creditedSeconds) || 0) < KIRARI.qualifiedViewSeconds &&
    ageMs >= 500 && ageMs <= 15000 && creatorId !== uid &&
    reelStatus === "published";
}

function calculateVerifiedPlayback({
  previousCreditedSeconds, lastHeartbeatAt, now = Date.now(), durationSeconds,
}) {
  const last = Number(lastHeartbeatAt) || now;
  const elapsed = clamp((now - last) / 1000, 0, KIRARI.maxWatchEventSeconds);
  const duration = Math.max(3, Number(durationSeconds) || 60);
  const previousCredited = Math.max(0, Number(previousCreditedSeconds) || 0);
  const creditedSeconds = Math.min(previousCredited + elapsed, duration);
  return {
    creditedSeconds,
    creditedDelta: Math.max(0, creditedSeconds - previousCredited),
    verifiedPercent: creditedSeconds / duration * 100,
  };
}

function isKirariSeenActive(snapshot, now = Date.now()) {
  if (!snapshot?.exists) return false;
  const data = snapshot.data?.() || {};
  const seenAt = typeof data.seenAt?.toMillis === "function"
    ? data.seenAt.toMillis()
    : Number(data.seenAt) || 0;
  return seenAt > 0 && seenAt <= now && now - seenAt < KIRARI.seenRetentionMs;
}

function isFeedCursorAfter(score, id, afterScore, afterId) {
  if (!Number.isFinite(afterScore) || !afterId) return true;
  return score < afterScore || (score === afterScore && String(id).localeCompare(String(afterId)) > 0);
}

function createKirariDomain({
  db, FieldValue, HttpsError, bucket, processVideo, sourceFallback = false,
  catalog = null, feedScanLimit = KIRARI.feedScanLimit,
}) {
  const reels = () => db.collection("kirari");
  const fail = (code, message) => { throw new HttpsError(code, message); };
  function auth(request) {
    if (!request.auth || !request.auth.uid) fail("unauthenticated", "Sign in to continue.");
    return request.auth.uid;
  }
  function optionalAuth(request) {
    return request?.auth?.uid || null;
  }
  function isModerator(request) {
    return request?.auth?.token?.admin === true ||
      request?.auth?.token?.moderator === true;
  }
  function requireModerator(request) {
    if (!request?.auth?.uid) fail("unauthenticated", "Sign in to continue.");
    if (!isModerator(request)) fail("permission-denied", "Moderator access is required.");
    return request.auth.uid;
  }
  function velocityPatch(amount, reelData = {}) {
    return {
      ...velocityWindowPatch(reelData, amount),
      velocityUpdatedAt: FieldValue.serverTimestamp(),
    };
  }

  function recommendationSignalKeys(reel) {
    const keys = new Set();
    const add = (value) => {
      if (typeof value === "string" && value.trim()) keys.add(value.trim());
    };
    add(reel.creatorId ? `creator:${reel.creatorId}` : null);
    add(reel.contentCategory ? `category:${reel.contentCategory}` : null);
    for (const id of reel.animeIds || []) add(`anime:${id}`);
    add(reel.animeId ? `anime:${reel.animeId}` : null);
    for (const id of reel.characterIds || []) add(`character:${id}`);
    for (const tag of reel.hashtags || []) add(`hashtag:${tag}`);
    add(reel.audioId ? `audio:${reel.audioId}` : null);
    return [...keys];
  }

  function writeRecommendationSignal(tx, uid, reel, amount, signalType) {
    if (!Number.isFinite(amount) || amount === 0) return;
    const userRef = db.collection("users").doc(uid);
    for (const key of recommendationSignalKeys(reel || {})) {
      tx.set(userRef.collection("kirariInterests").doc(key), {
        score: FieldValue.increment(amount > 0 ? amount : 0),
        negativeScore: FieldValue.increment(amount < 0 ? -amount : 0),
        signalCount: FieldValue.increment(1),
        lastSignalType: signalType,
        lastSignalAt: FieldValue.serverTimestamp(),
      }, { merge: true });
    }
  }
  function inputString(value, max, field) {
    try {
      return cleanString(value, max, field);
    } catch (error) {
      fail("invalid-argument", error.message);
    }
  }
  function inputId(value, field) {
    const id = inputString(value, 128, field);
    if (!/^[A-Za-z0-9_-]+$/.test(id)) {
      fail("invalid-argument", field + " contains unsupported characters.");
    }
    return id;
  }
  function reelRef(id) { return reels().doc(inputId(id, "reelId")); }

  // Catalog identifiers are untrusted client input. Resolve them through the
  // same canonical provider/cache used by Anime Hub and roleplay; never persist
  // a client-supplied title or character name as authoritative metadata.
  async function resolveCatalogMetadata(animeIds, characterIds) {
    if ((animeIds.length || characterIds.length) && !catalog) {
      fail("failed-precondition", "The canonical Anime catalog is unavailable.");
    }
    try {
      const [anime, characters] = await Promise.all([
        Promise.all(animeIds.map((id) => catalog.getAnime(id))),
        Promise.all(characterIds.map((id) => catalog.getCharacter(id))),
      ]);
      if (anime.some((item, index) => !item || item.id !== animeIds[index] ||
          typeof item.title !== "string" || !item.title.trim())) {
        fail("invalid-argument", "One or more Anime tags do not exist in the canonical catalog.");
      }
      if (characters.some((item, index) => !item || item.id !== characterIds[index] ||
          typeof item.name !== "string" || !item.name.trim())) {
        fail("invalid-argument", "One or more Character tags do not exist in the canonical catalog.");
      }
      if (animeIds.length) {
        const selectedAnime = new Set(animeIds);
        const unrelated = characters.some((item) =>
          Array.isArray(item.animeIds) && item.animeIds.length > 0 &&
          !item.animeIds.some((animeId) => selectedAnime.has(animeId)),
        );
        if (unrelated) {
          fail("invalid-argument", "A tagged Character does not belong to any selected Anime.");
        }
      }
      return {
        animeMetadata: anime.map((item) => ({ id: item.id, title: item.title.trim().slice(0, 120) })),
        characterMetadata: characters.map((item) => ({ id: item.id, name: item.name.trim().slice(0, 120) })),
      };
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      fail("unavailable", "The canonical Anime catalog could not validate this upload. Try again.");
    }
  }

  async function assertContextOwnership(tx, uid, groupId, eventId) {
    const account = await tx.get(db.collection("users").doc(uid));
    const accountData = account.exists ? account.data() || {} : {};
    if (accountData.moderationState === "restricted") {
      const expiry = accountData.restrictedUntil;
      const expiryMs = expiry && typeof expiry.toMillis === "function"
        ? expiry.toMillis()
        : expiry instanceof Date ? expiry.getTime()
          : typeof expiry === "number" ? expiry : NaN;
      if (!Number.isFinite(expiryMs) || expiryMs > Date.now()) {
        fail("permission-denied", "This account is currently restricted.");
      }
    }

    async function assertGroupMember(id) {
      const groupRef = db.collection("groups").doc(id);
      const [group, member, ban] = await Promise.all([
        tx.get(groupRef),
        tx.get(groupRef.collection("members").doc(uid)),
        tx.get(groupRef.collection("bans").doc(uid)),
      ]);
      if (!group.exists) fail("not-found", "The selected group no longer exists.");
      if (group.data()?.deletionPending === true) {
        fail("failed-precondition", "The selected group is being deleted.");
      }
      if (ban.exists || !member.exists) {
        fail("permission-denied", "You must be an active member of the selected group.");
      }
    }

    if (groupId) await assertGroupMember(groupId);
    if (!eventId) return;

    const eventRef = db.collection("events").doc(eventId);
    const [event, participant] = await Promise.all([
      tx.get(eventRef),
      tx.get(eventRef.collection("participants").doc(uid)),
    ]);
    if (!event.exists) fail("not-found", "The selected event no longer exists.");
    const data = event.data() || {};
    if (!["ACTIVE", "active", "scheduled"].includes(String(data.status || ""))) {
      fail("failed-precondition", "Only an active event can be attached to a Kirari reel.");
    }
    if (data.creatorId !== uid && !participant.exists) {
      fail("permission-denied", "You must be an event participant or its creator.");
    }
    const eventGroupIds = data.scope === "multiGroup"
      ? (Array.isArray(data.groupIds) ? data.groupIds : [])
      : data.groupId ? [data.groupId] : [];
    if (groupId && eventGroupIds.length && !eventGroupIds.includes(groupId)) {
      fail("invalid-argument", "The selected group does not belong to this event.");
    }
    for (const id of eventGroupIds) await assertGroupMember(id);
  }

  async function attachViewerState(items, uid) {
    const creatorProfiles = new Map();
    const noAction = { exists: false };
    return Promise.all(items.map(async (item) => {
      const itemRef = reels().doc(item.id);
      const creatorId = item.creatorId;
      if (!creatorProfiles.has(creatorId)) {
        let profilePromise = Promise.resolve(null);
        if (creatorId) {
          try {
            profilePromise = db.collection("public_profiles")
              .doc(creatorId).get().catch(() => null);
          } catch (_) {
            // Lightweight test doubles may omit the projection collection.
          }
        }
        creatorProfiles.set(creatorId, profilePromise);
      }
      // Guests have no private action documents. Never fabricate a sign-in by
      // reading a uid-less action path.
      let likedPromise = Promise.resolve(noAction);
      let savedPromise = Promise.resolve(noAction);
      if (uid) {
        try {
          likedPromise = itemRef.collection("actions")
            .doc(uid + "_like").get().catch(() => noAction);
          savedPromise = itemRef.collection("actions")
            .doc(uid + "_save").get().catch(() => noAction);
        } catch (_) {
          // A lightweight adapter may omit subcollections; public content
          // still renders without viewer flags.
        }
      }
      const [liked, saved, creator] = await Promise.all([
        likedPromise,
        savedPromise,
        creatorProfiles.get(creatorId),
      ]);
      const creatorData = creator && creator.exists ? creator.data() || {} : {};
      return {
        ...item,
        state: kirariState(item),
        viewerLiked: liked.exists === true,
        viewerSaved: saved.exists === true,
        creatorUsername: creatorData.username || creatorData.displayName || "",
        creatorAvatarUrl: creatorData.avatarUrl || "",
      };
    }));
  }

  function assertTransition(from, to) {
    if (!transitionStatus(from, to)) {
      fail("failed-precondition", `Invalid Kirari state transition: ${from} → ${to}.`);
    }
  }

  async function isBlockedPair(uid, otherUid) {
    if (!uid || !otherUid || uid === otherUid) return false;
    const [userA, userB] = [uid, otherUid].sort();
    const refs = [
      db.collection("friendships").doc(userA.length + ":" + userA + userB.length + ":" + userB),
      db.collection("friendships").doc(userA + "_" + userB),
    ];
    // Fail closed: a friendship lookup failure must never silently expose
    // content from a user who may have blocked the viewer (or vice versa).
    const docs = await Promise.all(refs.map((ref) => ref.get()));
    return docs.some((doc) => doc.exists && doc.data()?.status === "blocked");
  }

  async function isBlockedPairInTransaction(tx, uid, otherUid) {
    if (!uid || !otherUid || uid === otherUid) return false;
    const [userA, userB] = [uid, otherUid].sort();
    const refs = [
      db.collection("friendships").doc(userA.length + ":" + userA + userB.length + ":" + userB),
      db.collection("friendships").doc(userA + "_" + userB),
    ];
    const docs = await Promise.all(refs.map((ref) => tx.get(ref)));
    return docs.some((doc) => doc.exists && doc.data()?.status === "blocked");
  }

  async function excludedCreatorIds(uid) {
    if (!uid) return new Set();
    // Privacy filters are security decisions, not optional personalization.
    // If any source is unavailable, reject the request rather than return an
    // unfiltered feed.
    const [blockedByA, blockedByB, blockedLegacy, muted] = await Promise.all([
      db.collection("friendships").where("userA", "==", uid).get(),
      db.collection("friendships").where("userB", "==", uid).get(),
      db.collection("friendships").where("userIds", "array-contains", uid).get(),
      db.collection("users").doc(uid).collection("kirariMutedCreators").get(),
    ]);
    const docs = [...(blockedByA.docs || []), ...(blockedByB.docs || []), ...(blockedLegacy.docs || [])];
    const blocked = docs.filter((doc) => doc.data()?.status === "blocked").flatMap((doc) => {
      const data = doc.data() || {};
      return (data.userIds || [data.userA, data.userB]).filter((id) => id && id !== uid);
    });
    return new Set([...blocked, ...(muted.docs || []).map((doc) => doc.id)]);
  }

  async function startUpload(request) {
    const uid = auth(request);
    let caption, hashtags;
    try {
      caption = cleanString(request.data?.caption || "", KIRARI.maxCaption, "caption");
      hashtags = normalizeTags(request.data?.hashtags);
    } catch (error) {
      fail("invalid-argument", error.message);
    }
    const idempotencyKey = inputString(request.data?.idempotencyKey || "", 128, "idempotencyKey");
    if (!/^[A-Za-z0-9_-]{8,128}$/.test(idempotencyKey)) {
      fail("invalid-argument", "The upload idempotency key has an invalid format.");
    }
    const editSettings = normalizeEditSettings(request.data?.editSettings);
    const requestedDuration = Number(request.data?.durationSeconds ?? request.data?.editSettings?.durationSeconds ?? 0);
    if (!Number.isFinite(requestedDuration) ||
        (requestedDuration !== 0 && (requestedDuration < KIRARI.minDurationSeconds ||
          requestedDuration > KIRARI.maxDurationSeconds))) {
      fail("invalid-argument", "Kirari videos must be between 3 and 60 seconds.");
    }
    const audioId = request.data?.audioId == null ? null : inputId(request.data.audioId, "audioId");
    const allowOriginalAudioReuse = request.data?.allowOriginalAudioReuse === true;
    let animeIds, characterIds, mentions, contentCategory, groupId, eventId;
    let animeMetadata, characterMetadata, mentionMetadata;
    try {
      animeIds = normalizeEntityIds(request.data?.animeIds, "animeIds", 5);
      characterIds = normalizeEntityIds(request.data?.characterIds, "characterIds", 20);
      mentions = normalizeMentions(request.data?.mentions);
      contentCategory = request.data?.contentCategory == null
        ? "anime_edit" : String(request.data.contentCategory);
      if (!KIRARI_CONTENT_CATEGORIES.has(contentCategory)) {
        throw new Error("contentCategory is not supported.");
      }
      groupId = request.data?.groupId == null ? null : inputId(request.data.groupId, "groupId");
      eventId = request.data?.eventId == null ? null : inputId(request.data.eventId, "eventId");
    } catch (error) {
      fail("invalid-argument", error.message);
    }
    const canonicalMetadata = await resolveCatalogMetadata(animeIds, characterIds);
    animeMetadata = canonicalMetadata.animeMetadata;
    characterMetadata = canonicalMetadata.characterMetadata;
    // Mentions are resolved from the server-owned public projection. A client
    // cannot forge a username or attach a mention to a nonexistent account.
    if (mentions.length) {
      const profiles = await Promise.all(mentions.map((id) =>
        db.collection("public_profiles").doc(id).get(),
      ));
      if (profiles.some((profile) => !profile.exists)) {
        fail("invalid-argument", "One or more mentioned accounts do not exist.");
      }
      mentionMetadata = profiles.map((profile, index) => {
        const data = profile.data() || {};
        const username = String(data.username || data.displayName || "").trim();
        if (!username) fail("failed-precondition", "A mentioned account has no public username.");
        return { id: mentions[index], username: username.slice(0, 80) };
      });
    } else {
      mentionMetadata = [];
    }
    if (audioId) {
      const audioSnap = await db.collection("kirariAudio").doc(audioId).get();
      if (!audioSnap.exists || audioSnap.data()?.status !== "approved" || audioSnap.data()?.allowReuse !== true) {
        fail("failed-precondition", "This audio track is not available for reuse.");
      }
    }
    if (!idempotencyKey) fail("invalid-argument", "An upload idempotency key is required.");
    const requestFingerprint = createHash("sha256").update(JSON.stringify({
      caption, hashtags, audioId, editSettings, allowOriginalAudioReuse,
      animeIds, characterIds, mentions, contentCategory, groupId, eventId,
      durationSeconds: requestedDuration,
    })).digest("hex");
    const day = new Date().toISOString().slice(0, 10);
    const lockRef = db.collection("kirariUploadLocks").doc(uid);
    const quotaRef = db.collection("kirariUploadQuotas").doc(`${uid}_${day}`);
    const keyRef = db.collection("kirariUploadKeys").doc(`${uid}_${idempotencyKey}`);
    const ref = reels().doc();
    const now = Date.now();
    const storagePath = `kirari/${uid}/${ref.id}/source.mp4`;
    const result = await db.runTransaction(async (tx) => {
      const [lock, quota, key] = await Promise.all([
        tx.get(lockRef), tx.get(quotaRef), tx.get(keyRef),
      ]);
      await assertContextOwnership(tx, uid, groupId, eventId);
      if (key.exists) {
        const existing = key.data();
        if (existing.requestFingerprint &&
            existing.requestFingerprint !== requestFingerprint) {
          fail("already-exists", "This idempotency key belongs to a different upload request.");
        }
        return { reelId: existing.reelId, storagePath: existing.storagePath, reused: true };
      }
      const lockData = lock.data() || {};
      const lockUntil = lockData.expiresAt?.toMillis?.() || 0;
      if (lock.exists && lockUntil > now) {
        fail("resource-exhausted", "Another Kirari upload is already active.");
      }
      const used = Number(quota.data()?.count) || 0;
      if (used >= KIRARI.dailyUploadLimit) {
        fail("resource-exhausted", "You have reached today's Kirari upload limit.");
      }
      tx.create(ref, {
        creatorId: uid, caption, hashtags, audioId, editSettings, allowOriginalAudioReuse,
        animeIds, characterIds, animeMetadata, characterMetadata,
        mentions, mentionMetadata, contentCategory, groupId, eventId,
        status: "uploading",
        idempotencyKey, quotaDay: day,
        schemaVersion: KIRARI.schemaVersion,
        storagePath, originalStoragePath: storagePath,
        createdAt: FieldValue.serverTimestamp(),
        durationSeconds: requestedDuration, sourceBytes: 0,
        moderationStatus: "pending",
        counters: {
          impressions: 0, views: 0, qualifiedViews: 0,
          completions: 0, replays: 0, likes: 0, comments: 0, saves: 0, shares: 0,
        },
        impressionsCount: 0, viewsCount: 0, qualifiedViewsCount: 0,
        completionCount: 0, replayCount: 0, likesCount: 0,
        commentsCount: 0, savesCount: 0, sharesCount: 0,
        negativeFeedbackCount: 0, earlySkipCount: 0,
        totalQualifiedWatchSeconds: 0, rankingScore: 0,
        velocityBuckets: {}, velocity1hScore: 0, velocity24hScore: 0,
        velocityScore: 0,
      });
      tx.set(lockRef, {
        reelId: ref.id, storagePath,
        expiresAt: new Date(now + KIRARI.uploadLockMs),
        createdAt: FieldValue.serverTimestamp(),
      });
      tx.set(quotaRef, {
        uid, day, count: used + 1, updatedAt: FieldValue.serverTimestamp(),
      }, { merge: true });
      tx.create(keyRef, {
        uid, reelId: ref.id, storagePath, requestFingerprint,
        createdAt: FieldValue.serverTimestamp(),
      });
      return { reelId: ref.id, storagePath, reused: false };
    });
    return result;
  }

  async function finalizeUpload(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const ref = reelRef(reelId);
    const snap = await ref.get();
    if (!snap.exists) fail("not-found", "Kirari video not found.");
    const reel = snap.data();
    if (reel.creatorId !== uid) fail("permission-denied", "You do not own this upload.");
    if (reel.status === "published" || reel.status === "processing" ||
        reel.status === "preparing") {
      return { status: reel.status, reelId };
    }
    if (reel.status !== "uploading" && reel.status !== "failed") {
      fail("failed-precondition", "This upload cannot be finalized in its current state.");
    }
    const file = bucket.file(reel.originalStoragePath || reel.storagePath);
    const [exists] = await file.exists();
    if (!exists) fail("failed-precondition", "The uploaded video is missing.");
    const [meta] = await file.getMetadata();
    const size = Number(meta.size || 0);
    const type = String(meta.contentType || "");
    if (size <= 0 || size > KIRARI.maxBytes || !type.startsWith("video/")) {
      await db.runTransaction(async (tx) => {
        const current = await tx.get(ref);
        if (!current.exists || current.data()?.creatorId !== uid) {
          fail("not-found", "Kirari upload not found.");
        }
        const currentStatus = current.data()?.status;
        if (!["uploading", "failed"].includes(currentStatus)) return;
        assertTransition(currentStatus, "failed");
        tx.update(ref, {
          status: "failed", failureReason: "invalid-source",
          failedAt: FieldValue.serverTimestamp(),
        });
      });
      fail("invalid-argument", "Choose a supported video no larger than 500 MB.");
    }

    if (sourceFallback) {
      const durationSeconds = Number(reel.durationSeconds || 0);
      if (durationSeconds < KIRARI.minDurationSeconds ||
          durationSeconds > KIRARI.maxDurationSeconds) {
        fail("failed-precondition", "Re-select the video so its duration can be verified before upload.");
      }
      const settings = reel.editSettings || {};
      const trimStart = Number(settings.trimStartSeconds) || 0;
      const trimEnd = Number(settings.trimEndSeconds) || durationSeconds;
      const speed = Number(settings.speed) || 1;
      const originalAudioVolume = Number(settings.originalAudioVolume ?? 1);
      const hasUnsupportedEdits =
        trimStart > 0.05 ||
        trimEnd < durationSeconds - 0.05 ||
        Math.abs(speed - 1) > 0.001 ||
        (settings.filter && settings.filter !== "none") ||
        Boolean(settings.overlayText) ||
        Math.abs(originalAudioVolume - 1) > 0.001 ||
        Boolean(reel.audioId) ||
        reel.allowOriginalAudioReuse === true;
      if (hasUnsupportedEdits) {
        fail(
          "failed-precondition",
          "The free upload path supports original videos only. Reset trim, speed, filters, text and added music before publishing.",
        );
      }

      const claim = await claimProcessing(reelId, uid, ["uploading", "failed"], { sourceBytes: size });
      if (!claim.claimed) return { status: claim.status, reelId };
      const coverPath = `kirari/${uid}/${reelId}/cover-source.jpg`;
      const [hasCustomCover] = await bucket.file(coverPath).exists();
      const decision = moderateEditCopy({
        caption: reel.caption,
        animeTag: (reel.hashtags || []).join(" "),
      });
      const moderationStatus = decision.flagged ? "review_pending" : "approved";
      const patch = {
        status: "published",
        mediaBackend: "r2",
        moderationStatus,
        rankingScore: 20,
        velocityScore: 0,
        velocityUpdatedAt: FieldValue.serverTimestamp(),
        durationSeconds,
        sourceBytes: size,
        renditions: {
          "540": {
            path: reel.originalStoragePath || reel.storagePath,
            sizeBytes: size,
            contentType: type,
            sourceFallback: true,
          },
        },
        publishedAt: FieldValue.serverTimestamp(),
        processedAt: FieldValue.serverTimestamp(),
        processingMode: "source-fallback",
        processingErrorCode: FieldValue.delete(),
        failureReason: FieldValue.delete(),
        processingLeaseId: FieldValue.delete(),
        processingLeaseUntil: new Date(0),
        moderationReason: decision.flagged
          ? decision.reason || "Content requires moderator review."
          : FieldValue.delete(),
        coverPath: hasCustomCover ? coverPath : FieldValue.delete(),
      };
      await setProcessingState(reelId, "preparing");
      await setProcessingState(reelId, "published", patch);
      if (decision.flagged) {
        await db.collection("kirariModerationQueue").doc("reel_" + reelId).set({
          contentType: "reel",
          reelId,
          status: "pending",
          reason: decision.reason || "The caption requires moderator review.",
          queuedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
      }
      return {
        status: "published",
        reelId,
        moderationStatus,
        processingMode: "source-fallback",
      };
    }

    const claim = await claimProcessing(reelId, uid, ["uploading", "failed"], { sourceBytes: size });
    if (!claim.claimed) return { status: claim.status, reelId };
    return { status: "processing", reelId };
  }

  async function setProcessingState(reelId, next, patch = {}) {
    const ref = reelRef(reelId);
    return db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return false;
      const current = snap.data().status;
      if (current === next) return true;
      assertTransition(current, next);
      tx.update(ref, { ...patch, status: next, updatedAt: FieldValue.serverTimestamp() });
      return true;
    });
  }

  // Claim an upload transition transactionally. Two finalize/retry requests
  // may observe the same pre-transition snapshot; only one may own the
  // transition into processing and wake the pipeline.
  async function claimProcessing(reelId, uid, allowed = ["uploading", "failed"], patch = {}) {
    const ref = reelRef(reelId);
    return db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) fail("not-found", "Kirari video not found.");
      const reel = snap.data();
      if (reel.creatorId !== uid) fail("permission-denied", "You do not own this upload.");
      await assertContextOwnership(tx, uid, null, null);
      const current = reel.status;
      if (["processing", "preparing", "published"].includes(current)) {
        return { claimed: false, status: current };
      }
      if (!allowed.includes(current)) {
        fail("failed-precondition", "This upload cannot enter processing from its current state.");
      }
      assertTransition(current, "processing");
      tx.update(ref, {
        ...patch,
        status: "processing",
        processingStartedAt: FieldValue.serverTimestamp(),
        failureReason: FieldValue.delete(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      return { claimed: true, status: "processing" };
    });
  }

  async function deleteReel(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const ref = reelRef(reelId);
    const lockRef = db.collection("kirariUploadLocks").doc(uid);
    const deletion = await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists) return { existed: false, reel: null };
      const reel = snap.data();
      if (reel.creatorId !== uid) fail("permission-denied", "Only the creator can delete this video.");
      if (reel.status === "deleted") return { existed: true, reel, changed: false };
      assertTransition(reel.status, "deleted");

      const refundQuota = ["uploading", "failed"].includes(reel.status);
      const quotaRef = refundQuota && reel.quotaDay
        ? db.collection("kirariUploadQuotas").doc(uid + "_" + reel.quotaDay) : null;
      const keyRef = refundQuota && reel.idempotencyKey
        ? db.collection("kirariUploadKeys").doc(uid + "_" + reel.idempotencyKey) : null;
      const [lock, quota, key] = await Promise.all([
        tx.get(lockRef),
        quotaRef ? tx.get(quotaRef) : Promise.resolve(null),
        keyRef ? tx.get(keyRef) : Promise.resolve(null),
      ]);

      tx.update(ref, { status: "deleted", deletedAt: FieldValue.serverTimestamp() });
      if (lock.exists && lock.data()?.reelId === reelId) tx.delete(lockRef);
      if (quotaRef && quota?.exists) {
        tx.update(quotaRef, {
          count: Math.max(0, Number(quota.data()?.count || 0) - 1),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      if (keyRef && key?.exists) tx.delete(keyRef);
      return { existed: true, reel, changed: true };
    });

    if (!deletion.existed) return { ok: true };
    const reel = deletion.reel;
    // Re-run best-effort object cleanup on repeated delete calls. The quota/key
    // refund is transactionally guarded above, while storage cleanup is safe to retry.
    const paths = [
      reel.originalStoragePath || reel.storagePath,
      `kirari/${uid}/${reelId}/cover-source.jpg`,
      reel.coverPath,
      ...Object.values(reel.renditions || {}).map((item) => item && item.path),
    ].filter((value) => typeof value === "string" && value.length > 0);
    await Promise.all(paths.map((value) =>
      bucket.file(value).delete({ ignoreNotFound: true }).catch(() => {}),
    ));
    return { ok: true };
  }

  async function retryProcessing(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const ref = reelRef(reelId);
    const snap = await ref.get();
    if (!snap.exists) fail("not-found", "Kirari video not found.");
    const reel = snap.data();
    if (reel.creatorId !== uid) fail("permission-denied", "You do not own this video.");
    if (["published", "processing", "preparing"].includes(reel.status)) {
      return { status: reel.status, reelId };
    }
    if (reel.status !== "failed") fail("failed-precondition", "Only failed videos can be retried.");
    const storagePath = reel.originalStoragePath || reel.storagePath;
    const file = bucket.file(storagePath);
    const [exists] = await file.exists();
    if (!exists) fail("failed-precondition", "The original video is missing. Upload it again.");
    const [metadata] = await file.getMetadata();
    const size = Number(metadata.size || 0);
    const type = String(metadata.contentType || "");
    if (size <= 0 || size > KIRARI.maxBytes || !type.startsWith("video/")) {
      fail("failed-precondition", "The original video is no longer a valid Kirari source.");
    }
    const claim = await claimProcessing(reelId, uid, ["failed"], { sourceBytes: size });
    // The Firestore trigger wakes the R2 pipeline on the transition to
    // `processing`; invoking it here as well would process the reel twice.
    return { status: claim.status, reelId };
  }

  async function cancelUpload(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const ref = reelRef(reelId);
    const lockRef = db.collection("kirariUploadLocks").doc(uid);
    const initial = await ref.get();
    if (!initial.exists) return { ok: true };
    const initialData = initial.data();
    if (initialData.creatorId !== uid) fail("permission-denied", "You do not own this upload.");
    if (!["uploading", "failed"].includes(initialData.status)) {
      fail("failed-precondition", "This upload can no longer be canceled.");
    }
    const quotaRef = initialData.quotaDay
      ? db.collection("kirariUploadQuotas").doc(uid + "_" + initialData.quotaDay) : null;
    const keyRef = initialData.idempotencyKey
      ? db.collection("kirariUploadKeys").doc(uid + "_" + initialData.idempotencyKey) : null;
    await db.runTransaction(async (tx) => {
      const reads = [tx.get(ref), tx.get(lockRef)];
      if (quotaRef) reads.push(tx.get(quotaRef));
      if (keyRef) reads.push(tx.get(keyRef));
      const snapshots = await Promise.all(reads);
      const current = snapshots[0];
      if (!current.exists || current.data().creatorId !== uid) {
        fail("not-found", "Kirari upload not found.");
      }
      if (!["uploading", "failed"].includes(current.data().status)) {
        fail("failed-precondition", "This upload can no longer be canceled.");
      }
      assertTransition(current.data().status, "deleted");
      tx.update(ref, { status: "deleted", deletedAt: FieldValue.serverTimestamp() });
      const lock = snapshots[1];
      if (lock.exists && lock.data()?.reelId === reelId) tx.delete(lockRef);
      let cursor = 2;
      if (quotaRef) {
        const quota = snapshots[cursor++];
        if (quota.exists) {
          tx.update(quotaRef, {
            count: Math.max(0, Number(quota.data()?.count || 0) - 1),
            updatedAt: FieldValue.serverTimestamp(),
          });
        }
      }
      if (keyRef && snapshots[cursor]?.exists) tx.delete(keyRef);
    });
    const storagePath = initialData.originalStoragePath || initialData.storagePath;
    if (storagePath) await bucket.file(storagePath).delete({ ignoreNotFound: true }).catch(() => {});
    await bucket.file(`kirari/${uid}/${reelId}/cover-source.jpg`)
      .delete({ ignoreNotFound: true }).catch(() => {});
    return { ok: true };
  }

  async function revokeReelDownloadTokens(reel) {
    const paths = [
      reel.coverPath,
      ...Object.values(reel.renditions || {}).map((item) => item && item.path),
    ].filter((value) => typeof value === "string" && value.length > 0);
    await Promise.all(paths.map(async (storagePath) => {
      const file = bucket.file(storagePath);
      try {
        const [metadata] = await file.getMetadata();
        await file.setMetadata({
          metadata: {
            ...(metadata.metadata || {}),
            firebaseStorageDownloadTokens: randomUUID(),
          },
        });
      } catch (_) {
        // A missing rendition does not block moderation or deletion.
      }
    }));
  }

  async function action(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const kind = request.data?.kind;
    const allowed = new Set(["like", "unlike", "save", "unsave", "share", "not_interested", "undo_not_interested", "report"]);
    if (!allowed.has(kind)) fail("invalid-argument", "Unsupported Kirari action.");
    const ref = reelRef(reelId);
    const actionRef = ref.collection("actions").doc(`${uid}_${kind === "unlike" ? "like" : kind === "unsave" ? "save" : kind === "undo_not_interested" ? "not_interested" : kind}`);
    const savedRef = db.collection("users").doc(uid)
      .collection("kirariSaved").doc(reelId);
    const parent = await ref.get();
    if (!parent.exists || parent.data()?.status !== "published" || parent.data()?.moderationStatus !== "approved" || (kind !== "report" && await isBlockedPair(uid, parent.data()?.creatorId))) fail("not-found", "Kirari video not found.");
    await db.runTransaction(async (tx) => {
      const [reel, existing, saved] = await Promise.all([
        tx.get(ref), tx.get(actionRef), tx.get(savedRef),
      ]);
      if (!reel.exists || reel.data().status !== "published") fail("not-found", "Kirari video not found.");
      if (kind !== "report" && reel.data().moderationStatus !== "approved") {
        fail("not-found", "Kirari video not found.");
      }
      if (kind !== "report" &&
          await isBlockedPairInTransaction(tx, uid, reel.data()?.creatorId)) {
        fail("not-found", "Kirari video not found.");
      }
      if (kind === "report") {
        if (!existing.exists) {
          tx.create(actionRef, {
            uid, kind, reason: inputString(request.data?.reason || "unspecified", 200, "reason"),
            createdAt: FieldValue.serverTimestamp(),
          });
          const reportCount = Number(reel.data()?.reportsCount || 0) + 1;
          tx.update(ref, {
            reportsCount: FieldValue.increment(1),
            ...(reportCount >= 3 ? { moderationStatus: "review_pending" } : {}),
          });
          if (reportCount >= 3) {
            tx.set(db.collection("kirariModerationQueue").doc("reel_" + reelId), {
              contentType: "reel", reelId, status: "pending",
              reportCount, queuedAt: FieldValue.serverTimestamp(),
            }, { merge: true });
          }
        }
        return;
      }
      if (kind === "not_interested") {
        if (!existing.exists) {
          tx.create(actionRef, { uid, kind, createdAt: FieldValue.serverTimestamp() });
          tx.update(ref, { negativeFeedbackCount: FieldValue.increment(1) });
          writeRecommendationSignal(tx, uid, reel.data(), -2.5, "not_interested");
        }
        tx.set(db.collection("users").doc(uid).collection("kirariNotInterested").doc(reelId), {
          createdAt: FieldValue.serverTimestamp(),
        });
        return;
      }
      if (kind === "undo_not_interested") {
        if (existing.exists) {
          tx.delete(actionRef);
          tx.update(ref, { negativeFeedbackCount: FieldValue.increment(-1) });
        }
        tx.delete(db.collection("users").doc(uid).collection("kirariNotInterested").doc(reelId));
        return;
      }
      const positive = kind === "like" || kind === "save" || kind === "share";
      if (kind === "save" && existing.exists) {
        if (!saved.exists) {
          tx.set(savedRef, {
            reelId,
            savedAt: FieldValue.serverTimestamp(),
          });
        }
        return;
      }
      if (kind === "unsave" && !existing.exists) {
        if (saved.exists) tx.delete(savedRef);
        return;
      }
      if (positive && existing.exists) return;
      if (!positive && !existing.exists) return;
      const counter = kind === "like" || kind === "unlike" ? "likesCount"
        : kind === "save" || kind === "unsave" ? "savesCount" : "sharesCount";
      const amount = kind === "share" || positive ? 1 : -1;
      if (positive) tx.create(actionRef, { uid, kind, createdAt: FieldValue.serverTimestamp() });
      else tx.delete(actionRef);
      if (kind === "save") {
        tx.set(savedRef, {
          reelId,
          savedAt: FieldValue.serverTimestamp(),
        });
      } else if (kind === "unsave") {
        tx.delete(savedRef);
      }
      tx.update(ref, {
        [counter]: FieldValue.increment(amount),
        [`counters.${counter.replace("Count", "").toLowerCase()}`]: FieldValue.increment(amount),
        rankingScore: FieldValue.increment(kind === "like" ? 2 : kind === "save" ? 4 : kind === "share" ? 3 : -2),
        ...velocityPatch(kind === "like" ? 2 : kind === "save" ? 4 : kind === "share" ? 3 : -2, reel.data()),
      });
      if (positive) {
        writeRecommendationSignal(tx, uid, reel.data(),
          kind === "save" ? 2 : kind === "share" ? 1.5 : 1, kind);
      }
    });
    if (kind === "report") {
      const updated = await ref.get();
      if (updated.exists && updated.data()?.moderationStatus === "review_pending") {
        await revokeReelDownloadTokens(updated.data());
      }
    }
    return { ok: true };
  }

  async function addComment(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const idempotencyKey = inputString(request.data?.idempotencyKey, 100, "idempotencyKey");
    if (!/^[A-Za-z0-9_-]{12,100}$/.test(idempotencyKey)) {
      fail("invalid-argument", "A valid comment idempotency key is required.");
    }
    let text, stickerKey, mentions;
    try {
      text = inputString(request.data?.text || "", KIRARI.maxComment, "text");
      stickerKey = normalizeKirariStickerKey(request.data?.stickerKey);
      mentions = normalizeMentions(request.data?.mentions || []);
    } catch (error) { fail("invalid-argument", error.message); }
    if (!text && !stickerKey) fail("invalid-argument", "A comment cannot be empty.");
    const moderation = moderateEditCopy({ caption: text, animeTag: "" });
    if (moderation.flagged) fail("failed-precondition", moderation.reason || "This comment needs moderation.");
    const mentionProfiles = mentions.length
      ? await Promise.all(mentions.map((id) => db.collection("public_profiles").doc(id).get()))
      : [];
    if (mentionProfiles.some((profile) => !profile.exists)) {
      fail("invalid-argument", "One or more mentioned accounts do not exist.");
    }
    const mentionMetadata = mentionProfiles.map((profile, index) => ({
      id: mentions[index],
      username: String(profile.data()?.username || "").slice(0, 80),
    }));
    if (mentionMetadata.some((profile) => !profile.username)) {
      fail("failed-precondition", "A mentioned account has no public username.");
    }
    const parentId = request.data?.parentId
      ? inputId(request.data.parentId, "parentId") : null;
    const ref = reelRef(reelId);
    const reel = await ref.get();
    if (!reel.exists || reel.data().status !== "published" || reel.data().moderationStatus !== "approved" || await isBlockedPair(uid, reel.data().creatorId)) fail("not-found", "Kirari video not found.");
    const commentRef = ref.collection("comments").doc(`c_${uid}_${idempotencyKey}`);
    const rateRef = db.collection("kirariCommentRateLimits").doc(uid);
    await db.runTransaction(async (tx) => {
      const [currentReel, rate, existingComment] = await Promise.all([
        tx.get(ref), tx.get(rateRef), tx.get(commentRef),
      ]);
      if (existingComment.exists) {
        const previous = existingComment.data() || {};
        const sameMentions = Array.isArray(previous.mentions) &&
          previous.mentions.length === mentions.length &&
          previous.mentions.every((id, index) => id === mentions[index]);
        if (previous.text !== text || (previous.stickerKey || null) !== (stickerKey || null) ||
            (previous.parentId || null) !== (parentId || null) || !sameMentions) {
          fail("already-exists", "This comment retry key was already used for a different payload.");
        }
        return;
      }
      if (!currentReel.exists || currentReel.data()?.status !== "published" ||
          currentReel.data()?.moderationStatus !== "approved" ||
          await isBlockedPairInTransaction(tx, uid, currentReel.data()?.creatorId)) {
        fail("not-found", "Kirari video not found.");
      }
      const lastCommentAt = rate.data()?.lastCommentAt?.toMillis?.() || 0;
      if (Date.now() - lastCommentAt < 2000) {
        fail("resource-exhausted", "Please wait before posting another comment.");
      }
      if (parentId) {
        const parent = await tx.get(ref.collection("comments").doc(parentId));
        if (!parent.exists || parent.data()?.status !== "published") {
          fail("not-found", "The comment you're replying to is unavailable.");
        }
      }
      tx.create(commentRef, {
        authorId: uid, text, parentId, stickerKey, mentions, mentionMetadata,
        idempotencyKey,
        commentType: stickerKey ? "sticker" : "text",
        createdAt: FieldValue.serverTimestamp(),
        likesCount: 0, status: "published",
        creatorComment: uid === currentReel.data().creatorId,
      });
      tx.update(ref, {
        commentsCount: FieldValue.increment(1),
        "counters.comments": FieldValue.increment(1),
        rankingScore: FieldValue.increment(3),
        ...velocityPatch(3, currentReel.data()),
      });
      writeRecommendationSignal(tx, uid, currentReel.data(), 0.75, "comment");
      tx.set(rateRef, { lastCommentAt: FieldValue.serverTimestamp() }, { merge: true });
    });
    return { commentId: commentRef.id };
  }

  async function commentAction(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const commentId = inputId(request.data?.commentId, "commentId");
    const kind = request.data?.kind;
    if (!["like", "unlike", "delete", "pin", "unpin", "report"].includes(kind)) {
      fail("invalid-argument", "Unsupported comment action.");
    }
    const ref = reelRef(reelId);
    const commentRef = ref.collection("comments").doc(commentId);
    const actionRef = commentRef.collection("likes").doc(uid);
    const parent = await ref.get();
    if (!parent.exists || parent.data()?.status !== "published" || parent.data()?.moderationStatus !== "approved" || await isBlockedPair(uid, parent.data()?.creatorId)) fail("not-found", "Comment not found.");
    await db.runTransaction(async (tx) => {
      const [reel, comment, like] = await Promise.all([
        tx.get(ref), tx.get(commentRef), tx.get(actionRef),
      ]);
      if (!reel.exists || reel.data()?.status !== "published" ||
          reel.data()?.moderationStatus !== "approved" || !comment.exists ||
          await isBlockedPairInTransaction(tx, uid, reel.data()?.creatorId)) {
        fail("not-found", "Comment not found.");
      }
      const data = comment.data();
      if (kind === "report") {
        const reportRef = commentRef.collection("reports").doc(uid);
        const report = await tx.get(reportRef);
        if (report.exists) return;
        if (data.status !== "published") fail("not-found", "Comment not found.");
        tx.create(reportRef, { uid, createdAt: FieldValue.serverTimestamp() });
        const reportCount = Number(data.reportsCount || 0) + 1;
        tx.update(commentRef, {
          reportsCount: FieldValue.increment(1),
          ...(reportCount >= 3 ? { status: "review_pending" } : {}),
        });
        if (reportCount >= 3) {
          tx.update(ref, {
            commentsCount: FieldValue.increment(-1),
            "counters.comments": FieldValue.increment(-1),
          });
          tx.set(db.collection("kirariModerationQueue").doc("comment_" + reelId + "_" + commentId), {
            contentType: "comment", reelId, commentId, status: "pending",
            reportCount, queuedAt: FieldValue.serverTimestamp(),
          }, { merge: true });
        }
        return;
      }
      if (kind !== "delete" && data.status !== "published") {
        fail("not-found", "Comment not found.");
      }
      if (kind === "delete") {
        if (data.authorId !== uid && reel.data().creatorId !== uid) {
          fail("permission-denied", "You cannot delete this comment.");
        }
        if (data.status !== "deleted") {
          tx.update(commentRef, {
            status: "deleted",
            pinned: false,
            deletedAt: FieldValue.serverTimestamp(),
          });
          if (data.status === "published") {
            tx.update(ref, {
              commentsCount: FieldValue.increment(-1),
              "counters.comments": FieldValue.increment(-1),
            });
          }
        }
      } else if (kind === "pin" || kind === "unpin") {
        if (reel.data().creatorId !== uid) {
          fail("permission-denied", `Only the creator can ${kind} a comment.`);
        }
        if (kind === "pin") {
          const pinned = await tx.get(
            ref.collection("comments")
              .where("pinned", "==", true)
              .where("status", "==", "published")
              .limit(PINNED_COMMENT_LIMIT + 1),
          );
          const otherPinned = (pinned.docs || []).filter((doc) =>
            doc.id !== commentId && doc.data()?.status === "published");
          if (data.pinned !== true && otherPinned.length >= PINNED_COMMENT_LIMIT) {
            fail("resource-exhausted", "A reel can have at most three pinned comments.");
          }
          tx.update(commentRef, { pinned: true, pinnedAt: FieldValue.serverTimestamp() });
        } else if (data.pinned === true) {
          // Idempotent: an already-unpinned comment is left untouched.
          tx.update(commentRef, { pinned: false, unpinnedAt: FieldValue.serverTimestamp() });
        }
      } else if (kind === "like" && !like.exists) {
        tx.create(actionRef, { uid, createdAt: FieldValue.serverTimestamp() });
        tx.update(commentRef, { likesCount: FieldValue.increment(1) });
      } else if (kind === "unlike" && like.exists) {
        tx.delete(actionRef);
        tx.update(commentRef, { likesCount: FieldValue.increment(-1) });
      }
    });
    return { ok: true };
  }

  async function startPlayback(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const ref = reelRef(reelId);
    const snap = await ref.get();
    if (!snap.exists || snap.data().status !== "published" || snap.data().moderationStatus !== "approved" || await isBlockedPair(uid, snap.data().creatorId)) fail("not-found", "Kirari video not found.");
    const sessionRef = ref.collection("playbackSessions").doc();
    const viewerRef = ref.collection("viewers").doc(uid);
    const activeRef = db.collection("users").doc(uid)
      .collection("kirariPlaybackState").doc("active");
    await db.runTransaction(async (tx) => {
      const [current, viewer, active] = await Promise.all([
        tx.get(ref), tx.get(viewerRef), tx.get(activeRef),
      ]);
      if (!current.exists || current.data().status !== "published" ||
          current.data().moderationStatus !== "approved" ||
          await isBlockedPairInTransaction(tx, uid, current.data()?.creatorId)) {
        fail("not-found", "Kirari video not found.");
      }

      // A server-observed transition to another reel is the only skip signal.
      // We never accept a client "skip" flag or a client-supplied duration.
      const activeData = active.data() || {};
      if (active.exists && activeData.reelId && activeData.sessionId &&
          activeData.reelId !== reelId) {
        const previousRef = reelRef(activeData.reelId);
        const previousSessionRef = previousRef.collection("playbackSessions")
          .doc(activeData.sessionId);
        const [previousReel, previousSession] = await Promise.all([
          tx.get(previousRef), tx.get(previousSessionRef),
        ]);
        if (previousReel.exists && previousSession.exists) {
          const previous = previousSession.data() || {};
          const lastHeartbeat = previous.lastHeartbeatAt?.toMillis?.() ||
            previous.startedAt?.toMillis?.() || 0;
          const shouldCountSkip = shouldCountEarlySkip({
            viewerId: previous.viewerId, uid,
            qualified: previous.qualified, skipCounted: previous.skipCounted,
            creditedSeconds: previous.creditedSeconds,
            lastHeartbeatAt: lastHeartbeat,
            creatorId: previousReel.data()?.creatorId,
            reelStatus: previousReel.data()?.status,
          });
          if (shouldCountSkip) {
            tx.update(previousSessionRef, {
              skipCounted: true,
              endedByNextPlaybackAt: FieldValue.serverTimestamp(),
            });
            tx.update(previousRef, {
              earlySkipCount: FieldValue.increment(1),
              ...velocityPatch(-0.25, previousReel.data()),
            });
            writeRecommendationSignal(tx, uid, previousReel.data(), -0.8, "early_skip");
          }
        }
      }

      const viewerData = viewer.data() || {};
      const replaySession = viewerData.completed === true;
      const lastImpressionAt = viewerData.lastImpressionAt?.toMillis?.() || 0;
      const countImpression = current.data().creatorId !== uid &&
        Date.now() - lastImpressionAt >= 24 * 60 * 60 * 1000;
      tx.create(sessionRef, {
        viewerId: uid,
        startedAt: FieldValue.serverTimestamp(),
        lastHeartbeatAt: FieldValue.serverTimestamp(),
        expiresAt: new Date(Date.now() + KIRARI.playbackSessionMs),
        creditedSeconds: 0, qualified: false, completed: false,
        replaySession, replayCounted: false, viewCounted: false,
        skipCounted: false,
      });
      tx.set(activeRef, {
        reelId, sessionId: sessionRef.id,
        updatedAt: FieldValue.serverTimestamp(),
      });
      if (countImpression) {
        tx.update(ref, {
          impressionsCount: FieldValue.increment(1),
          "counters.impressions": FieldValue.increment(1),
        });
        tx.set(viewerRef, { lastImpressionAt: FieldValue.serverTimestamp() }, { merge: true });
      }
    });
    return { sessionId: sessionRef.id };
  }

  async function recordPlayback(request) {
    const uid = auth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const sessionId = inputId(request.data?.sessionId, "sessionId");
    const eventId = inputId(request.data?.eventId, "eventId");
    if (!eventId) fail("invalid-argument", "Playback event id is required.");
    const ref = reelRef(reelId);
    const sessionRef = ref.collection("playbackSessions").doc(sessionId);
    const eventRef = sessionRef.collection("events").doc(eventId);
    const viewerRef = ref.collection("viewers").doc(uid);
    const seenRef = db.collection("users").doc(uid).collection("kirariSeen").doc(reelId);
    const activeRef = db.collection("users").doc(uid)
      .collection("kirariPlaybackState").doc("active");
    await db.runTransaction(async (tx) => {
      const [reel, session, event, viewer, seen, active] = await Promise.all([
        tx.get(ref), tx.get(sessionRef), tx.get(eventRef), tx.get(viewerRef),
        tx.get(seenRef), tx.get(activeRef),
      ]);
      if (!reel.exists || reel.data().status !== "published" ||
          reel.data().moderationStatus !== "approved" ||
          await isBlockedPairInTransaction(tx, uid, reel.data()?.creatorId)) {
        fail("not-found", "Kirari video not found.");
      }
      if (!session.exists || session.data().viewerId !== uid) fail("permission-denied", "Playback session is invalid.");
      if (event.exists) return;
      const activeData = active.data() || {};
      if (!active.exists || activeData.reelId !== reelId ||
          activeData.sessionId !== sessionId) {
        fail("failed-precondition", "Playback session is no longer the active session.");
      }
      const data = session.data();
      if (data.expiresAt?.toMillis?.() < Date.now()) fail("failed-precondition", "Playback session expired.");
      // Watch duration and completion are derived exclusively from elapsed
      // server time between accepted heartbeats. Client watchSeconds/percent
      // are intentionally ignored so forged percentages cannot qualify views.
      const progress = calculateVerifiedPlayback({
        previousCreditedSeconds: data.creditedSeconds,
        lastHeartbeatAt: data.lastHeartbeatAt?.toMillis?.() || Date.now(),
        now: Date.now(),
        durationSeconds: reel.data().durationSeconds,
      });
      const { creditedSeconds: credited, creditedDelta, verifiedPercent } = progress;
      const viewerData = viewer.data() || {};
      const lastQualifiedAt = viewerData.lastQualifiedAt?.toMillis?.() || 0;
      const duration = Math.max(3, Number(reel.data().durationSeconds) || 60);
      const qualified = reel.data().creatorId !== uid &&
        !data.qualified && verifiedPercent >= 100 * KIRARI.qualifiedViewSeconds / duration &&
        Date.now() - lastQualifiedAt >= 24 * 60 * 60 * 1000;
      const completed = !data.completed && verifiedPercent >= KIRARI.completionPercent;
      const replayed = data.replaySession === true &&
        data.replayCounted !== true && verifiedPercent >= KIRARI.completionPercent;
      tx.update(sessionRef, {
        lastHeartbeatAt: FieldValue.serverTimestamp(),
        creditedSeconds: credited,
        qualified: data.qualified === true || qualified,
        completed: data.completed === true || completed,
        replayCounted: data.replayCounted === true || replayed,
      });
      if (qualified || (data.qualified === true && creditedDelta > 0)) {
        tx.update(ref, {
          ...(qualified ? {
            qualifiedViewsCount: FieldValue.increment(1),
            viewsCount: FieldValue.increment(1),
            "counters.qualifiedViews": FieldValue.increment(1),
            "counters.views": FieldValue.increment(1),
          } : {}),
          totalQualifiedWatchSeconds: FieldValue.increment(creditedDelta),
        });
      }
      if (completed) {
        tx.update(ref, {
          completionCount: FieldValue.increment(1),
          "counters.completions": FieldValue.increment(1),
        });
      }
      if (replayed) {
        tx.update(ref, {
          replayCount: FieldValue.increment(1),
          "counters.replays": FieldValue.increment(1),
        });
      }
      const velocityDelta = (qualified ? 1 : 0) + (completed ? 2 : 0) +
        (replayed ? 1 : 0) + Math.min(0.5, creditedDelta / 20);
      if (velocityDelta > 0) {
        tx.update(ref, velocityPatch(velocityDelta, reel.data()));
      }
      if (qualified || completed) {
        tx.set(viewerRef, {
          ...(qualified ? { lastQualifiedAt: FieldValue.serverTimestamp() } : {}),
          ...(completed ? { completed: true, lastCompletedAt: FieldValue.serverTimestamp() } : {}),
          updatedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
      }
      // A reel becomes "seen" only after server-credited qualified playback,
      // never merely because the feed response was fetched or prefetched.
      if (qualified && !isKirariSeenActive(seen)) {
        // Seen history expires after 30 days. Rewatching an expired reel
        // refreshes the same document instead of growing duplicate history.
        tx.set(seenRef, { seenAt: FieldValue.serverTimestamp() }, { merge: true });
      }
      const playbackSignal = Math.min(0.5, creditedDelta / 20) +
        (completed ? 1.5 : 0) + (replayed ? 0.8 : 0);
      if (playbackSignal > 0) {
        writeRecommendationSignal(tx, uid, reel.data(), playbackSignal,
          replayed ? "replay" : completed ? "completion" : "watch");
      }
      tx.create(eventRef, {
        viewerId: uid, creditedSeconds: creditedDelta, verifiedPercent,
        createdAt: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true };
  }

  async function reviewAudioTrack(request) {
    requireModerator(request);
    const audioId = inputId(request.data?.audioId, "audioId");
    const decision = request.data?.decision;
    if (!["approved", "rejected", "restricted"].includes(decision)) {
      fail("invalid-argument", "Audio decision must be approved, rejected or restricted.");
    }
    const audioRef = db.collection("kirariAudio").doc(audioId);
    const queueRef = db.collection("kirariModerationQueue").doc("audio_" + audioId);
    await db.runTransaction(async (tx) => {
      const audio = await tx.get(audioRef);
      if (!audio.exists || audio.data()?.status !== "review_pending") {
        fail("failed-precondition", "This audio track is not awaiting moderation.");
      }
      tx.update(audioRef, {
        status: decision,
        allowReuse: decision === "approved",
        moderationStatus: decision,
        moderationReason: decision === "restricted" ? "moderator_restriction" : null,
        reviewedBy: request.auth.uid,
        reviewedAt: FieldValue.serverTimestamp(),
      });
      tx.set(queueRef, {
        status: "resolved",
        decision,
        reviewedBy: request.auth.uid,
        resolvedAt: FieldValue.serverTimestamp(),
      }, { merge: true });
    });
    return { ok: true, decision, audioId };
  }

  async function reviewContent(request) {
    requireModerator(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const decision = request.data?.decision;
    if (!["approved", "rejected", "restricted"].includes(decision)) {
      fail("invalid-argument", "Decision must be approved, rejected or restricted.");
    }
    const commentId = request.data?.commentId
      ? inputId(request.data.commentId, "commentId") : null;
    const reelRefValue = reelRef(reelId);
    if (commentId) {
      const commentRef = reelRefValue.collection("comments").doc(commentId);
      const queueRef = db.collection("kirariModerationQueue").doc("comment_" + reelId + "_" + commentId);
      await db.runTransaction(async (tx) => {
        const [reel, comment] = await Promise.all([tx.get(reelRefValue), tx.get(commentRef)]);
        if (!reel.exists || !comment.exists) fail("not-found", "Reported comment not found.");
        if (comment.data()?.status !== "review_pending") {
          fail("failed-precondition", "This comment is not awaiting moderation review.");
        }
        tx.update(commentRef, {
          status: decision === "approved" ? "published" : decision,
          moderationStatus: decision,
          moderationReason: decision === "restricted" ? "moderator_restriction" : null,
          reviewedBy: request.auth.uid,
          reviewedAt: FieldValue.serverTimestamp(),
        });
        if (decision === "approved" && comment.data()?.status === "review_pending") {
          tx.update(reelRefValue, {
            commentsCount: FieldValue.increment(1),
            "counters.comments": FieldValue.increment(1),
          });
        }
        tx.set(queueRef, {
          status: "resolved", decision, reviewedBy: request.auth.uid,
          resolvedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
      });
    } else {
      const queueRef = db.collection("kirariModerationQueue").doc("reel_" + reelId);
      let reviewedReel = null;
      await db.runTransaction(async (tx) => {
        const reel = await tx.get(reelRefValue);
        if (!reel.exists) fail("not-found", "Reported video not found.");
        if (!["published", "rejected"].includes(reel.data()?.status) ||
            reel.data()?.moderationStatus !== "review_pending") {
          fail("failed-precondition", "This video is not awaiting moderation review.");
        }
        reviewedReel = reel.data();
        const nextStatus = decision === "rejected" ? "rejected" : "published";
        assertTransition(reel.data()?.status, nextStatus);
        tx.update(reelRefValue, {
          status: nextStatus,
          moderationStatus: decision,
          moderationReason: decision === "restricted" ? "moderator_restriction" : null,
          moderationReviewedBy: request.auth.uid,
          moderationReviewedAt: FieldValue.serverTimestamp(),
          moderationResolutionSource: null,
        });
        tx.set(queueRef, {
          status: "resolved", decision, reviewedBy: request.auth.uid,
          resolvedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
      });
      if ((decision === "rejected" || decision === "restricted") && reviewedReel) {
        await revokeReelDownloadTokens(reviewedReel);
      }
    }
    return { ok: true, decision };
  }

  async function getModerationQueue(request) {
    requireModerator(request);
    const limit = Math.round(clamp(request.data?.limit || 50, 1, 100));
    const [queueSnap, appealsSnap] = await Promise.all([
      db.collection("kirariModerationQueue")
        .where("status", "==", "pending")
        .orderBy("queuedAt", "asc").limit(limit).get(),
      db.collection("kirariAppeals")
        .where("status", "==", "pending")
        .orderBy("submittedAt", "asc").limit(limit).get(),
    ]);
    const items = await Promise.all(queueSnap.docs.map(async (doc) => {
      const queue = { id: doc.id, ...doc.data() };
      if (queue.contentType === "comment") {
        const comment = await reelRef(queue.reelId).collection("comments").doc(queue.commentId).get();
        return { ...queue, content: comment.exists ? comment.data()?.text || "" : "[Comment unavailable]" };
      }
      if (queue.contentType === "audio") {
        const audio = await db.collection("kirariAudio").doc(queue.audioId).get();
        if (!audio.exists) return { ...queue, content: "[Audio unavailable]" };
        const data = audio.data();
        return {
          ...queue,
          content: data.title || "Untitled audio",
          artist: data.artist || "",
          license: data.license || "",
          attribution: data.attribution || "",
          rightsHolder: data.rightsHolder || "",
        };
      }
      const reel = await reelRef(queue.reelId).get();
      if (!reel.exists) return { ...queue, content: "[Video unavailable]" };
      const data = reel.data();
      const firstRendition = data.renditions?.["540"] || data.renditions?.["360"] || data.renditions?.["720"];
      const videoPath = firstRendition?.path;
      const previewPath = data.coverPath;
      const [videoPreviewUrl, coverPreviewUrl] = await Promise.all([
        videoPath ? bucket.file(videoPath).getSignedUrl({
          action: "read", expires: Date.now() + 5 * 60 * 1000,
        }).then(([url]) => url).catch(() => null) : null,
        previewPath ? bucket.file(previewPath).getSignedUrl({
          action: "read", expires: Date.now() + 5 * 60 * 1000,
        }).then(([url]) => url).catch(() => null) : null,
      ]);
      return {
        ...queue,
        content: data.caption || "",
        creatorId: data.creatorId,
        videoPreviewUrl,
        coverPreviewUrl,
        durationSeconds: data.durationSeconds,
      };
    }));
    const appeals = await Promise.all(appealsSnap.docs.map(async (doc) => {
      const appeal = doc.data() || {};
      const reel = appeal.reelId ? await reelRef(appeal.reelId).get() : null;
      const data = reel?.exists ? reel.data() : null;
      const firstRendition = data?.renditions?.["540"] || data?.renditions?.["360"] || data?.renditions?.["720"];
      const videoPath = firstRendition?.path;
      const coverPath = data?.coverPath;
      const [videoPreviewUrl, coverPreviewUrl] = await Promise.all([
        videoPath ? bucket.file(videoPath).getSignedUrl({
          action: "read", expires: Date.now() + 5 * 60 * 1000,
        }).then(([url]) => url).catch(() => null) : null,
        coverPath ? bucket.file(coverPath).getSignedUrl({
          action: "read", expires: Date.now() + 5 * 60 * 1000,
        }).then(([url]) => url).catch(() => null) : null,
      ]);
      return {
        id: doc.id,
        appealId: doc.id,
        contentType: "appeal",
        reelId: appeal.reelId || "",
        creatorId: appeal.uid || data?.creatorId || "",
        status: appeal.status,
        reason: appeal.reason || "",
        evidenceUrl: appeal.evidenceUrl || null,
        submittedAt: appeal.submittedAt || null,
        content: data?.caption || (reel?.exists ? "" : "[Video unavailable]"),
        videoPreviewUrl,
        coverPreviewUrl,
        durationSeconds: data?.durationSeconds || 0,
      };
    }));
    const timestamp = (value) => typeof value?.toMillis === "function"
      ? value.toMillis() : value instanceof Date ? value.getTime() : 0;
    return {
      items: [...items, ...appeals]
        .sort((a, b) => timestamp(a.queuedAt || a.submittedAt) -
          timestamp(b.queuedAt || b.submittedAt))
        .slice(0, limit),
    };
  }

  async function getCreatorReels(request) {
    const uid = optionalAuth(request);
    const creatorId = inputId(request.data?.creatorId || uid, "creatorId");
    if (!creatorId) fail("invalid-argument", "Creator id is required.");
    if (creatorId !== uid) {
      const profile = await db.collection("public_profiles").doc(creatorId).get();
      if (!profile.exists || profile.data()?.sectionPrivacy?.works === false) {
        fail("permission-denied", "This creator's works are private.");
      }
      if (await isBlockedPair(uid, creatorId)) fail("not-found", "Creator not found.");
      // A creator profile visit is a server-observed interest signal. Record
      // it at most once per day per creator so feed ranking can use it
      // without trusting a client-supplied score.
      if (uid) {
        try {
          const interestRef = db.collection("users").doc(uid)
            .collection("kirariInterests").doc(`creator:${creatorId}`);
          const interest = await interestRef.get();
          const last = interest.data()?.createdAt?.toMillis?.() || 0;
          if (Date.now() - last >= 24 * 60 * 60 * 1000) {
            await interestRef.set({
              createdAt: FieldValue.serverTimestamp(),
              score: FieldValue.increment(0.5),
              signalCount: FieldValue.increment(1),
              lastSignalType: "creator_visit",
              lastSignalAt: FieldValue.serverTimestamp(),
            }, { merge: true });
          }
        } catch (_) {
          // Personalization is best-effort; it must never hide public works.
        }
      }
    }
    const limit = Math.round(clamp(request.data?.limit || 20, 1, 40));
    const snap = await reels().where("creatorId", "==", creatorId)
      .where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .orderBy("publishedAt", "desc").limit(limit).get();
    return {
      items: await attachViewerState(
        snap.docs.map((doc) => ({ id: doc.id, ...doc.data() })),
        uid,
      ),
    };
  }

  async function getAudioLibrary(request) {
    optionalAuth(request);
    const limit = Math.round(clamp(request.data?.limit || 30, 1, 50));
    const collection = db.collection("kirariAudio");
    let query = collection
      .where("status", "==", "approved")
      .where("allowReuse", "==", true)
      .orderBy("publishedAt", "desc");
    if (request.data?.before) {
      const before = await collection.doc(inputId(request.data.before, "before")).get();
      if (!before.exists || before.data()?.status !== "approved" ||
          before.data()?.allowReuse !== true) {
        fail("invalid-argument", "The audio library cursor is no longer valid.");
      }
      query = query.startAfter(before);
    }
    const snap = await query.limit(limit + 1).get();
    const docs = snap.docs.slice(0, limit);
    return {
      items: docs.map((doc) => ({ id: doc.id, ...doc.data() })),
      hasMore: snap.docs.length > limit,
      nextCursor: docs.length ? docs[docs.length - 1].id : null,
    };
  }

  async function getAudioTrack(request) {
    optionalAuth(request);
    const audioId = inputId(request.data?.audioId, "audioId");
    const snap = await db.collection("kirariAudio").doc(audioId).get();
    if (!snap.exists || snap.data()?.status !== "approved" ||
        snap.data()?.allowReuse !== true) {
      fail("not-found", "Audio track not found.");
    }
    return { id: snap.id, ...snap.data() };
  }

  async function reportAudioTrack(request) {
    const uid = auth(request);
    const audioId = inputId(request.data?.audioId, "audioId");
    const reason = inputString(request.data?.reason || "unspecified", 200, "reason");
    const audioRef = db.collection("kirariAudio").doc(audioId);
    const reportRef = audioRef.collection("reports").doc(uid);
    await db.runTransaction(async (tx) => {
      const [audio, report] = await Promise.all([tx.get(audioRef), tx.get(reportRef)]);
      if (!audio.exists) {
        fail("not-found", "Audio track not found.");
      }
      // A retry after the third report must still succeed even though the
      // track has already moved out of the approved state.
      if (report.exists) return;
      if (audio.data()?.status !== "approved") {
        fail("not-found", "Audio track not found.");
      }
      const reportCount = Number(audio.data()?.reportsCount || 0) + 1;
      tx.create(reportRef, { uid, reason, createdAt: FieldValue.serverTimestamp() });
      tx.update(audioRef, {
        reportsCount: FieldValue.increment(1),
        ...(reportCount >= 3 ? {
          status: "review_pending",
          allowReuse: false,
          reviewQueuedAt: FieldValue.serverTimestamp(),
        } : {}),
      });
      if (reportCount >= 3) {
        tx.set(db.collection("kirariModerationQueue").doc("audio_" + audioId), {
          contentType: "audio", audioId, status: "pending",
          reason, reportCount, queuedAt: FieldValue.serverTimestamp(),
        }, { merge: true });
      }
    });
    return { ok: true };
  }

  async function publishAudioTrack(request) {
    if (!request.auth || request.auth.token?.admin !== true) {
      fail("permission-denied", "Administrator access is required.");
    }
    const audioId = inputId(request.data?.audioId, "audioId");
    const title = inputString(request.data?.title, 120, "title");
    const artist = inputString(request.data?.artist || "Unknown artist", 120, "artist");
    const license = inputString(request.data?.license, 160, "license");
    const attribution = inputString(request.data?.attribution, 500, "attribution");
    const creatorId = request.data?.creatorId
      ? inputId(request.data.creatorId, "creatorId") : null;
    const audioPath = inputString(request.data?.audioPath, 300, "audioPath");
    if (!title || !license || !attribution) {
      fail("invalid-argument", "Title, license and attribution are required.");
    }
    if (request.data?.approved !== true || request.data?.allowReuse !== true) {
      fail("failed-precondition", "Audio must be explicitly approved for reuse.");
    }
    const allowedAudioPaths = ["mp3", "m4a", "aac", "ogg"]
      .map((extension) => `kirari-audio/${audioId}/audio.${extension}`);
    if (!allowedAudioPaths.includes(audioPath)) {
      fail("invalid-argument", "Audio path must use the approved Kirari audio location.");
    }
    let metadata;
    try {
      [metadata] = await bucket.file(audioPath).getMetadata();
    } catch (_) {
      fail("not-found", "Audio file was not found in Storage.");
    }
    const size = Number(metadata.size || 0);
    const contentType = String(metadata.contentType || "");
    if (size <= 0 || size > 25 * 1024 * 1024 || !contentType.startsWith("audio/")) {
      fail("invalid-argument", "Audio must be a valid audio file no larger than 25 MB.");
    }
    await db.collection("kirariAudio").doc(audioId).set({
      title, artist, license, attribution, creatorId, audioPath,
      mediaBackend: "r2", allowReuse: true, status: "approved",
      approvedBy: request.auth.uid,
      approvedAt: FieldValue.serverTimestamp(),
      publishedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    }, { merge: true });
    return { ok: true, audioId };
  }

  function analyticsCount(value) {
  const number = Number(value);
  return Number.isFinite(number) && number > 0
    ? Math.min(number, Number.MAX_SAFE_INTEGER) : 0;
}

function analyticsDivide(numerator, denominator) {
  if (!(denominator > 0)) return 0;
  return Math.round((numerator / denominator) * 100) / 100;
}

function analyticsPercent(numerator, denominator) {
  return Math.min(100, Math.max(0, analyticsDivide(numerator * 100, denominator)));
}

function analyticsTimestamp(value) {
  const millis = typeof value?.toMillis === "function" ? value.toMillis() : Number(value);
  return Number.isFinite(millis) && millis > 0 ? millis : 0;
}

function analyticsLabels(value, field) {
  if (!Array.isArray(value)) return [];
  const labels = [];
  for (const entry of value) {
    const raw = typeof entry === "string" ? entry : field ? entry?.[field] : "";
    if (typeof raw !== "string") continue;
    const label = raw.trim().slice(0, 80);
    if (label) labels.push(label);
    if (labels.length >= 12) break;
  }
  return [...new Set(labels)];
}

function analyticsBump(map, label, views) {
  const current = map.get(label) || { label, reels: 0, views: 0 };
  current.reels += 1;
  current.views += views;
  map.set(label, current);
}

function analyticsTop(map, limit) {
  return [...map.values()]
    .sort((a, b) => b.views - a.views || b.reels - a.reels ||
      (a.label < b.label ? -1 : a.label > b.label ? 1 : 0))
    .slice(0, limit)
    .map((entry) => ({ ...entry, views: Math.round(entry.views) }));
}

function byAnalyticsId(a, b) {
  return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
}

// Reads only counters already credited by the server. Metrics the locked spec
// asks for but this schema does not persist are returned as explicit keys so
// the client can say "not tracked yet" instead of rendering invented numbers.
async function getCreatorAnalytics(request) {
  const uid = auth(request);
  const requestedCreator = request.data?.creatorId;
  if (requestedCreator != null && requestedCreator !== uid) {
    fail("permission-denied", "Creator analytics are private to their owner.");
  }
  const limit = Math.round(clamp(request.data?.limit || 5, 1, 10));
  const maxReels = 200;
  const snap = await reels()
    .where("creatorId", "==", uid)
    .where("status", "==", "published")
    .where("moderationStatus", "==", "approved")
    .orderBy("publishedAt", "desc")
    .limit(maxReels + 1)
    .get();
  const truncated = snap.docs.length > maxReels;
  const docs = snap.docs.slice(0, maxReels);

  const hashtags = new Map();
  const anime = new Map();
  const characters = new Map();
  const audio = new Map();
  const totals = {
    impressions: 0, views: 0, qualifiedViews: 0, watchSeconds: 0,
    completions: 0, replays: 0, likes: 0, comments: 0, saves: 0,
    shares: 0, earlySkips: 0, negativeFeedback: 0,
  };

  const items = docs.map((doc) => {
    const data = doc.data() || {};
    const impressions = analyticsCount(data.impressionsCount);
    const views = analyticsCount(data.viewsCount);
    const qualifiedViews = analyticsCount(data.qualifiedViewsCount);
    const watchSeconds = analyticsCount(data.totalQualifiedWatchSeconds);
    const completions = analyticsCount(data.completionCount);
    const replays = analyticsCount(data.replayCount);
    const likes = analyticsCount(data.likesCount);
    const comments = analyticsCount(data.commentsCount);
    const saves = analyticsCount(data.savesCount);
    const shares = analyticsCount(data.sharesCount);
    const earlySkips = analyticsCount(data.earlySkipCount);
    const negativeFeedback = analyticsCount(data.negativeFeedbackCount);
    const durationSeconds = analyticsCount(data.durationSeconds);
    const velocity = Number(data.velocityScore);

    const tags = analyticsLabels(data.hashtags);
    const animeTitles = analyticsLabels(data.animeMetadata, "title");
    const characterNames = analyticsLabels(data.characterMetadata, "name");
    const audioId = typeof data.audioId === "string" ? data.audioId : "";
    const audioTitle = analyticsLabels([
      data.audioAttribution?.title || data.audioTitle || audioId,
    ])[0] || "";
    for (const label of tags) analyticsBump(hashtags, label, views);
    for (const label of animeTitles) analyticsBump(anime, label, views);
    for (const label of characterNames) analyticsBump(characters, label, views);
    if (audioTitle) analyticsBump(audio, audioTitle, views);

    totals.impressions += impressions;
    totals.views += views;
    totals.qualifiedViews += qualifiedViews;
    totals.watchSeconds += watchSeconds;
    totals.completions += completions;
    totals.replays += replays;
    totals.likes += likes;
    totals.comments += comments;
    totals.saves += saves;
    totals.shares += shares;
    totals.earlySkips += earlySkips;
    totals.negativeFeedback += negativeFeedback;

    return {
      id: doc.id,
      caption: typeof data.caption === "string" ? data.caption.slice(0, 140) : "",
      coverPath: typeof data.coverPath === "string" ? data.coverPath : "",
      publishedAtMs: analyticsTimestamp(data.publishedAt),
      durationSeconds,
      impressions,
      views,
      qualifiedViews,
      watchSeconds: Math.round(watchSeconds * 10) / 10,
      averageWatchSeconds: analyticsDivide(watchSeconds, views),
      completions,
      completionRate: analyticsPercent(completions, views),
      replays,
      replayRate: analyticsPercent(replays, views),
      likes,
      comments,
      saves,
      shares,
      earlySkips,
      earlySkipRate: analyticsPercent(earlySkips, impressions),
      negativeFeedback,
      engagementRate: analyticsPercent(likes + comments + saves + shares, views),
      velocityScore: Number.isFinite(velocity) ? Math.round(velocity * 100) / 100 : 0,
      hashtags: tags,
    };
  });

  const overview = {
    reelCount: items.length,
    impressions: totals.impressions,
    views: totals.views,
    qualifiedViews: totals.qualifiedViews,
    watchSeconds: Math.round(totals.watchSeconds * 10) / 10,
    averageWatchSeconds: analyticsDivide(totals.watchSeconds, totals.views),
    completions: totals.completions,
    completionRate: analyticsPercent(totals.completions, totals.views),
    replays: totals.replays,
    replayRate: analyticsPercent(totals.replays, totals.views),
    likes: totals.likes,
    comments: totals.comments,
    saves: totals.saves,
    shares: totals.shares,
    earlySkips: totals.earlySkips,
    earlySkipRate: analyticsPercent(totals.earlySkips, totals.impressions),
    negativeFeedback: totals.negativeFeedback,
    engagementRate: analyticsPercent(
      totals.likes + totals.comments + totals.saves + totals.shares, totals.views,
    ),
  };

  return {
    overview,
    scope: { reelCount: items.length, maxReels, truncated },
    items,
    topReels: [...items]
      .sort((a, b) => b.views - a.views || b.likes - a.likes || byAnalyticsId(a, b))
      .slice(0, limit),
    trending: [...items]
      .sort((a, b) => b.velocityScore - a.velocityScore || b.views - a.views || byAnalyticsId(a, b))
      .slice(0, limit),
    topHashtags: analyticsTop(hashtags, limit),
    topAnime: analyticsTop(anime, limit),
    topCharacters: analyticsTop(characters, limit),
    topAudio: analyticsTop(audio, limit),
    unavailableMetrics: [
      "uniqueViewers", "commentReplies", "newFans", "respectReceived",
      "profileVisits", "trafficSources", "retentionCurve",
    ],
    generatedAt: Date.now(),
  };
}

async function getSavedReels(request) {
    const uid = auth(request);
    const limit = Math.round(clamp(request.data?.limit || 30, 1, 60));
    const savedCollection = db.collection("users").doc(uid).collection("kirariSaved");
    let query = savedCollection.orderBy("savedAt", "desc");
    if (request.data?.cursor != null) {
      const cursorId = inputId(request.data.cursor, "cursor");
      const cursor = await savedCollection.doc(cursorId).get();
      if (!cursor.exists) fail("invalid-argument", "The saved-video cursor is no longer valid.");
      query = query.startAfter(cursor);
    }
    const saved = await query.limit(limit + 1).get();
    const docs = saved.docs.slice(0, limit);
    const candidates = await Promise.all(docs.map(async (doc) => {
      const reel = await reels().doc(doc.id).get();
      if (!reel.exists || reel.data()?.status !== "published" ||
          reel.data()?.moderationStatus !== "approved" ||
          await isBlockedPair(uid, reel.data()?.creatorId)) {
        return null;
      }
      return { id: reel.id, ...reel.data() };
    }));
    return {
      items: await attachViewerState(candidates.filter(Boolean), uid),
      hasMore: saved.docs.length > limit,
      nextCursor: docs.length ? docs[docs.length - 1].id : null,
    };
  }

  async function getReel(request) {
    const uid = optionalAuth(request);
    const reelId = inputId(request.data?.reelId, "reelId");
    const snap = await reelRef(reelId).get();
    if (!snap.exists) fail("not-found", "Kirari video not found.");
    const reel = snap.data();
    const isOwner = Boolean(uid && reel.creatorId === uid);
    const publiclyVisible = reel.status === "published" &&
      reel.moderationStatus === "approved";
    // Owners must be able to open the canonical link for their own reel to
    // read its real state and appeal a moderation decision. Everyone else
    // only ever sees approved, published content.
    if (!publiclyVisible && !isOwner) fail("not-found", "Kirari video not found.");
    if (!isOwner && await isBlockedPair(uid, reel.creatorId)) {
      fail("not-found", "Kirari video not found.");
    }
    const [enriched] = await attachViewerState([
      { id: snap.id, ...reel },
    ], uid);
    return {
      ...enriched,
      state: kirariState(reel),
      moderationStatus: reel.moderationStatus || "approved",
      moderationReason: typeof reel.moderationReason === "string"
        ? reel.moderationReason : "",
      appealEligible: isOwner && (
        KIRARI_APPEALABLE_MODERATION.has(String(reel.moderationStatus || "")) ||
        reel.status === "rejected"
      ),
    };
  }

  async function getReelsByAudio(request) {
    const uid = optionalAuth(request);
    const audioId = inputId(request.data?.audioId, "audioId");
    const limit = Math.round(clamp(request.data?.limit || 24, 1, 50));
    const snap = await reels().where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .where("audioId", "==", audioId)
      .orderBy("publishedAt", "desc").limit(limit).get();
    const excluded = await excludedCreatorIds(uid);
    const items = snap.docs.map((doc) => ({ id: doc.id, ...doc.data() }))
      .filter((item) => !excluded.has(item.creatorId));
    return { items: await attachViewerState(items, uid) };
  }

  async function getReelsByEntity(request) {
    const uid = optionalAuth(request);
    const entityType = request.data?.entityType;
    if (entityType !== "anime" && entityType !== "character") {
      fail("invalid-argument", "Entity type must be anime or character.");
    }
    let entityId;
    try {
      [entityId] = normalizeEntityIds(
        [request.data?.entityId],
        entityType === "anime" ? "animeId" : "characterId",
        1,
      );
    } catch (error) {
      fail("invalid-argument", error.message);
    }
    if (!entityId) fail("invalid-argument", "Catalog entity id is required.");
    const limit = Math.round(clamp(request.data?.limit || 12, 1, 24));
    const field = entityType === "anime" ? "animeIds" : "characterIds";
    const snap = await reels()
      .where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .where(field, "array-contains", entityId)
      .orderBy("publishedAt", "desc")
      .limit(limit)
      .get();
    const excluded = await excludedCreatorIds(uid);
    const items = snap.docs
      .map((doc) => ({ id: doc.id, ...doc.data() }))
      .filter((item) => !excluded.has(item.creatorId));
    return { items: await attachViewerState(items, uid) };
  }

  async function getComments(request) {
    const uid = optionalAuth(request);
    const reelId = inputString(request.data?.reelId, 128, "reelId");
    const limit = Math.round(clamp(request.data?.limit || 30, 1, 50));
    const ref = reelRef(reelId);
    const reel = await ref.get();
    if (!reel.exists || reel.data()?.status !== "published" || reel.data()?.moderationStatus !== "approved" || await isBlockedPair(uid, reel.data()?.creatorId)) {
      fail("not-found", "Kirari video not found.");
    }
    let query = ref.collection("comments")
      .where("status", "==", "published")
      .orderBy("createdAt", "desc").limit(limit + 1);
    if (request.data?.before) {
      const before = await ref.collection("comments").doc(
        inputId(request.data.before, "before"),
      ).get();
      if (!before.exists || before.data()?.status !== "published") {
        fail("invalid-argument", "The comment cursor is no longer valid.");
      }
      query = query.startAfter(before);
    }
    // Pinned comments must surface even when they are old. The bounded
    // single-field `pinned` query is read on every page so an old pinned
    // comment is never duplicated further down the chronological stream.
    const pinnedSnap = await ref.collection("comments")
      .where("pinned", "==", true)
      .where("status", "==", "published")
      .limit(PINNED_COMMENT_LIMIT)
      .get();
    const pinnedDocs = pinnedSnap.docs
      .sort((left, right) =>
        (right.data()?.pinnedAt?.toMillis?.() || 0) -
        (left.data()?.pinnedAt?.toMillis?.() || 0));
    const pinnedIds = new Set(pinnedDocs.map((doc) => doc.id));
    const snap = await query.get();
    const docs = snap.docs.slice(0, limit);
    const projectedPinned = request.data?.before ? [] : pinnedDocs.slice(0, PINNED_COMMENT_LIMIT);
    const items = await Promise.all(
      [...projectedPinned, ...docs.filter((doc) => !pinnedIds.has(doc.id))]
        .map(async (doc) => {
          const like = uid
            ? await doc.ref.collection("likes").doc(uid).get()
            : null;
          return {
            id: doc.id,
            ...doc.data(),
            viewerLiked: like?.exists === true,
          };
        }),
    );
    return {
      items,
      hasMore: snap.docs.length > limit,
      nextCursor: docs.length ? docs[docs.length - 1].id : null,
    };
  }

  async function refreshTrendingVelocity() {
    const stateRef = db.collection("kirariSystem").doc("velocityRefresh");
    const state = await stateRef.get();
    const cursorId = state.exists ? state.data()?.cursorId : null;
    let cursor = null;
    if (cursorId) {
      const candidate = await reels().doc(cursorId).get();
      if (candidate.exists) cursor = candidate;
    }
    let query = reels()
      .where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .orderBy("publishedAt", "desc")
      .orderBy("__name__", "asc");
    if (cursor) query = query.startAfter(cursor);
    const snapshot = await query.limit(500).get();
    const docs = snapshot.docs || [];
    const now = Date.now();
    for (let offset = 0; offset < docs.length; offset += 450) {
      const batch = db.batch();
      for (const doc of docs.slice(offset, offset + 450)) {
        batch.update(doc.ref, velocityWindowPatch(doc.data() || {}, 0, now));
      }
      await batch.commit();
    }
    await stateRef.set({
      cursorId: docs.length === 500 ? docs[docs.length - 1].id : null,
      refreshedAt: FieldValue.serverTimestamp(),
    }, { merge: true });
    return {
      processed: docs.length,
      hasMore: docs.length === 500,
      refreshedAt: now,
    };
  }

  async function resetRecommendationProfile(request) {
    const uid = auth(request);
    const userRef = db.collection("users").doc(uid);
    let deletedInterests = 0;
    let deletedSeen = 0;

    // Keep explicit user controls (muted creators and not-interested reels).
    // Reset only learned interests and qualified-playback seen history.
    for (const collectionName of ["kirariInterests", "kirariSeen"]) {
      const collection = userRef.collection(collectionName);
      let deleted = 0;
      while (true) {
        const snapshot = await collection.limit(400).get();
        const docs = snapshot.docs || [];
        if (docs.length === 0) break;
        const batch = db.batch();
        for (const doc of docs) batch.delete(doc.ref);
        await batch.commit();
        deleted += docs.length;
        if (docs.length < 400) break;
      }
      if (collectionName === "kirariInterests") deletedInterests = deleted;
      else deletedSeen = deleted;
    }
    await userRef.collection("kirariPlaybackState").doc("active").delete();
    return { ok: true, deletedInterests, deletedSeen };
  }

  async function setCreatorMute(request) {
    const uid = auth(request);
    const creatorId = inputId(request.data?.creatorId, "creatorId");
    if (!creatorId || creatorId === uid) fail("invalid-argument", "Creator id is invalid.");
    const muted = request.data?.muted !== false;
    const ref = db.collection("users").doc(uid).collection("kirariMutedCreators").doc(creatorId);
    if (muted) await ref.set({ creatorId, mutedAt: FieldValue.serverTimestamp() });
    else await ref.delete();
    return { ok: true, muted };
  }

  const APPEAL_REOPEN_MS = 7 * 24 * 60 * 60 * 1000;

  async function submitKirariAppeal(request) {
    const uid = auth(request);
    const reelId = inputId(request.data?.reelId, "reelId");
    const reason = inputString(request.data?.reason || "", 1000, "reason");
    if (!reason) fail("invalid-argument", "An appeal reason is required.");
    const evidenceUrl = request.data?.evidenceUrl == null
      ? null : inputString(request.data.evidenceUrl, 500, "evidenceUrl");
    if (evidenceUrl && !/^https:\/\/\S+$/.test(evidenceUrl)) {
      fail("invalid-argument", "Evidence must be an https URL.");
    }
    const reelSnap = await reelRef(reelId).get();
    if (!reelSnap.exists || reelSnap.data()?.creatorId !== uid) {
      fail("not-found", "Kirari video not found.");
    }
    const reel = reelSnap.data();
    if (!KIRARI_APPEALABLE_MODERATION.has(String(reel.moderationStatus || "")) &&
        reel.status !== "rejected") {
      fail("failed-precondition", "This reel is not eligible for an appeal.");
    }
    const ref = db.collection("kirariAppeals").doc(`${reelId}_${uid}`);
    const snap = await ref.get();
    if (snap.exists) {
      const existing = snap.data();
      if (existing.status === "pending") {
        return { appealId: ref.id, status: "pending", reused: true };
      }
      const resolvedAt = existing.resolvedAt?.toMillis?.() || Number(existing.resolvedAtMs) || 0;
      if (Date.now() - resolvedAt < APPEAL_REOPEN_MS) {
        fail("resource-exhausted", "A resolved appeal can be reopened after seven days.");
      }
    }
    await ref.set({
      reelId, uid, reason, evidenceUrl,
      status: "pending",
      moderationStatusAtSubmission: reel.moderationStatus || null,
      submittedAt: FieldValue.serverTimestamp(),
      resolvedAt: null,
      reviewNote: null,
    }, { merge: true });
    return { appealId: ref.id, status: "pending", reused: false };
  }

  async function getKirariAppealStatus(request) {
    const uid = auth(request);
    const reelId = inputId(request.data?.reelId, "reelId");
    const snap = await db.collection("kirariAppeals").doc(`${reelId}_${uid}`).get();
    if (!snap.exists) return { reelId, status: "none", reviewNote: "" };
    const data = snap.data();
    return {
      reelId,
      status: data.status || "none",
      reviewNote: data.reviewNote || "",
      submittedAt: data.submittedAt || null,
      resolvedAt: data.resolvedAt || null,
    };
  }

  async function resolveKirariAppeal(request) {
    requireModerator(request);
    // Appeal IDs are `<reelId>_<uid>`; Firebase UIDs can contain dots and
    // other characters that the generic reel-ID validator rejects.
    const appealId = inputString(request.data?.appealId, 300, "appealId");
    if (!/^[A-Za-z0-9_.:@-]+$/.test(appealId)) {
      fail("invalid-argument", "appealId contains unsupported characters.");
    }
    const decision = request.data?.decision;
    if (decision !== "approved" && decision !== "rejected") {
      fail("invalid-argument", "Appeal decision must be approved or rejected.");
    }
    const note = inputString(request.data?.note || "", 1000, "note");
    const ref = db.collection("kirariAppeals").doc(appealId);
    const appealResult = await db.runTransaction(async (tx) => {
      const snap = await tx.get(ref);
      if (!snap.exists || snap.data()?.status !== "pending") {
        fail("failed-precondition", "This appeal is not pending.");
      }
      const appeal = snap.data();
      const reel = reelRef(appeal.reelId);
      const queueRef = db.collection("kirariModerationQueue").doc("reel_" + appeal.reelId);
      let restored = false;
      if (decision === "approved") {
        const reelSnap = await tx.get(reel);
        if (!reelSnap.exists) fail("not-found", "The appealed reel no longer exists.");
        const currentStatus = reelSnap.data()?.status;
        if (currentStatus === "deleted") {
          fail("failed-precondition", "Deleted Kirari content cannot be restored by appeal.");
        }
        assertTransition(currentStatus, "published");
        tx.update(reel, {
          status: "published",
          moderationStatus: "approved",
          moderationReason: FieldValue.delete(),
          moderationReviewedBy: request.auth.uid,
          moderationReviewedAt: FieldValue.serverTimestamp(),
          moderationResolutionSource: "appeal",
        });
        restored = true;
      }
      tx.update(ref, {
        status: decision,
        reviewNote: note,
        resolvedAt: FieldValue.serverTimestamp(),
        resolvedBy: request.auth.uid,
      });
      tx.set(queueRef, {
        status: decision === "approved" ? "resolved" : "rejected",
        appealId,
        reviewedAt: FieldValue.serverTimestamp(),
        reviewNote: note,
      }, { merge: true });
      return { reelId: appeal.reelId, restored };
    });
    return { appealId, status: decision, reelId: appealResult.reelId };
  }

  async function getHashtagFeed(request) {
    const uid = optionalAuth(request);
    const hashtag = inputString(request.data?.hashtag, 40, "hashtag").replace(/^#/, "").toLowerCase();
    if (!hashtag) fail("invalid-argument", "Hashtag is required.");
    const limit = Math.round(clamp(request.data?.limit || KIRARI.feedPageSize, 1, 12));
    let query = reels().where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .where("hashtags", "array-contains", hashtag)
      .orderBy("rankingScore", "desc").orderBy("publishedAt", "desc");
    if (request.data?.before) {
      const before = await reels().doc(inputId(request.data.before, "before")).get();
      if (!before.exists || before.data()?.status !== "published" ||
          before.data()?.moderationStatus !== "approved" ||
          !(before.data()?.hashtags || []).includes(hashtag)) {
        fail("invalid-argument", "The hashtag cursor is no longer valid.");
      }
      query = query.startAfter(before);
    }
    const snap = await query.limit(limit + 1).get();
    const excluded = await excludedCreatorIds(uid);
    const docs = snap.docs.slice(0, limit);
    const items = docs.map((doc) => ({ id: doc.id, ...doc.data() }))
      .filter((item) => !excluded.has(item.creatorId));
    // Related-tag and catalog aggregates are derived from the same approved
    // population as the feed, with an explicit bounded scan window.
    const contextSnap = await reels()
      .where("status", "==", "published")
      .where("moderationStatus", "==", "approved")
      .where("hashtags", "array-contains", hashtag)
      .orderBy("rankingScore", "desc").orderBy("publishedAt", "desc")
      .limit(KIRARI.hashtagContextScan + 1).get();
    const contextDocs = contextSnap.docs || [];
    return {
      items: await attachViewerState(items, uid),
      hasMore: snap.docs.length > limit,
      nextCursor: docs.length ? docs[docs.length - 1].id : null,
      context: hashtagContextFromReels(
        contextDocs.slice(0, KIRARI.hashtagContextScan).map((doc) => doc.data()),
        hashtag,
        contextDocs.length,
      ),
    };
  }

  async function getFeed(request) {
    const uid = optionalAuth(request);
    const type = request.data?.type || "forYou";
    if (!["forYou", "following", "trending"].includes(type)) {
      fail("invalid-argument", "Unknown Kirari feed.");
    }
    const limit = Math.round(clamp(request.data?.limit || KIRARI.feedPageSize, 1, 12));
    const cursorValue = request.data?.scanAfterId || request.data?.afterId || null;
    const cursorId = cursorValue ? inputId(cursorValue, "scanAfterId") : null;
    // Following is a relationship feed; guests get the public discovery feeds.
    if (type === "following" && !uid) {
      return { items: [], hasMore: false, nextCursor: null };
    }
    const emptySnapshot = { exists: false, docs: [], data: () => ({}) };
    const userRef = uid ? db.collection("users").doc(uid) : null;
    const [profileSnap, blockedByA, blockedByB, blockedByLegacy, interests, follows, muted, notInterested] =
      uid ? await Promise.all([
        userRef.get(),
        db.collection("friendships").where("userA", "==", uid).limit(1000).get(),
        db.collection("friendships").where("userB", "==", uid).limit(1000).get(),
        db.collection("friendships").where("userIds", "array-contains", uid).limit(1000).get(),
        userRef.collection("kirariInterests")
          .orderBy("signalCount", "desc").limit(500).get(),
        db.collection("respects").where("fromUserId", "==", uid).limit(1000).get(),
        userRef.collection("kirariMutedCreators").limit(1000).get(),
        userRef.collection("kirariNotInterested").limit(1000).get(),
      ]) : Array(8).fill(emptySnapshot);

    // Never silently truncate a privacy or relationship source: doing so can
    // expose blocked/muted creators or omit followed creators from the feed.
    // Learned interests are intentionally capped to the 500 most frequently
    // signalled keys; unlike privacy relationships, this is a safe ranker cap.
    const boundedSources = [
      [blockedByA, 1000], [blockedByB, 1000], [blockedByLegacy, 1000],
      [follows, 1000], [muted, 1000], [notInterested, 1000],
    ];
    if (boundedSources.some(([snap, cap]) => (snap.docs || []).length >= cap)) {
      fail("resource-exhausted",
        "Your Kirari feed relationships exceed the safe query window. Please retry after your account data is compacted.");
    }

    const profile = profileSnap.data() || {};
    const blockedDocs = [
      ...(blockedByA.docs || []), ...(blockedByB.docs || []), ...(blockedByLegacy.docs || []),
    ];
    const blockedIds = new Set(blockedDocs
      .filter((doc) => doc.data()?.status === "blocked")
      .flatMap((doc) => {
        const data = doc.data() || {};
        return (data.userIds || [data.userA, data.userB]).filter((id) => id && id !== uid);
      }));
    const mutedIds = new Set((muted.docs || []).map((doc) => doc.id));
    const notInterestedIds = new Set((notInterested.docs || []).map((doc) => doc.id));
    const creatorIds = new Set((follows.docs || [])
      .filter((doc) => Number(doc.data()?.value || 0) >= 5)
      .map((doc) => doc.data()?.toUserId).filter(Boolean));
    // Following is queried by creator in Firestore-sized chunks. A single
    // global ranking scan followed by a client-side creator filter can starve
    // this feed when followed creators are sparse in the global population.
    if (type === "following") {
      const followedIds = [...creatorIds].sort();
      const chunks = [];
      for (let index = 0; index < followedIds.length; index += 30) {
        chunks.push(followedIds.slice(index, index + 30));
      }
      if (chunks.length === 0) {
        return { items: [], hasMore: false, nextCursor: null };
      }

      const cursorSnap = cursorId ? await reels().doc(cursorId).get() : null;
      const candidates = [];
      const scanPageSize = 100;
      const maxScanPerChunk = 1000;
      for (const creatorChunk of chunks) {
        let streamQuery = reels()
          .where("creatorId", "in", creatorChunk)
          .where("status", "==", "published")
          .where("moderationStatus", "==", "approved")
          // Following is a social timeline: followed creators are selected
          // from the relationship graph and their posts are ordered by
          // publication time, not by the For You recommendation score.
          .orderBy("publishedAt", "desc")
          .orderBy("__name__", "asc");
        let streamCursor = cursorSnap?.exists ? cursorSnap : null;
        let scanned = 0;
        let exhausted = false;
        let acceptedCount = 0;
        while (!exhausted && scanned < maxScanPerChunk &&
            acceptedCount < limit + 1) {
          const requestSize = Math.min(scanPageSize, maxScanPerChunk - scanned);
          let pageQuery = streamQuery;
          if (streamCursor) pageQuery = pageQuery.startAfter(streamCursor);
          const batch = await pageQuery.limit(requestSize).get();
          const docs = batch.docs || [];
          if (docs.length === 0) {
            exhausted = true;
            break;
          }
          for (const doc of docs) {
            scanned += 1;
            streamCursor = doc;
            const item = { id: doc.id, ...doc.data() };
            if (blockedIds.has(item.creatorId) || mutedIds.has(item.creatorId) ||
                notInterestedIds.has(item.id) || item.creatorId === uid) continue;
            candidates.push(item);
            acceptedCount += 1;
            if (acceptedCount >= limit + 1) break;
          }
          if (acceptedCount >= limit + 1) break;
          exhausted = docs.length < requestSize;
        }
        // Never claim a complete page if a heavily filtered stream exceeded
        // the bounded scan window. The client can retry after data is compacted.
        if (!exhausted && scanned >= maxScanPerChunk &&
            acceptedCount < limit + 1) {
          fail("resource-exhausted",
            "The Following feed is too large to scan safely. Please retry.");
        }
      }

      candidates.sort((a, b) =>
        ((b.publishedAt?.toMillis?.() ?? Number(b.publishedAt) ?? 0) -
          (a.publishedAt?.toMillis?.() ?? Number(a.publishedAt) ?? 0)) ||
        a.id.localeCompare(b.id));
      const hasMore = candidates.length > limit;
      const page = candidates.slice(0, limit);
      const last = page[page.length - 1];
      return {
        items: await attachViewerState(page.map((item) => ({
          ...item, rankingScore: Number(item.rankingScore) || 0,
        })), uid),
        hasMore,
        nextCursor: last ? {
          cursorVersion: 3,
          scanAfterId: last.id,
          afterId: last.id,
        } : null,
      };
    }

    const interestDocs = interests.docs || [];
    const interestWeights = Object.fromEntries(interestDocs.map((doc) => [
      doc.id, clamp(Number(doc.data()?.score) || 0, 0, 5),
    ]));
    const negativeInterestWeights = Object.fromEntries(interestDocs.map((doc) => [
      doc.id, clamp(Number(doc.data()?.negativeScore) || 0, 0, 5),
    ]));
    const interestIds = [...new Set([
      ...interestDocs.map((doc) => doc.id),
      ...(Array.isArray(profile.favoriteAnimeIds)
        ? profile.favoriteAnimeIds.slice(0, 500).flatMap((id) => [id, `anime:${id}`])
        : []),
    ])];
    // Profile visits are recorded server-side as `creator:<uid>` interest
    // markers. They influence relevance without turning a visit into a
    // Follow relationship.
    const visitedCreatorIds = interestIds
      .filter((id) => id.startsWith("creator:"))
      .map((id) => id.slice("creator:".length));
    const contentInterestIds = interestIds.filter((id) => !id.startsWith("creator:"));

    // Scan the indexed candidate stream in bounded chunks. Privacy, mute,
    // not-interested and following filters are applied before a page is
    // selected, so a blocked-heavy first window cannot starve the feed.
    // The opaque scan cursor advances by the last scanned document, not by a
    // locally re-ranked item, preventing duplicates and gaps between pages.
    let query = reels().where("status", "==", "published")
      .where("moderationStatus", "==", "approved");
    if (type === "trending") {
      // The scheduled rollup zeros scores once every 24-hour bucket expires;
      // this filter prevents expired velocity from entering Trending.
      query = query.where("velocityScore", ">", 0);
    }
    query = query
      .orderBy(type === "trending" ? "velocityScore" : "rankingScore", "desc")
      .orderBy("publishedAt", "desc").orderBy("__name__", "asc");
    if (cursorId) {
      const cursorSnap = await reels().doc(cursorId).get();
      if (cursorSnap.exists) query = query.startAfter(cursorSnap);
    }

    const now = Date.now();
    const profileData = {
      interests: contentInterestIds,
      interestWeights,
      negativeInterestWeights,
      creatorIds: [...creatorIds, ...visitedCreatorIds],
    };
    const accepted = [];
    let scanAfterId = cursorId || null;
    let exhausted = false;
    let stoppedWithMore = false;
    let scanned = 0;
    const scanPageSize = 100;
    // Operators may raise the bounded scan window, but never beyond the
    // envelope the feed contract was tested against.
    const maxScan = Math.round(clamp(feedScanLimit, KIRARI.feedScanLimit, KIRARI.maxFeedScanLimit));

    while (scanned < maxScan && !exhausted) {
      const requestSize = Math.min(scanPageSize, maxScan - scanned);
      const batch = await query.limit(requestSize).get();
      const docs = batch.docs || [];
      if (docs.length === 0) {
        exhausted = true;
        break;
      }
      const candidates = docs.map((doc) => ({ doc, item: { id: doc.id, ...doc.data() } }))
        .filter(({ item }) => !blockedIds.has(item.creatorId) &&
          !mutedIds.has(item.creatorId) && !notInterestedIds.has(item.id) &&
          item.creatorId !== uid &&
          (type !== "following" || creatorIds.has(item.creatorId)));
      const seenIds = new Set();
      if (type === "forYou" && uid && candidates.length) {
        const seenSnaps = await Promise.all(candidates.map(({ item }) =>
          userRef.collection("kirariSeen").doc(item.id).get()));
        for (const seen of seenSnaps) {
          if (isKirariSeenActive(seen, now)) seenIds.add(seen.id);
        }
      }
      let stopScanning = false;
      let processedInBatch = 0;
      for (const { doc, item } of docs.map((doc) => ({
        doc, item: { id: doc.id, ...doc.data() },
      }))) {
        scanAfterId = doc.id;
        scanned += 1;
        processedInBatch += 1;
        if (!blockedIds.has(item.creatorId) && !mutedIds.has(item.creatorId) &&
            !notInterestedIds.has(item.id) && item.creatorId !== uid &&
            (type !== "following" || creatorIds.has(item.creatorId)) &&
            !(type === "forYou" && seenIds.has(item.id))) {
          if (type === "forYou") {
            const tags = [
              ...(item.hashtags || []), ...(item.animeIds || []),
              ...(item.characterIds || []), item.animeId, item.audioId,
              ...recommendationSignalKeys(item).filter((key) => !key.startsWith("creator:")),
            ].filter(Boolean);
            const relevant = profileData.creatorIds.includes(item.creatorId) ||
              tags.some((tag) => {
                const positive = Number(interestWeights[tag]) || 0;
                const negative = Number(negativeInterestWeights[tag]) || 0;
                const legacyWeight = contentInterestIds.includes(tag) &&
                  positive === 0 && negative === 0 ? 2 : 0;
                return Math.max(positive, legacyWeight) > negative;
              });
            accepted.push({
              ...item, _relevant: relevant, _rank: rankKirari(item, profileData, now),
            });
          } else {
            const rank = type === "trending"
              ? trendingScore(item, now)
              : clamp(item.rankingScore, 0, 100);
            // Legacy/stale velocity scores may remain indexed until the next
            // Worker refresh page reaches them. Never surface a zero-window
            // item as Trending while that bounded refresh is in progress.
            if (type !== "trending" || rank > 0) {
              accepted.push({ ...item, _rank: rank });
            }
          }
          const enough = type === "forYou"
            ? diversifyKirari(
              accepted.sort((a, b) => b._rank - a._rank || a.id.localeCompare(b.id)),
              limit, KIRARI.explorationRatio,
            ).length >= limit
            : accepted.length >= limit;
          if (enough) {
            stopScanning = true;
            const peek = await query.startAfter(doc).limit(1).get();
            stoppedWithMore = (peek.docs || []).length > 0;
            break;
          }
        }
      }
      if (stopScanning) break;
      exhausted = docs.length < requestSize;
      query = query.startAfter(docs[docs.length - 1]);
      if (scanned >= maxScan) break;
    }

    let items = accepted;
    if (type === "forYou") {
      items = diversifyKirari(
        items.sort((a, b) => b._rank - a._rank || a.id.localeCompare(b.id)),
        limit + 1,
        KIRARI.explorationRatio,
      );
    } else {
      items.sort((a, b) => b._rank - a._rank || a.id.localeCompare(b.id));
    }

    const hasMore = stoppedWithMore || (!exhausted && scanned >= maxScan);
    const page = items.slice(0, limit).map(({ _rank, _relevant, ...item }) => ({
      ...item, rankingScore: _rank ?? item.rankingScore ?? 0,
    }));
    return {
      items: await attachViewerState(page, uid),
      hasMore,
      nextCursor: scanAfterId ? {
        cursorVersion: 2,
        scanAfterId,
        afterId: scanAfterId,
      } : null,
    };
  }

  return {
    startUpload, finalizeUpload, retryProcessing, cancelUpload, deleteReel, action, addComment, commentAction,
    startPlayback, recordPlayback, getFeed, getHashtagFeed, getAudioLibrary, getAudioTrack, reportAudioTrack, publishAudioTrack, getComments, getReelsByAudio, getReelsByEntity, getCreatorReels, getCreatorAnalytics, getSavedReels, getReel, reviewContent, getModerationQueue, setCreatorMute, setProcessingState,
    resetRecommendationProfile,
    refreshTrendingVelocity,
    reviewAudioTrack,
    submitKirariAppeal: submitKirariAppeal,
    getKirariAppealStatus: getKirariAppealStatus,
    resolveKirariAppeal: resolveKirariAppeal,
  };
}

module.exports = {
  KIRARI, KIRARI_PUBLIC_READS, TRANSITIONS, transitionStatus, normalizeTags, normalizeEditSettings,
  normalizeEntityIds, normalizeMentions, normalizeCatalogMetadata, rankKirari,
  normalizeKirariStickerKey, KIRARI_STICKER_KEYS, KIRARI_APPEALABLE_MODERATION,
  isFeedCursorAfter, isKirariSeenActive, shouldCountEarlySkip, calculateVerifiedPlayback, diversifyKirari,
  trendingScore, velocityWindowPatch, kirariState, hashtagContextFromReels, createKirariDomain,
};
