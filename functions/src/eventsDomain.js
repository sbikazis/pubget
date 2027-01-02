"use strict";

// Events domain (Events Rebirth Prompt 3).
//
// Independent of group-chat internals: chat activity is posted through
// postEventChatActivity as type "event" system cards. Notifications use the
// existing notification builder. Group permissions reuse ROLE_PERMISSIONS.

const { ROLE_PERMISSIONS, normalizeRole } = require("./groupsDomain");
const { hasPermission } = require("./pubgetRanks");
const catalog = require("./gameCatalog");

const MAX_DURATION_MS = 7 * 24 * 60 * 60 * 1000;
const MIN_DURATION_MS = 60 * 60 * 1000;
const TITLE_MAX = 80;
const DESCRIPTION_MAX = 500;
const OPTION_MAX = 10;
const OPTION_MIN = 2;
const POLL_OPTION_MAX = 7;
const EVENT_REACTIONS = Object.freeze(["like", "dislike"]);
const TEXT_MAX = 1000;
const EVENT_ID_MAX = 128;
// Mirrors the report dialog reasons in the Flutter client (chat_action_sheets).
const REPORT_EVENT_CATEGORIES = new Set([
  "inappropriate", "spam", "copyright", "harassment", "other",
]);

const EVENT_TYPES = [
  "poll", "comparison", "theory", "challenge", "ranking", "question",
  "prediction", "quiz", "imageComparison", "characterComparison",
  "animeComparison", "openDiscussion",
];

const STATUSES = [
  "DRAFT", "ACTIVE", "ENDED", "ARCHIVED", "DELETED",
];

const TRANSITIONS = {
  DRAFT: new Set(["ACTIVE", "DELETED"]),
  ACTIVE: new Set(["ENDED"]),
  ENDED: new Set(["ARCHIVED"]),
  ARCHIVED: new Set(),
  DELETED: new Set(),
};

const EVENT_SCOPES = Object.freeze(["group", "multiGroup", "global"]);
const LEGACY_TYPE_ALIASES = Object.freeze({
  multipleChoice: "question",
  versus: "comparison",
});
const LEGACY_STATUS_ALIASES = Object.freeze({
  draft: "DRAFT",
  scheduled: "ACTIVE",
  active: "ACTIVE",
  ended: "ENDED",
  archived: "ARCHIVED",
  cancelled: "DELETED",
});

const TEMPLATES = {
  animeBattle: { type: "versus", title: "Anime Battle" },
  bestCharacter: { type: "characterComparison", title: "Best Character" },
  theoryNight: { type: "theory", title: "Theory Night" },
  emojiChallenge: { type: "challenge", title: "Emoji Challenge" },
  guessCharacter: { type: "quiz", title: "Guess the Character" },
};

const CHALLENGE_KINDS = Object.freeze([
  "finish_game",
  "publish_edit",
  "create_group",
  "participate_event",
  "self_report",
]);

const CHALLENGE_EVIDENCE = Object.freeze({
  finish_game: { achievementId: "community_milestone" },
  publish_edit: { achievementId: "first_edit" },
  create_group: { achievementId: "first_group" },
});

const IMAGE_MIME_TYPES = Object.freeze([
  "image/jpeg", "image/png", "image/webp", "image/gif",
]);

const COMPARISON_TYPES = Object.freeze([
  "comparison",
  "imageComparison", "characterComparison", "animeComparison",
]);

function validString(value, max) {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= max;
}

function normalizeEventType(value) {
  const type = typeof value === "string" ? value.trim() : "";
  return LEGACY_TYPE_ALIASES[type] || type;
}

function normalizeEventStatus(value) {
  const status = typeof value === "string" ? value.trim() : "";
  return LEGACY_STATUS_ALIASES[status] || status;
}

function normalizeScope(input) {
  const value = typeof input === "string" ? input.trim() : "";
  if (value === "MULTI_GROUP" || value === "multi_group") return "multiGroup";
  if (value === "GLOBAL") return "global";
  if (value === "GROUP") return "group";
  return EVENT_SCOPES.includes(value) ? value : "";
}

function utcDayKey(now = new Date()) {
  return now.toISOString().slice(0, 10);
}

function eventCreationLimitRef(db, uid, now = new Date()) {
  return db.collection("event_creation_limits")
    .doc(`${uid}_${utcDayKey(now)}`);
}

const { enqueueModerationCase } = require("./moderationQueue");

function requireAuth(request, HttpsError) {
  if (!request || !request.auth || !validString(request.auth.uid, 128)) {
    throw new HttpsError("unauthenticated", "Authentication is required.");
  }
  return request.auth.uid;
}

function eventRef(db, eventId) {
  return db.collection("events").doc(eventId);
}

function participantRef(db, eventId, uid) {
  return eventRef(db, eventId).collection("participants").doc(uid);
}

function responseRef(db, eventId, uid) {
  return eventRef(db, eventId).collection("responses").doc(uid);
}

function groupRef(db, groupId) {
  return db.collection("groups").doc(groupId);
}

function memberRef(db, groupId, uid) {
  return groupRef(db, groupId).collection("members").doc(uid);
}

function roleRef(db, groupId, role) {
  return groupRef(db, groupId).collection("roles").doc(role);
}

function assertTransition(from, to, HttpsError) {
  const canonicalFrom = normalizeEventStatus(from);
  const canonicalTo = normalizeEventStatus(to);
  if (!STATUSES.includes(canonicalFrom) || !STATUSES.includes(canonicalTo) ||
      !TRANSITIONS[canonicalFrom].has(canonicalTo)) {
    throw new HttpsError(
      "failed-precondition",
      `Cannot move an event from ${from} to ${to}.`,
    );
  }
}

function dateOf(value) {
  if (!value) return null;
  if (value instanceof Date) return value;
  if (typeof value.toDate === "function") return value.toDate();
  if (typeof value === "string" || typeof value === "number") {
    const parsed = new Date(value);
    if (!Number.isNaN(parsed.getTime())) return parsed;
  }
  return null;
}

function assertDuration(startAt, endAt, HttpsError) {
  const start = dateOf(startAt);
  const end = dateOf(endAt);
  if (!start || !end || Number.isNaN(start.getTime()) || Number.isNaN(end.getTime())) {
    throw new HttpsError("invalid-argument", "Start and end times are required.");
  }
  if (end.getTime() <= start.getTime()) {
    throw new HttpsError("invalid-argument", "End time must be after start time.");
  }
  if (end.getTime() - start.getTime() < MIN_DURATION_MS) {
    throw new HttpsError("invalid-argument", "Events must last at least one hour.");
  }
  if (end.getTime() - start.getTime() > MAX_DURATION_MS) {
    throw new HttpsError("invalid-argument", "Events cannot last longer than 7 days.");
  }
  return { start, end };
}

function normalizeOptions(raw, { min = OPTION_MIN, max = OPTION_MAX } = {}) {
  if (!Array.isArray(raw) || raw.length < min || raw.length > max) return null;
  const options = [];
  const seen = new Set();
  for (let index = 0; index < raw.length; index += 1) {
    const item = raw[index];
    let id;
    let label;
    let imageUrl = "";
    if (typeof item === "string") {
      label = item.trim();
      id = `opt-${index + 1}`;
    } else if (item && typeof item === "object") {
      label = typeof item.label === "string" ? item.label.trim()
        : (typeof item.name === "string" ? item.name.trim() : "");
      id = validString(item.id, 64) ? item.id.trim() : `opt-${index + 1}`;
      imageUrl = typeof item.imageUrl === "string" ? item.imageUrl.trim() : "";
      if (imageUrl.length > 1024) return null;
    } else {
      return null;
    }
    if (!label || label.length > 80 || seen.has(id)) return null;
    seen.add(id);
    options.push({ id, label, imageUrl });
  }
  return options;
}

function optionIds(options) {
  return new Set(options.map((item) => item.id));
}

function validateQuiz(questions) {
  if (!Array.isArray(questions) || questions.length < 1 || questions.length > 20) {
    return null;
  }
  const normalized = [];
  for (let index = 0; index < questions.length; index += 1) {
    const question = questions[index];
    if (!question || !validString(question.prompt, 200)) return null;
    const options = normalizeOptions(question.options, { min: 2, max: 6 });
    if (!options) return null;
    const correctId = typeof question.correctOptionId === "string"
      ? question.correctOptionId
      : (options[Number.isInteger(question.correctIndex) ? question.correctIndex : 0] || {}).id;
    if (!optionIds(options).has(correctId)) return null;
    const seconds = Number.isInteger(question.seconds) ? question.seconds : 0;
    if (seconds !== 0 && (seconds < 5 || seconds > 600)) return null;
    normalized.push({
      id: validString(question.id, 64) ? question.id.trim() : `q-${index + 1}`,
      prompt: question.prompt.trim(),
      options,
      correctOptionId: correctId,
      seconds,
    });
  }
  return normalized;
}

/// Per-question deadlines are owned by the server. A question's window ends
/// `seconds` after the previous one, starting at the event's `startAt`.
/// Questions without a configured `seconds` value have no individual deadline.
function quizQuestionDeadlines(configuration, start) {
  const questions = Array.isArray(configuration && configuration.questions)
    ? configuration.questions
    : [];
  const anchor = dateOf(start);
  if (!anchor) return [];
  let offset = 0;
  return questions.map((question) => {
    const seconds = Number.isInteger(question && question.seconds)
      ? question.seconds
      : 0;
    if (seconds <= 0) return null;
    offset += seconds;
    return anchor.getTime() + offset * 1000;
  });
}

function filterExpiredQuizAnswers(payload, configuration, start, now = Date.now()) {
  const deadlines = quizQuestionDeadlines(configuration, start);
  if (!deadlines.length) return payload;
  const questions = Array.isArray(configuration && configuration.questions)
    ? configuration.questions
    : [];
  const source = payload && typeof payload === "object" && payload.answers &&
    typeof payload.answers === "object"
    ? payload.answers
    : {};
  const answers = {};
  questions.forEach((question, index) => {
    const deadline = deadlines[index];
    if (deadline != null && deadline <= now) return;
    if (Object.prototype.hasOwnProperty.call(source, question.id)) {
      answers[question.id] = source[question.id];
    }
  });
  return {
    ...(payload && typeof payload === "object" ? payload : {}),
    answers,
  };
}

function pickCriterion(input) {
  const value = input.criterion || input.question || input.prompt || input.title;
  return validString(value, 200) ? value.trim() : "";
}

function validHttpsImageUrl(url) {
  if (typeof url !== "string" || url.trim().length < 12 || url.trim().length > 1024) {
    return false;
  }
  try {
    const parsed = new URL(url.trim());
    return parsed.protocol === "https:" &&
      !parsed.username &&
      !parsed.password &&
      Boolean(parsed.hostname);
  } catch (_) {
    return false;
  }
}

function validEventImageReference(value) {
  if (validHttpsImageUrl(value)) return true;
  if (typeof value !== "string") return false;
  return /^(images\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,80}\.[a-z0-9]{2,5}|groups\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,80}\.[a-z0-9]{2,5})$/.test(value);
}

function extractMediaKeys(value, keys = new Set()) {
  if (!value || typeof value !== "object") return [...keys];
  if (Array.isArray(value)) {
    for (const item of value) extractMediaKeys(item, keys);
    return [...keys];
  }
  for (const [field, item] of Object.entries(value)) {
    if (field === "imageUrl" && typeof item === "string" &&
        /^(images|groups)\//.test(item) && validEventImageReference(item)) {
      keys.add(item);
    } else if (item && typeof item === "object") {
      extractMediaKeys(item, keys);
    }
  }
  return [...keys];
}

function candidateList(input) {
  return input.candidates || input.options || input.items;
}

function validateCharacterComparison(input) {
  const criterion = pickCriterion(input);
  const raw = candidateList(input);
  if (!criterion || !Array.isArray(raw) || raw.length < OPTION_MIN || raw.length > OPTION_MAX) {
    return null;
  }
  const options = [];
  const seen = new Set();
  for (const item of raw) {
    let characterId = "";
    if (typeof item === "string") characterId = item.trim();
    else if (item && typeof item === "object") {
      characterId = validString(item.characterId, 64) ? item.characterId.trim()
        : (validString(item.id, 64) ? item.id.trim() : "");
    }
    const character = catalog.characterById(characterId);
    if (!character || seen.has(character.id)) return null;
    seen.add(character.id);
    options.push({
      id: character.id,
      label: character.name,
      characterId: character.id,
      animeId: character.animeId,
      animeTitle: character.animeTitle,
    });
  }
  return {
    allowMultiple: false,
    allowUpdate: input.allowUpdate === true,
    question: criterion,
    criterion,
    comparisonType: "character",
    options,
    candidates: options.map((item) => ({
      characterId: item.characterId,
      animeId: item.animeId,
    })),
    maxSelections: 1,
  };
}

function validateAnimeComparison(input) {
  const criterion = pickCriterion(input);
  const raw = candidateList(input);
  if (!criterion || !Array.isArray(raw) || raw.length < OPTION_MIN || raw.length > OPTION_MAX) {
    return null;
  }
  const options = [];
  const seen = new Set();
  for (const item of raw) {
    let animeId = "";
    if (typeof item === "string") animeId = item.trim();
    else if (item && typeof item === "object") {
      animeId = validString(item.animeId, 64) ? item.animeId.trim()
        : (validString(item.id, 64) ? item.id.trim() : "");
    }
    const anime = catalog.byAnimeId(animeId);
    if (!anime || seen.has(anime.id)) return null;
    seen.add(anime.id);
    options.push({
      id: anime.id,
      label: anime.title,
      animeId: anime.id,
    });
  }
  return {
    allowMultiple: false,
    allowUpdate: input.allowUpdate === true,
    question: criterion,
    criterion,
    comparisonType: "anime",
    options,
    candidates: options.map((item) => ({ animeId: item.animeId })),
    maxSelections: 1,
  };
}

function validateImageComparison(input) {
  const criterion = pickCriterion(input);
  const raw = candidateList(input);
  if (!criterion || !Array.isArray(raw) || raw.length < OPTION_MIN || raw.length > OPTION_MAX) {
    return null;
  }
  const options = [];
  const seenUrls = new Set();
  for (let index = 0; index < raw.length; index += 1) {
    const item = raw[index];
    if (!item || typeof item !== "object") return null;
    const imageUrl = typeof item.imageUrl === "string" ? item.imageUrl.trim() : "";
    const mimeType = typeof item.mimeType === "string" ? item.mimeType.trim().toLowerCase() : "";
    const license = typeof item.license === "string" ? item.license.trim() : "";
    const attribution = typeof item.attribution === "string" ? item.attribution.trim() : "";
    const label = validString(item.label || item.caption, 80)
      ? (item.label || item.caption).trim()
      : `Image ${index + 1}`;
    if (!validHttpsImageUrl(imageUrl) ||
        !IMAGE_MIME_TYPES.includes(mimeType) ||
        !validString(license, 80) ||
        !validString(attribution, 200) ||
        seenUrls.has(imageUrl)) {
      return null;
    }
    seenUrls.add(imageUrl);
    const id = validString(item.id, 64) ? item.id.trim() : `img-${index + 1}`;
    if (options.some((option) => option.id === id)) return null;
    options.push({
      id,
      label,
      imageUrl,
      mimeType,
      license,
      attribution,
    });
  }
  return {
    allowMultiple: false,
    allowUpdate: input.allowUpdate === true,
    question: criterion,
    criterion,
    comparisonType: "image",
    options,
    candidates: options.map((item) => ({
      id: item.id,
      imageUrl: item.imageUrl,
      mimeType: item.mimeType,
      license: item.license,
      attribution: item.attribution,
    })),
    maxSelections: 1,
  };
}

function validateChallenge(input) {
  const prompt = validString(input.prompt || input.question, 200)
    ? (input.prompt || input.question).trim()
    : "";
  if (!prompt) return null;
  const challengeKind = validString(input.challengeKind, 40)
    ? input.challengeKind.trim()
    : "self_report";
  if (!CHALLENGE_KINDS.includes(challengeKind)) return null;
  let targetEventId = "";
  if (challengeKind === "participate_event") {
    if (!validString(input.targetEventId, EVENT_ID_MAX)) return null;
    targetEventId = input.targetEventId.trim();
  }
  return {
    allowMultiple: false,
    allowUpdate: input.allowUpdate === true,
    prompt,
    challengeKind,
    targetEventId,
    verification: challengeKind === "self_report" ? "self_reported" : "server",
    completionRule: typeof input.completionRule === "string"
      ? input.completionRule.trim().slice(0, 200)
      : "",
    allowVoting: false,
  };
}

function extractAnimeIds(configuration) {
  const ids = new Set();
  if (configuration && configuration.anime &&
      validString(configuration.anime.animeId, 64)) {
    ids.add(configuration.anime.animeId);
  }
  if (!configuration || !configuration.options) return [...ids];
  for (const option of configuration.options) {
    if (option.animeId) ids.add(option.animeId);
  }
  if (configuration.candidates) {
    for (const candidate of configuration.candidates) {
      if (candidate.animeId) ids.add(candidate.animeId);
    }
  }
  return [...ids];
}

function validateConfiguration(type, raw) {
  const input = raw && typeof raw === "object" ? raw : {};
  const allowMultiple = input.allowMultiple === true;
  const allowUpdate = input.allowUpdate === true;
  const base = { allowMultiple, allowUpdate };
  if (type === "quiz") {
    const questions = validateQuiz(input.questions);
    if (!questions) return null;
    return { ...base, allowUpdate: false, questions };
  }
  if (type === "characterComparison") return validateCharacterComparison(input);
  if (type === "animeComparison") return validateAnimeComparison(input);
  if (type === "imageComparison") return validateImageComparison(input);
  if (type === "challenge") return validateChallenge(input);
  if (type === "theory" || type === "openDiscussion") {
    const prompt = validString(input.prompt || input.question, 200)
      ? (input.prompt || input.question).trim()
      : "";
    if (type === "openDiscussion" && !prompt) return null;
    let anime = null;
    if (validString(input.anime && input.anime.animeId, 64)) {
      const animeTitle = validString(input.anime.title, 160)
        ? input.anime.title.trim()
        : "";
      const animeImage = typeof input.anime.imageUrl === "string"
        ? input.anime.imageUrl.trim()
        : "";
      if (!animeTitle || (animeImage && !validHttpsImageUrl(animeImage))) {
        return null;
      }
      anime = {
        animeId: input.anime.animeId.trim(),
        title: animeTitle,
        imageUrl: animeImage.slice(0, 1024),
      };
    }
    return {
      ...base,
      prompt,
      anime,
      allowVoting: input.allowVoting === true,
      completionRule: typeof input.completionRule === "string"
        ? input.completionRule.trim().slice(0, 200)
        : "",
    };
  }
  const question = validString(input.question || input.prompt || input.title, 200)
    ? (input.question || input.prompt || input.title).trim()
    : "";
  const source = input.options || input.candidates || input.items;
  const min = type === "comparison" ? 2 : OPTION_MIN;
  const max = type === "poll" ? POLL_OPTION_MAX : OPTION_MAX;
  const options = normalizeOptions(source, { min, max });
  if (!question || !options) return null;
  // Master Spec §14.7: Poll option images are optional. When supplied,
  // normalizeOptions has already validated the reference; text-only options
  // remain valid and must not be rejected by the server.
  let maxSelections = 1;
  if (type === "poll" && allowMultiple) maxSelections = options.length;
  if (type === "question") {
    maxSelections = Number.isInteger(input.maxSelections) ? input.maxSelections : 1;
    if (maxSelections < 1 || maxSelections > options.length) return null;
  }
  return { ...base, question, options, maxSelections };
}

function validateResponse(type, configuration, data) {
  const payload = data && typeof data === "object" ? data : {};
  if (type === "quiz") {
    const answers = payload.answers && typeof payload.answers === "object"
      ? payload.answers
      : {};
    const next = {};
    for (const question of configuration.questions) {
      const chosen = answers[question.id];
      if (chosen === undefined || chosen === null || chosen === "") continue;
      if (!validString(chosen, 64) || !optionIds(question.options).has(chosen)) {
        return null;
      }
      next[question.id] = chosen;
    }
    return { answers: next };
  }
  if (type === "challenge") {
    const text = typeof payload.text === "string" ? payload.text.trim().slice(0, TEXT_MAX) : "";
    return {
      text,
      challengeKind: configuration.challengeKind || "self_report",
    };
  }
  if (type === "theory") {
    const stance = payload.stance === "agree" || payload.stance === "disagree"
      ? payload.stance
      : null;
    if (!stance) return null;
    const text = typeof payload.text === "string" &&
      payload.text.trim().length > 0 && payload.text.trim().length <= TEXT_MAX
      ? payload.text.trim()
      : "";
    return text ? { stance, text } : { stance };
  }
  if (type === "openDiscussion") {
    if (!validString(payload.text, TEXT_MAX)) return null;
    return { text: payload.text.trim() };
  }
  if (type === "ranking") {
    const ranked = Array.isArray(payload.rankedIds) ? payload.rankedIds : [];
    const expected = configuration.options.map((item) => item.id);
    if (ranked.length !== expected.length) return null;
    const seen = new Set();
    for (const id of ranked) {
      if (!expected.includes(id) || seen.has(id)) return null;
      seen.add(id);
    }
    return { rankedIds: ranked };
  }
  const ids = Array.isArray(payload.optionIds)
    ? payload.optionIds
    : (payload.optionId ? [payload.optionId] : []);
  if (ids.length < 1 || ids.length > (configuration.maxSelections || 1)) return null;
  const allowed = optionIds(configuration.options || []);
  const unique = [];
  for (const id of ids) {
    if (!allowed.has(id) || unique.includes(id)) return null;
    unique.push(id);
  }
  return { optionIds: unique, optionId: unique[0] };
}

function emptyTally(configuration, type) {
  if (type === "quiz") {
    return { correctCounts: {}, scoreboard: {}, submissions: 0 };
  }
  if (type === "ranking") {
    const scores = {};
    (configuration.options || []).forEach((item) => { scores[item.id] = 0; });
    return { scores, submissions: 0 };
  }
  if (type === "theory" || type === "openDiscussion" || type === "challenge") {
    return {
      submissions: 0,
      verifiedCompletions: 0,
      selfReported: 0,
      stances: { agree: 0, disagree: 0 },
    };
  }
  const votes = {};
  (configuration.options || []).forEach((item) => { votes[item.id] = 0; });
  return { votes, submissions: 0 };
}

function bumpMap(map, id, amount) {
  map[id] = Math.max(0, (map[id] || 0) + amount);
}

function applyTally(tally, type, configuration, responseData, delta = 1, uid = null) {
  const step = delta < 0 ? -1 : 1;
  const payload = responseData && typeof responseData === "object" ? responseData : {};
  const next = {
    submissions: Math.max(0, (tally.submissions || 0) + step),
    votes: { ...(tally.votes || {}) },
    scores: { ...(tally.scores || {}) },
    correctCounts: { ...(tally.correctCounts || {}) },
    scoreboard: { ...(tally.scoreboard || {}) },
    verifiedCompletions: tally.verifiedCompletions || 0,
    selfReported: tally.selfReported || 0,
    stances: {
      agree: (tally.stances && tally.stances.agree) || 0,
      disagree: (tally.stances && tally.stances.disagree) || 0,
    },
  };
  if (type === "quiz") {
    const answers = payload.answers && typeof payload.answers === "object"
      ? payload.answers
      : {};
    const questions = configuration.questions || [];
    (questions).forEach((question) => {
      if (answers[question.id] === question.correctOptionId) {
        bumpMap(next.correctCounts, question.id, step);
      }
    });
    if (typeof uid === "string" && uid) {
      if (step < 0) {
        delete next.scoreboard[uid];
      } else {
        const score = questions.filter(
          (question) => answers[question.id] === question.correctOptionId,
        ).length;
        next.scoreboard[uid] = score;
      }
    }
    return next;
  }
  if (type === "ranking") {
    const ranked = Array.isArray(payload.rankedIds) ? payload.rankedIds : [];
    const n = ranked.length;
    ranked.forEach((id, index) => {
      bumpMap(next.scores, id, step * (n - index));
    });
    return next;
  }
  if (type === "challenge") {
    if (payload.verified === true) {
      next.verifiedCompletions = Math.max(0, next.verifiedCompletions + step);
    }
    if (payload.verification === "self_reported") {
      next.selfReported = Math.max(0, next.selfReported + step);
    }
    return next;
  }
  if (type === "theory" || type === "openDiscussion") {
    if (type === "theory" && step !== 0) {
      const stance = payload.stance === "agree" || payload.stance === "disagree"
        ? payload.stance
        : null;
      if (stance) {
        next.stances[stance] = Math.max(0, next.stances[stance] + step);
      }
    }
    return next;
  }
  (payload.optionIds || []).forEach((id) => {
    bumpMap(next.votes, id, step);
  });
  return next;
}

function winnersFromMap(map) {
  let best = -1;
  const ids = [];
  Object.entries(map || {}).forEach(([id, value]) => {
    if (value > best) {
      best = value;
      ids.splice(0, ids.length, id);
    } else if (value === best && best > 0) {
      ids.push(id);
    }
  });
  return { ids, value: best < 0 ? 0 : best };
}

function calculateResult({ type, configuration, tally, responsesCount }) {
  const submissions = tally.submissions || responsesCount || 0;
  if (type === "quiz") {
    return {
      kind: type,
      submissions,
      correctCounts: tally.correctCounts || {},
      leaderboard: tally.scoreboard || {},
    };
  }
  if (type === "ranking") {
    const scores = tally.scores || {};
    const order = new Map(
      (configuration.options || []).map((item, index) => [item.id, index]),
    );
    const orderedOptionIds = (configuration.options || [])
      .map((item) => item.id)
      .sort((left, right) => {
        const scoreDelta = (scores[right] || 0) - (scores[left] || 0);
        return scoreDelta || (order.get(left) ?? 0) - (order.get(right) ?? 0);
      });
    const win = winnersFromMap(scores);
    return {
      kind: type,
      submissions,
      scores,
      orderedOptionIds,
      winnerIds: win.ids,
    };
  }
  if (type === "challenge") {
    return {
      kind: type,
      challengeKind: configuration.challengeKind || "self_report",
      verification: configuration.verification || "server",
      submissions,
      verifiedCompletions: tally.verifiedCompletions || 0,
      selfReported: tally.selfReported || 0,
    };
  }
  if (type === "theory" || type === "openDiscussion") {
    return {
      kind: type,
      submissions,
      stances: {
        agree: (tally.stances && tally.stances.agree) || 0,
        disagree: (tally.stances && tally.stances.disagree) || 0,
      },
    };
  }
  if (type === "prediction") {
    return { kind: type, submissions, votes: tally.votes || {} };
  }
  const win = winnersFromMap(tally.votes || {});
  if (COMPARISON_TYPES.includes(type)) {
    const byId = {};
    (configuration.options || []).forEach((item) => {
      byId[item.id] = item;
    });
    return {
      kind: type,
      comparisonKind: configuration.comparisonType || type,
      criterion: configuration.criterion || configuration.question || "",
      submissions,
      votes: tally.votes || {},
      winnerIds: win.ids,
      winners: win.ids.map((id) => {
        const option = byId[id] || { id };
        return {
          id,
          label: option.label || id,
          characterId: option.characterId || null,
          animeId: option.animeId || null,
          imageUrl: option.imageUrl || null,
          license: option.license || null,
        };
      }),
    };
  }
  return { kind: type, submissions, votes: tally.votes || {}, winnerIds: win.ids };
}

function applyTemplate(input) {
  if (!input.templateId) return input;
  const template = TEMPLATES[input.templateId];
  if (!template) return input;
  return {
    ...input,
    type: input.type || template.type,
    title: input.title || template.title,
  };
}

function searchNameOf(title) {
  return title.trim().toLowerCase();
}

async function loadPermissions(transaction, db, groupId, uid) {
  if (!groupId) return { member: false, manageEvents: false, role: null };
  const [member, group] = await Promise.all([
    transaction.get(memberRef(db, groupId, uid)),
    transaction.get(groupRef(db, groupId)),
  ]);
  if (!group.exists) return { member: false, manageEvents: false, role: null, missingGroup: true };
  if (!member.exists) return { member: false, manageEvents: false, role: null };
  const data = member.data() || {};
  const groupData = group.data() || {};
  const role = normalizeRole(data.rankV2 || data.role || "ronin");
  const customRoleId = validString(data.customRoleId, 128) ? data.customRoleId.trim() : null;
  const roleSnap = await transaction.get(roleRef(db, groupId, customRoleId || role));
  const roleDoc = roleSnap.exists ? roleSnap.data() : { permissions: ROLE_PERMISSIONS[role] || [] };
  return {
    member: true,
    manageEvents: hasPermission(data, roleDoc, "manageEvents", groupData),
    role,
  };
}

async function loadScopePermissions(
  transaction,
  db,
  { scope, groupId, groupIds },
  uid,
) {
  if (scope === "global") {
    return { member: true, manageEvents: false, groups: [] };
  }
  const ids = scope === "multiGroup" ? groupIds : [groupId];
  if (!Array.isArray(ids) || ids.length === 0) {
    return { member: false, manageEvents: false, groups: [] };
  }
  const permissions = [];
  for (const id of ids) {
    permissions.push(await loadPermissions(transaction, db, id, uid));
  }
  const allMembers = permissions.every((item) => item.member);
  return {
    // A multi-group Event is visible and actionable to a member of ANY
    // targeted group. The creator's create/publish gate separately requires
    // allMembers so the event is anchored in every selected community.
    member: scope === "multiGroup"
      ? permissions.some((item) => item.member)
      : allMembers,
    allMembers,
    manageEvents: permissions.some((item) => item.manageEvents),
    missingGroup: permissions.some((item) => item.missingGroup),
    groups: permissions,
  };
}

function displayNameOf(user, uid) {
  if (user && validString(user.username, 80)) return user.username.trim();
  if (user && validString(user.displayName, 80)) return user.displayName.trim();
  return uid;
}

async function postEventChatActivity(db, FieldValue, {
  groupId, groupIds = [], scope = "", eventId, kind, text,
}) {
  if (!validString(eventId, EVENT_ID_MAX)) return;
  const targets = [
    ...(validString(groupId, 128) ? [groupId] : []),
    ...(Array.isArray(groupIds) ? groupIds : []),
  ].filter((id, index, all) => validString(id, 128) && all.indexOf(id) === index);
  if (scope === "global" && targets.length === 0) return;
  const preview = String(text || "").slice(0, 80);
  for (const target of targets) {
    const messageRef = groupRef(db, target)
      .collection("messages")
      .doc(`evt-${eventId}-${kind}`);
    const message = await messageRef.get();
    if (message.exists) continue;
    await messageRef.set({
      senderId: "system",
      senderName: "Pubget",
      senderAvatar: "",
      senderRole: "system",
      type: "event",
      text: String(text || "").slice(0, 200),
      mediaId: eventId,
      mediaUrl: null,
      thumbnailUrl: null,
      replyToMessageId: null,
      createdAt: FieldValue.serverTimestamp(),
      editedAt: null,
      deletedAt: null,
      pinnedAt: null,
      reactions: {},
      reactionUsers: {},
      recipientCount: 0,
      deliveredCount: 0,
      readCount: 0,
      deliveredBy: {},
      readBy: {},
      eventActivity: kind,
    });
    await groupRef(db, target).update({
      lastMessageAt: FieldValue.serverTimestamp(),
      lastMessageText: preview,
      updatedAt: FieldValue.serverTimestamp(),
    }).catch(() => {});
  }
}

function notifySafe(builder, payload) {
  if (!builder || typeof builder.build !== "function") return Promise.resolve();
  return builder.build(payload).catch(() => {});
}

const RECIPIENT_CAP = 200;

async function listCollectionDocs(collectionRef, limit = RECIPIENT_CAP) {
  if (!collectionRef) return [];
  if (typeof collectionRef.limit === "function") {
    const snapshot = await collectionRef.limit(limit).get();
    return snapshot.docs;
  }
  const snapshot = await collectionRef.get();
  return snapshot.docs.slice(0, limit);
}

async function listGroupMemberIds(db, groupId) {
  if (!validString(groupId, 128)) return [];
  const docs = await listCollectionDocs(groupRef(db, groupId).collection("members"));
  return docs.map((doc) => doc.id).filter((id) => validString(id, 128));
}

async function listActiveParticipantIds(db, eventId) {
  if (!validString(eventId, EVENT_ID_MAX)) return [];
  const docs = await listCollectionDocs(
    eventRef(db, eventId).collection("participants"),
  );
  return docs
    .filter((doc) => !(doc.data() || {}).leftAt)
    .map((doc) => doc.id)
    .filter((id) => validString(id, 128));
}

function uniqueRecipientIds(ids) {
  return [...new Set((ids || []).filter((id) => validString(id, 128)))]
    .slice(0, RECIPIENT_CAP);
}

function achievementItemRef(db, uid, achievementId) {
  return db.collection("user_achievements").doc(uid)
    .collection("items").doc(achievementId);
}

async function verifyChallengeCompletion(transaction, db, uid, configuration, eventId, HttpsError) {
  const kind = configuration.challengeKind || "self_report";
  if (kind === "self_report") {
    return {
      verified: false,
      verification: "self_reported",
      challengeKind: kind,
    };
  }
  if (kind === "participate_event") {
    const target = configuration.targetEventId;
    if (!validString(target, EVENT_ID_MAX) || target === eventId) {
      throw new HttpsError("failed-precondition", "This challenge is not complete yet.");
    }
    const evidence = await transaction.get(responseRef(db, target, uid));
    if (!evidence.exists) {
      throw new HttpsError("failed-precondition", "This challenge is not complete yet.");
    }
    return {
      verified: true,
      verification: "server",
      challengeKind: kind,
      evidence: { eventId: target },
    };
  }
  const mapped = CHALLENGE_EVIDENCE[kind];
  if (!mapped) {
    throw new HttpsError("invalid-argument", "Unknown challenge kind.");
  }
  const evidence = await transaction.get(achievementItemRef(db, uid, mapped.achievementId));
  if (!evidence.exists) {
    throw new HttpsError("failed-precondition", "This challenge is not complete yet.");
  }
  return {
    verified: true,
    verification: "server",
    challengeKind: kind,
    evidence: { achievementId: mapped.achievementId },
  };
}

function createEventsDomain({
  db, FieldValue, HttpsError, notificationBuilder, economy, achievements,
}) {
  async function notifyEventLifecycle({
    kind, eventId, groupId, groupIds = [], scope = "group", creatorId, title,
  }) {
    if (!validString(eventId, EVENT_ID_MAX)) return;
    const started = kind === "started";
    const targetGroups = [
      ...(validString(groupId, 128) ? [groupId] : []),
      ...(Array.isArray(groupIds) ? groupIds : []),
    ].filter((id, index, all) => validString(id, 128) && all.indexOf(id) === index);
    let recipientIds = started && scope !== "global"
      ? (await Promise.all(targetGroups.map((id) => listGroupMemberIds(db, id))))
        .flat()
      : await listActiveParticipantIds(db, eventId);
    if (!started && recipientIds.length === 0) {
      recipientIds = await listGroupMemberIds(db, groupId);
    }
    if (creatorId) recipientIds.push(creatorId);
    recipientIds = uniqueRecipientIds(recipientIds);
    if (recipientIds.length === 0) return;
    await notifySafe(notificationBuilder, {
      id: started ? `event-start-${eventId}` : `event-end-${eventId}`,
      recipientIds,
      type: started ? "event_starting" : "event_result_available",
      actorId: creatorId || null,
      targetId: eventId,
      action: started ? "started" : "result_available",
      destination: `/event/${eventId}`,
       metadata: {
         groupId: groupId || "",
         groupIds: targetGroups,
         scope,
         eventTitle: title || "",
       },
      title: started ? "Event started" : "Results are ready",
      body: title || (started ? "An event just started." : "Event ended — tap to see results."),
      pushWorthy: true,
    });
  }

  async function saveEventDraft(request) {
    const uid = requireAuth(request, HttpsError);
    const input = applyTemplate(request.data || {});
    const legacyCaller = !request.data ||
      !Object.prototype.hasOwnProperty.call(request.data, "scope");
    const type = normalizeEventType(input.type || "");
    const scope = normalizeScope(input.scope || (input.groupId ? "group" : ""));
    const rawGroupIds = Array.isArray(input.groupIds)
      ? input.groupIds.filter((value) => validString(value, 128)).map((value) => value.trim())
      : [];
    const groupIds = [...new Set(rawGroupIds)];
    const groupId = validString(input.groupId, 128) ? input.groupId.trim() : null;
    const scopeValid = scope === "global"
      ? !groupId && groupIds.length === 0
      : scope === "multiGroup"
        ? !groupId && groupIds.length >= 2 && groupIds.length <= 10
        : scope === "group" && Boolean(groupId) && groupIds.length === 0;
    if (!type || !validString(input.title, TITLE_MAX)) {
      throw new HttpsError("invalid-argument", "A valid type and title are required.");
    }
    if (!EVENT_TYPES.includes(type) || !scopeValid) {
      throw new HttpsError("invalid-argument", "Choose a valid Event scope and type.");
    }
    if (typeof input.description === "string" && input.description.length > DESCRIPTION_MAX) {
      throw new HttpsError("invalid-argument", "Description is too long.");
    }
    const configuration = validateConfiguration(type, input.configuration || input);
    if (!configuration) {
      throw new HttpsError("invalid-argument", "Event configuration is invalid.");
    }
    const existingId = validString(input.eventId, EVENT_ID_MAX) ? input.eventId.trim() : null;
    const ref = existingId ? eventRef(db, existingId) : db.collection("events").doc();
    await db.runTransaction(async (transaction) => {
      const access = await loadScopePermissions(
        transaction,
        db,
        { scope, groupId, groupIds },
        uid,
      );
      if (access.missingGroup) {
        throw new HttpsError("not-found", "Group not found.");
      }
      if (scope !== "global" && !access.allMembers) {
        throw new HttpsError(
          "permission-denied",
          "You must belong to every selected group to create this Event.",
        );
      }
      const existing = await transaction.get(ref);
      if (existing.exists) {
        const current = existing.data() || {};
        if (current.creatorId !== uid) {
          throw new HttpsError("permission-denied", "You cannot edit this draft.");
        }
        if (normalizeEventStatus(current.status) !== "DRAFT") {
          throw new HttpsError("failed-precondition", "Only drafts can be edited this way.");
        }
        transaction.update(ref, {
          type,
          scope,
          groupId,
          groupIds,
          title: input.title.trim(),
          description: typeof input.description === "string" ? input.description.trim() : "",
          configuration,
          mediaKeys: extractMediaKeys(configuration),
          templateId: TEMPLATES[input.templateId] ? input.templateId : null,
          coverUrl: typeof input.coverUrl === "string" ? input.coverUrl.trim().slice(0, 1024) : "",
          searchName: searchNameOf(input.title),
          animeIds: extractAnimeIds(configuration),
          updatedAt: FieldValue.serverTimestamp(),
          previewedAt: null,
          resultLockedAt: null,
          legacyMode: legacyCaller,
          version: 2,
        });
        return;
      }
      transaction.create(ref, {
        type,
        creatorId: uid,
        scope,
        groupId,
        groupIds,
        audienceMemberIds: [],
        title: input.title.trim(),
        description: typeof input.description === "string" ? input.description.trim() : "",
        configuration,
        mediaKeys: extractMediaKeys(configuration),
        status: "DRAFT",
        startAt: null,
        endAt: null,
        participantsCount: 0,
        responsesCount: 0,
        tally: emptyTally(configuration, type),
        result: null,
        createdAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
        publishedAt: null,
        deletedAt: null,
        archivedAt: null,
        templateId: TEMPLATES[input.templateId] ? input.templateId : null,
        coverUrl: typeof input.coverUrl === "string" ? input.coverUrl.trim().slice(0, 1024) : "",
        searchName: searchNameOf(input.title),
        animeIds: extractAnimeIds(configuration),
        previewedAt: null,
        resultLockedAt: null,
        legacyMode: legacyCaller,
        version: 2,
      });
    });
    return { ok: true, eventId: ref.id, status: "DRAFT", scope, type };
  }

  async function previewEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    let preview;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      if (current.creatorId !== uid) {
        throw new HttpsError("permission-denied", "Only the creator can preview this Event.");
      }
      if (normalizeEventStatus(current.status) !== "DRAFT") {
        throw new HttpsError("failed-precondition", "Only drafts can be previewed.");
      }
      preview = {
        eventId: ref.id,
        type: normalizeEventType(current.type),
        scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
        title: current.title,
        description: current.description || "",
        configuration: current.configuration || {},
      };
      transaction.update(ref, {
        previewedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true, ...preview };
  }

  async function publishEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const legacyCaller = !request.data ||
      !Object.prototype.hasOwnProperty.call(request.data, "scope");
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const { start, end } = assertDuration(
      request.data.startAt, request.data.endAt, HttpsError,
    );
    const ref = eventRef(db, eventId.trim());
    let published;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const status = normalizeEventStatus(current.status);
      const scope = normalizeScope(current.scope || (current.groupId ? "group" : "global"));
      const groupIds = Array.isArray(current.groupIds) ? current.groupIds : [];
      const access = await loadScopePermissions(
        transaction,
        db,
        { scope, groupId: current.groupId || null, groupIds },
        uid,
      );
      if (scope !== "global" && !access.allMembers) {
        throw new HttpsError("permission-denied", "Join every selected group to publish.");
      }
      if (current.creatorId !== uid && !access.manageEvents) {
        throw new HttpsError("permission-denied", "You cannot publish this event.");
      }
      if (status !== "DRAFT") {
        if (status === "ACTIVE") {
          published = {
            status: legacyCaller ? "active" : "ACTIVE",
            canonicalStatus: "ACTIVE",
            eventId: ref.id,
          };
          return;
        }
        throw new HttpsError("failed-precondition", "This event cannot be published.");
      }
      if (!legacyCaller && request.data.previewConfirmed !== true && !current.previewedAt) {
        throw new HttpsError(
          "failed-precondition",
          "Preview the Event and confirm it before publishing.",
        );
      }
      if (current.type === "theory" &&
          !(typeof current.description === "string" &&
            current.description.trim().length > 0)) {
        throw new HttpsError(
          "invalid-argument",
          "A Theory needs body text before publishing.",
        );
      }
      const limitRef = eventCreationLimitRef(db, uid);
      const limitSnapshot = await transaction.get(limitRef);
      const limit = limitSnapshot.exists ? limitSnapshot.data() || {} : {};
      const count = Number.isInteger(limit.count) ? limit.count : 0;
      if (count >= 2) {
        throw new HttpsError(
          "resource-exhausted",
          "You can publish at most two Events per day.",
        );
      }
      const audienceMemberIds = scope === "global"
        ? []
        : uniqueRecipientIds(
          (await Promise.all(
            (scope === "multiGroup" ? groupIds : [current.groupId])
              .filter(Boolean)
              .map((id) => listGroupMemberIds(db, id)),
          )).flat(),
        );
      assertTransition("DRAFT", "ACTIVE", HttpsError);
      transaction.update(ref, {
        status: legacyCaller ? "active" : "ACTIVE",
        startAt: start,
        endAt: end,
        audienceMemberIds,
        legacyMode: legacyCaller,
        publishedAt: FieldValue.serverTimestamp(),
        startNotifiedAt: start.getTime() <= Date.now()
          ? FieldValue.serverTimestamp()
          : null,
        resultLockedAt: null,
        updatedAt: FieldValue.serverTimestamp(),
      });
      if (limitSnapshot.exists) {
        transaction.update(limitRef, {
          count: FieldValue.increment(1),
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        transaction.create(limitRef, {
          uid,
          day: utcDayKey(),
          count: 1,
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
      published = {
        status: legacyCaller ? "active" : "ACTIVE",
        canonicalStatus: "ACTIVE",
        eventId: ref.id,
        groupId: current.groupId || null,
        groupIds,
        scope,
        title: current.title,
        startsAt: start.getTime(),
      };
    });
    if (published && published.canonicalStatus === "ACTIVE" && published.startsAt <= Date.now()) {
      await postEventChatActivity(db, FieldValue, {
        groupId: published.groupId,
        groupIds: published.groupIds,
        scope: published.scope,
        eventId: published.eventId,
        kind: "started",
        text: `Event started: ${published.title}`,
      });
      await notifyEventLifecycle({
        kind: "started",
        eventId: published.eventId,
        groupId: published.groupId,
        groupIds: published.groupIds,
        scope: published.scope,
        creatorId: uid,
        title: published.title,
      });
    } else if (published) {
      await postEventChatActivity(db, FieldValue, {
        groupId: published.groupId,
        groupIds: published.groupIds,
        scope: published.scope,
        eventId: published.eventId,
        kind: "created",
        text: `Event published: ${published.title}`,
      });
    }
    return { ok: true, ...published };
  }

  async function cancelEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    let cancelled;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const status = normalizeEventStatus(current.status);
      if (status === "DELETED" || status === "ARCHIVED") {
        cancelled = { eventId: ref.id, status: current.status };
        return;
      }
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
          groupId: current.groupId || null,
          groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        },
        uid,
      );
      if (current.creatorId !== uid && !access.manageEvents) {
        throw new HttpsError("permission-denied", "You cannot cancel this event.");
      }
      if (status !== "DRAFT" && status !== "ACTIVE") {
        throw new HttpsError("failed-precondition", "This Event cannot be deleted now.");
      }
      assertTransition(status, "DELETED", HttpsError);
      transaction.update(ref, {
        status: "DELETED",
        deletedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      cancelled = {
        eventId: ref.id,
        status: "DELETED",
        groupId: current.groupId || null,
        groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
        title: current.title,
      };
    });
    if (cancelled && cancelled.status === "DELETED") {
      await postEventChatActivity(db, FieldValue, {
        groupId: cancelled.groupId,
        groupIds: cancelled.groupIds,
        scope: cancelled.scope,
        eventId: cancelled.eventId,
        kind: "deleted",
        text: `Event deleted: ${cancelled.title}`,
      });
    }
    return { ok: true, ...cancelled };
  }

  async function finalizeEvent(transaction, snapshot, { reason }) {
    const current = snapshot.data() || {};
    const status = normalizeEventStatus(current.status);
    if (status === "ENDED" || status === "ARCHIVED" || status === "DELETED") {
      return { ...current, finalizedNow: false };
    }
    assertTransition(status, "ENDED", HttpsError);
    const result = calculateResult({
      type: current.type,
      configuration: current.configuration || {},
      tally: current.tally || {},
      responsesCount: current.responsesCount || 0,
    });
    const endedStatus = typeof current.status === "string" &&
      current.status === current.status.toLowerCase()
      ? "ended"
      : "ENDED";
    transaction.update(snapshot.ref, {
      status: endedStatus,
      result,
      endedReason: reason || "completed",
      resultLockedAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
    });
    return { ...current, status: endedStatus, result, finalizedNow: true };
  }

  async function endEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    let ended;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
          groupId: current.groupId || null,
          groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        },
        uid,
      );
      if (!access.manageEvents && current.creatorId !== uid) {
        throw new HttpsError("permission-denied", "You cannot end this event.");
      }
      ended = await finalizeEvent(transaction, snapshot, { reason: "manual" });
    });
    if (ended && ended.finalizedNow === true) {
      await postEventChatActivity(db, FieldValue, {
        groupId: ended.groupId,
        groupIds: Array.isArray(ended.groupIds) ? ended.groupIds : [],
        scope: normalizeScope(ended.scope || (ended.groupId ? "group" : "global")),
        eventId: ref.id,
        kind: "ended",
        text: `Event ended: ${ended.title}`,
      });
      await notifyEventLifecycle({
        kind: "ended",
        eventId: ref.id,
        groupId: ended.groupId,
        groupIds: Array.isArray(ended.groupIds) ? ended.groupIds : [],
        scope: normalizeScope(ended.scope || (ended.groupId ? "group" : "global")),
        creatorId: ended.creatorId || uid,
        title: ended.title,
      });
      await grantEventRewards(ref.id, ended);
    }
      return { ok: true, eventId: ref.id, status: "ENDED", result: ended.result };
  }

  async function archiveEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const status = normalizeEventStatus(current.status);
      if (status === "ARCHIVED") return;
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
          groupId: current.groupId || null,
          groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        },
        uid,
      );
      if (!access.manageEvents && current.creatorId !== uid) {
        throw new HttpsError("permission-denied", "You cannot archive this event.");
      }
      assertTransition(status, "ARCHIVED", HttpsError);
      transaction.update(ref, {
        status: typeof current.status === "string" &&
          current.status === current.status.toLowerCase()
          ? "archived"
          : "ARCHIVED",
        archivedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true, eventId: ref.id, status: "ARCHIVED" };
  }

  async function deleteEventDraft(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) return;
      const current = snapshot.data() || {};
      if (current.creatorId !== uid) {
        throw new HttpsError("permission-denied", "You cannot delete this draft.");
      }
      if (normalizeEventStatus(current.status) !== "DRAFT") {
        throw new HttpsError("failed-precondition", "Only drafts can be deleted.");
      }
      transaction.update(ref, {
        status: "DELETED",
        deletedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true };
  }

  async function joinEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    const person = participantRef(db, eventId.trim(), uid);
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing, user] = await Promise.all([
        transaction.get(ref),
        transaction.get(person),
        transaction.get(db.collection("users").doc(uid)),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const scope = normalizeScope(current.scope || (current.groupId ? "group" : "global"));
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope,
          groupId: current.groupId || null,
          groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        },
        uid,
      );
      if (scope !== "global" && !access.member) {
        throw new HttpsError("permission-denied", "You cannot access this Event.");
      }
      if (normalizeEventStatus(current.status) !== "ACTIVE") {
        throw new HttpsError("failed-precondition", "This event is not open to join.");
      }
      const start = dateOf(current.startAt);
      if (start && start.getTime() > Date.now()) {
        throw new HttpsError("failed-precondition", "This Event has not started yet.");
      }
      if (existing.exists && !existing.data().leftAt) return;
      const userData = user.exists ? user.data() : {};
      transaction.set(person, {
        userId: uid,
        displayName: displayNameOf(userData, uid),
        joinedAt: FieldValue.serverTimestamp(),
        leftAt: null,
      });
      if (!existing.exists) {
        transaction.update(ref, {
          participantsCount: FieldValue.increment(1),
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        transaction.update(ref, {
          participantsCount: FieldValue.increment(1),
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    });
    return { ok: true };
  }

  async function leaveEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    const person = participantRef(db, eventId.trim(), uid);
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing] = await Promise.all([
        transaction.get(ref),
        transaction.get(person),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      if (normalizeEventStatus(current.status) !== "ACTIVE") {
        throw new HttpsError("failed-precondition", "You cannot leave this event now.");
      }
      if (!existing.exists || existing.data().leftAt) return;
      transaction.update(person, { leftAt: FieldValue.serverTimestamp() });
      transaction.update(ref, {
        participantsCount: FieldValue.increment(-1),
        updatedAt: FieldValue.serverTimestamp(),
      });
    });
    return { ok: true };
  }

  async function submitEventResponse(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    const person = participantRef(db, eventId.trim(), uid);
    const answer = responseRef(db, eventId.trim(), uid);
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing, prior, user] = await Promise.all([
        transaction.get(ref),
        transaction.get(person),
        transaction.get(answer),
        transaction.get(db.collection("users").doc(uid)),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const scope = normalizeScope(current.scope || (current.groupId ? "group" : "global"));
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope,
          groupId: current.groupId || null,
          groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        },
        uid,
      );
      if (scope !== "global" && !access.member) {
        throw new HttpsError("permission-denied", "You cannot access this Event.");
      }
      if (normalizeEventStatus(current.status) !== "ACTIVE") {
        throw new HttpsError("failed-precondition", "This event is not accepting responses.");
      }
      const start = dateOf(current.startAt);
      if (start && start.getTime() > Date.now()) {
        throw new HttpsError("failed-precondition", "This Event has not started yet.");
      }
      const end = dateOf(current.endAt);
      if (end && end.getTime() <= Date.now()) {
        throw new HttpsError("failed-precondition", "This event has already ended.");
      }
      const configuration = current.configuration || {};
      // Master Spec 14.7/14.10: a quiz question whose server-owned window has
      // closed cannot score. Drop late answers before validation and tallying.
      const responsePayload = current.type === "quiz"
        ? filterExpiredQuizAnswers(
            request.data && request.data.responseData,
            configuration,
            start,
          )
        : request.data && request.data.responseData;
      let responseData = validateResponse(current.type, configuration, responsePayload);
      if (!responseData) {
        throw new HttpsError("invalid-argument", "The response does not match this event type.");
      }
      if (current.type === "challenge") {
        const verified = await verifyChallengeCompletion(
          transaction, db, uid, configuration, ref.id, HttpsError,
        );
        responseData = { ...responseData, ...verified };
      }
      const legacyUpdatesAllowed = current.legacyMode === true &&
        configuration.allowUpdate === true;
      if (prior.exists && !legacyUpdatesAllowed) {
        throw new HttpsError("already-exists", "You already submitted a response.");
      }
      const userData = user.exists ? user.data() : {};
      if (!existing.exists || existing.data().leftAt) {
        transaction.set(person, {
          userId: uid,
          displayName: displayNameOf(userData, uid),
          joinedAt: FieldValue.serverTimestamp(),
          leftAt: null,
        });
      }
      const payload = {
        eventId: ref.id,
        userId: uid,
        submittedAt: prior.exists ? prior.data().submittedAt : FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
        responseData,
        metadata: { version: 1 },
      };
      let tally = current.tally || emptyTally(configuration, current.type);
      if (prior.exists) {
        tally = applyTally(
          tally,
          current.type,
          configuration,
          prior.data().responseData || {},
          -1,
          uid,
        );
        tally = applyTally(
          tally,
          current.type,
          configuration,
          responseData,
          1,
          uid,
        );
        transaction.update(answer, payload);
        transaction.update(ref, {
          tally,
          updatedAt: FieldValue.serverTimestamp(),
        });
        return;
      }
      transaction.create(answer, payload);
      tally = applyTally(
        tally,
        current.type,
        configuration,
        responseData,
        1,
        uid,
      );
      const joinedNow = !existing.exists || existing.data().leftAt;
      const eventUpdate = {
        tally,
        responsesCount: FieldValue.increment(1),
        updatedAt: FieldValue.serverTimestamp(),
      };
      if (joinedNow) eventUpdate.participantsCount = FieldValue.increment(1);
      transaction.update(ref, eventUpdate);
    });
    if (achievements && typeof achievements.evaluate === "function") {
      await achievements.evaluate({
        type: "event_participated",
        userId: uid,
        source: "event",
        metadata: { eventId: eventId.trim() },
      });
    }
    return { ok: true };
  }

  async function processEventLifecycle() {
    const now = new Date();
    const [canonicalExpiring, legacyExpiring, legacyScheduled, starting] = await Promise.all([
      db.collection("events")
        .where("status", "==", "ACTIVE")
        .where("endAt", "<=", now)
        .limit(25)
        .get(),
      db.collection("events")
        .where("status", "==", "active")
        .where("endAt", "<=", now)
        .limit(25)
        .get(),
      db.collection("events")
        .where("status", "==", "scheduled")
        .where("startAt", "<=", now)
        .limit(25)
        .get(),
      db.collection("events")
        .where("status", "==", "ACTIVE")
        .where("startAt", "<=", now)
        .where("startNotifiedAt", "==", null)
        .limit(25)
        .get(),
    ]);
    for (const doc of legacyScheduled.docs) {
      await db.runTransaction(async (transaction) => {
        const snap = await transaction.get(doc.ref);
        if (!snap.exists || snap.data().status !== "scheduled") return;
        transaction.update(doc.ref, {
          status: "active",
          updatedAt: FieldValue.serverTimestamp(),
        });
      });
    }
    for (const doc of starting.docs) {
      let started;
      await db.runTransaction(async (transaction) => {
        const snap = await transaction.get(doc.ref);
        if (!snap.exists || snap.data().status !== "ACTIVE") return;
        const current = snap.data() || {};
        const scope = normalizeScope(current.scope || (current.groupId ? "group" : "global"));
        const groupIds = Array.isArray(current.groupIds) ? current.groupIds : [];
        const groupId = current.groupId || (groupIds.length === 1 ? groupIds[0] : null);
        started = { eventId: doc.id, groupId, groupIds, scope, title: current.title || "" };
        transaction.update(doc.ref, {
          startNotifiedAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
      });
      if (started) {
        await notifyEventLifecycle({
          kind: "started",
          eventId: doc.id,
          groupId: started.groupId,
          groupIds: started.groupIds,
          scope: started.scope,
          creatorId: null,
          title: started.title,
        });
      }
    }
    const expiring = [
      ...canonicalExpiring.docs,
      ...legacyExpiring.docs.filter((item) =>
        !canonicalExpiring.docs.some((canonical) => canonical.id === item.id)),
    ];
    for (const doc of expiring) {
      let ended;
      await db.runTransaction(async (transaction) => {
        const snap = await transaction.get(doc.ref);
        if (!snap.exists || normalizeEventStatus(snap.data().status) !== "ACTIVE") return;
        ended = await finalizeEvent(transaction, snap, { reason: "expired" });
      });
      if (ended && ended.finalizedNow === true) {
        await postEventChatActivity(db, FieldValue, {
          groupId: ended.groupId,
          groupIds: Array.isArray(ended.groupIds) ? ended.groupIds : [],
          scope: normalizeScope(ended.scope || (ended.groupId ? "group" : "global")),
          eventId: doc.id,
          kind: "ended",
          text: `Event ended: ${ended.title || "Event"}`,
        });
        await notifyEventLifecycle({
          kind: "ended",
          eventId: doc.id,
          groupId: ended.groupId,
          groupIds: Array.isArray(ended.groupIds) ? ended.groupIds : [],
          scope: normalizeScope(ended.scope || (ended.groupId ? "group" : "global")),
          creatorId: ended.creatorId,
          title: ended.title,
        });
        await grantEventRewards(doc.id, ended);
      }
    }
    return { ok: true };
  }

  // Group-scoped event discovery is served by the trusted backend. A
  // client-side OR query cannot prove membership in each candidate document
  // under Firestore rules, and must not fall back to a broad public query.
  async function getGroupEvents(request) {
    const uid = requireAuth(request, HttpsError);
    const groupId = request.data && request.data.groupId;
    if (!validString(groupId, 128)) {
      throw new HttpsError("invalid-argument", "groupId is required.");
    }
    const normalizedGroupId = groupId.trim();
    const group = await groupRef(db, normalizedGroupId).get();
    if (!group.exists || (group.data() || {}).deletionPending === true) {
      throw new HttpsError("not-found", "Group not found.");
    }
    const member = await memberRef(db, normalizedGroupId, uid).get();
    if (!member.exists) {
      throw new HttpsError("permission-denied", "Only current group members can view its Events.");
    }
    const ban = await groupRef(db, normalizedGroupId)
      .collection("bans").doc(uid).get();
    if (ban.exists) {
      throw new HttpsError("permission-denied", "You are banned from this group.");
    }
    const rawLimit = Number(request.data && request.data.limit);
    const limit = Number.isInteger(rawLimit) ? Math.max(1, Math.min(rawLimit, 50)) : 20;
    const [singleGroup, multiGroup] = await Promise.all([
      db.collection("events")
        .where("groupId", "==", normalizedGroupId)
        .where("status", "in", ["ACTIVE", "ENDED"])
        .limit(limit)
        .get(),
      db.collection("events")
        .where("groupIds", "array-contains", normalizedGroupId)
        .where("status", "in", ["ACTIVE", "ENDED"])
        .limit(limit)
        .get(),
    ]);
    const byId = new Map();
    for (const doc of [...singleGroup.docs, ...multiGroup.docs]) {
      const data = doc.data() || {};
      if (normalizeEventStatus(data.status) !== "ACTIVE" &&
          normalizeEventStatus(data.status) !== "ENDED") continue;
      byId.set(doc.id, { id: doc.id, ...data });
    }
    const events = [...byId.values()].sort((left, right) => {
      const leftAt = dateOf(left.startAt || left.publishedAt || left.createdAt)?.getTime() || 0;
      const rightAt = dateOf(right.startAt || right.publishedAt || right.createdAt)?.getTime() || 0;
      return rightAt - leftAt;
    }).slice(0, limit);
    return { ok: true, events };
  }

  async function getEventAnalytics(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const ref = eventRef(db, eventId.trim());
    let event;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      event = snapshot.data() || {};
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope: normalizeScope(event.scope || (event.groupId ? "group" : "global")),
          groupId: event.groupId || null,
          groupIds: Array.isArray(event.groupIds) ? event.groupIds : [],
        },
        uid,
      );
      if (event.creatorId !== uid && !access.manageEvents) {
        throw new HttpsError("permission-denied", "Only the creator can view raw Event details.");
      }
    });
    const [responses, participants] = await Promise.all([
      ref.collection("responses").get(),
      ref.collection("participants").get(),
    ]);
    return {
      ok: true,
      eventId: ref.id,
      status: normalizeEventStatus(event.status),
      tally: event.tally || {},
      result: event.result || null,
      participants: participants.docs.map((doc) => ({
        userId: doc.id,
        ...(doc.data() || {}),
      })),
      responses: responses.docs.map((doc) => ({
        userId: doc.id,
        ...(doc.data() || {}),
      })),
    };
  }

  async function addEventComment(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    const text = request.data && request.data.text;
    if (!validString(eventId, EVENT_ID_MAX) || !validString(text, TEXT_MAX)) {
      throw new HttpsError("invalid-argument", "Event and comment text are required.");
    }
    const ref = eventRef(db, eventId.trim());
    const comment = ref.collection("comments").doc();
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const event = snapshot.data() || {};
      const status = normalizeEventStatus(event.status);
      if (status !== "ACTIVE" && status !== "ENDED" && status !== "ARCHIVED") {
        throw new HttpsError("failed-precondition", "Comments are not open for this Event.");
      }
      const scope = normalizeScope(event.scope || (event.groupId ? "group" : "global"));
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope,
          groupId: event.groupId || null,
          groupIds: Array.isArray(event.groupIds) ? event.groupIds : [],
        },
        uid,
      );
      if (scope !== "global" && !access.member) {
        throw new HttpsError("permission-denied", "You cannot comment on this Event.");
      }
      transaction.create(comment, {
        userId: uid,
        text: text.trim(),
        createdAt: FieldValue.serverTimestamp(),
        deletedAt: null,
      });
    });
    return { ok: true, eventId: ref.id, commentId: comment.id };
  }

  async function reactToEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    const reaction = request.data && request.data.reaction;
    if (!validString(eventId, EVENT_ID_MAX) || !validString(reaction, 32)) {
      throw new HttpsError("invalid-argument", "Event and reaction are required.");
    }
    const ref = eventRef(db, eventId.trim());
    const reactionRef = ref.collection("reactions").doc(uid);
    await db.runTransaction(async (transaction) => {
      const [snapshot, existing] = await Promise.all([
        transaction.get(ref),
        transaction.get(reactionRef),
      ]);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const event = snapshot.data() || {};
      const status = normalizeEventStatus(event.status);
      if (status === "DELETED" || status === "DRAFT") {
        throw new HttpsError("failed-precondition", "This Event is not visible.");
      }
      const scope = normalizeScope(event.scope || (event.groupId ? "group" : "global"));
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope,
          groupId: event.groupId || null,
          groupIds: Array.isArray(event.groupIds) ? event.groupIds : [],
        },
        uid,
      );
      if (scope !== "global" && !access.member) {
        throw new HttpsError("permission-denied", "You cannot react to this Event.");
      }
      const reactionValue = typeof reaction === "string" ? reaction.trim() : "";
      if (!EVENT_REACTIONS.includes(reactionValue)) {
        throw new HttpsError("invalid-argument", "Unsupported reaction.");
      }
      const prior = existing.exists
        ? (existing.data() || {}).reaction
        : null;
      const counts = {
        like: 0,
        dislike: 0,
        ...((event.reactionCounts && typeof event.reactionCounts === "object")
          ? event.reactionCounts
          : {}),
      };
      if (prior === reactionValue) {
        transaction.delete(reactionRef);
        if (prior === "like" || prior === "dislike") {
          counts[prior] = Math.max(0, (counts[prior] || 0) - 1);
        }
        transaction.update(ref, {
          reactionCounts: counts,
          updatedAt: FieldValue.serverTimestamp(),
        });
      } else {
        transaction.set(reactionRef, {
          userId: uid,
          reaction: reactionValue,
          createdAt: existing.exists
            ? (existing.data() || {}).createdAt || FieldValue.serverTimestamp()
            : FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
        });
        if (prior === "like" || prior === "dislike") {
          counts[prior] = Math.max(0, (counts[prior] || 0) - 1);
        }
        counts[reactionValue] = (counts[reactionValue] || 0) + 1;
        transaction.update(ref, {
          reactionCounts: counts,
          updatedAt: FieldValue.serverTimestamp(),
        });
      }
    });
    return { ok: true, eventId: ref.id };
  }

  async function resolveEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const winnerOptionId = request.data && request.data.winnerOptionId;
    const winnerIds = request.data && request.data.winnerIds;
    const ref = eventRef(db, eventId.trim());
    const pickedByUid = {};
    const prefetchedResponses = await ref.collection("responses").get();
    for (const entry of prefetchedResponses.docs) {
      const data = entry.data() || {};
      pickedByUid[entry.id] = (data.responseData || {}).optionId;
    }
    let resolved;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const status = normalizeEventStatus(current.status);
      if (status === "ENDED" || status === "ARCHIVED" || status === "DELETED") {
        throw new HttpsError("failed-precondition", "This Event result is already locked.");
      }
      const type = normalizeEventType(current.type);
      if (!["prediction", "challenge"].includes(type)) {
        throw new HttpsError("failed-precondition", "This Event type cannot be resolved manually.");
      }
      const access = await loadScopePermissions(
        transaction,
        db,
        {
          scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
          groupId: current.groupId || null,
          groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        },
        uid,
      );
      if (current.creatorId !== uid && !access.manageEvents) {
        throw new HttpsError("permission-denied", "Only the creator can resolve this Event.");
      }
      const configuration = current.configuration || {};
      const tally = current.tally || {};
      const submissions = current.responsesCount || 0;
      let result;
      if (type === "prediction") {
        if (!validString(winnerOptionId, 64)) {
          throw new HttpsError("invalid-argument", "winnerOptionId is required.");
        }
        const option = (configuration.options || []).find((item) => item.id === winnerOptionId);
        if (!option) {
          throw new HttpsError("invalid-argument", "winnerOptionId must match an option.");
        }
        const votes = tally.votes || {};
        const winners = Object.keys(pickedByUid).filter(
          (uid) => pickedByUid[uid] === winnerOptionId,
        );
        result = {
          kind: type,
          submissions,
          votes,
          winnerOptionId,
          winnerIds: winners,
          winners: [{ id: option.id, label: option.label || option.id }],
        };
      } else {
        const picked = Array.isArray(winnerIds) ? winnerIds : [];
        if (picked.length === 0) {
          throw new HttpsError("invalid-argument", "winnerIds is required.");
        }
        for (const id of picked) {
          const snap = await transaction.get(responseRef(db, ref.id, id));
          if (!snap.exists) {
            throw new HttpsError("invalid-argument", `Winner ${String(id)} has no valid submission.`);
          }
        }
        result = {
          kind: type,
          challengeKind: configuration.challengeKind || "self_report",
          verification: configuration.verification || "server",
          submissions,
          verifiedCompletions: tally.verifiedCompletions || 0,
          selfReported: tally.selfReported || 0,
          winnerIds: picked,
        };
      }
      const resolveStatus = typeof current.status === "string" &&
        current.status === current.status.toLowerCase()
        ? "ended"
        : "ENDED";
      transaction.update(snapshot.ref, {
        status: resolveStatus,
        result,
        resolvedBy: uid,
        resolvedAt: FieldValue.serverTimestamp(),
        resultLockedAt: FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
      });
      resolved = {
        groupId: current.groupId || null,
        groupIds: Array.isArray(current.groupIds) ? current.groupIds : [],
        scope: normalizeScope(current.scope || (current.groupId ? "group" : "global")),
        title: current.title || "",
        status: resolveStatus,
        result,
      };
    });
    if (resolved) {
      await postEventChatActivity(db, FieldValue, {
        groupId: resolved.groupId,
        groupIds: resolved.groupIds,
        scope: resolved.scope,
        eventId: ref.id,
        kind: "result",
        text: `Event resolved: ${resolved.title}`,
      });
      await notifyEventLifecycle({
        kind: "ended",
        eventId: ref.id,
        groupId: resolved.groupId,
        groupIds: resolved.groupIds,
        scope: resolved.scope,
        creatorId: uid,
        title: resolved.title,
      });
      await grantEventRewards(ref.id, resolved);
    }
    return {
      ok: true,
      eventId: ref.id,
      status: "ENDED",
      result: resolved ? resolved.result : null,
    };
  }

  async function getEventCreationQuota(request) {
    const uid = requireAuth(request, HttpsError);
    const limitRef = eventCreationLimitRef(db, uid);
    const snapshot = await limitRef.get();
    const limit = snapshot.exists ? snapshot.data() || {} : {};
    const count = Number.isInteger(limit.count) ? limit.count : 0;
    return {
      count,
      limit: 2,
      day: utcDayKey(),
      remaining: Math.max(0, 2 - count),
    };
  }

  async function crosspostEvent(request) {
    const uid = requireAuth(request, HttpsError);
    const eventId = request.data && request.data.eventId;
    if (!validString(eventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const rawGroupIds = Array.isArray(request.data && request.data.groupIds)
      ? request.data.groupIds
        .filter((value) => validString(value, 128))
        .map((value) => value.trim())
      : [];
    const requested = [...new Set(rawGroupIds)];
    if (requested.length > 10) {
      throw new HttpsError(
        "invalid-argument",
        "An Event can target at most ten groups.",
      );
    }
    const makeGlobal = request.data && request.data.toGlobal === true;
    if (!makeGlobal && requested.length === 0) {
      throw new HttpsError(
        "invalid-argument",
        "Choose at least one group or global scope to cross-post to.",
      );
    }
    const ref = eventRef(db, eventId.trim());
    let result;
    await db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(ref);
      if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
      const current = snapshot.data() || {};
      const status = normalizeEventStatus(current.status);
      if (status !== "ACTIVE") {
        throw new HttpsError(
          "failed-precondition",
          "Only active Events can be cross-posted.",
        );
      }
      const scope = normalizeScope(current.scope || (current.groupId ? "group" : "global"));
      const originGroupId = current.groupId || null;
      const originGroupIds = Array.isArray(current.groupIds)
        ? current.groupIds
        : [];
      const manageAccess = await loadScopePermissions(
        transaction,
        db,
        { scope, groupId: originGroupId, groupIds: originGroupIds },
        uid,
      );
      if (current.creatorId !== uid && !manageAccess.manageEvents) {
        throw new HttpsError(
          "permission-denied",
          "You cannot cross-post this Event.",
        );
      }
      if (!makeGlobal && requested.length > 0) {
        const joinAccess = await loadScopePermissions(
          transaction,
          db,
          { scope: "multiGroup", groupId: null, groupIds: requested },
          uid,
        );
        if (joinAccess.missingGroup) {
          throw new HttpsError("not-found", "A selected group was not found.");
        }
        if (!joinAccess.member) {
          throw new HttpsError(
            "permission-denied",
            "You must belong to every selected group.",
          );
        }
      }
      let nextScope = scope;
      let nextGroupId = originGroupId;
      let nextGroupIds = [...originGroupIds];
      if (scope === "group" && originGroupId) {
        nextGroupIds = [originGroupId, ...nextGroupIds];
        nextGroupIds = [...new Set(nextGroupIds)];
      }
      const alreadyTargeted = new Set(nextGroupIds);
      const added = requested.filter((id) => !alreadyTargeted.has(id));
      nextGroupIds = [...new Set([...nextGroupIds, ...added])];
      if (nextScope !== "global" && nextGroupIds.length > 10) {
        throw new HttpsError(
          "failed-precondition",
          "An Event can target at most ten groups.",
        );
      }
      if (makeGlobal) {
        if (scope !== "global") {
          nextScope = "global";
          nextGroupId = null;
          nextGroupIds = [...new Set(nextGroupIds)];
        }
      } else if (added.length > 0 && nextScope !== "global") {
        nextScope = nextGroupId ? "multiGroup" : scope;
        if (nextGroupId) {
          nextGroupIds = [nextGroupId, ...nextGroupIds];
          nextGroupIds = [...new Set(nextGroupIds)];
          nextGroupId = null;
        }
      }
      const audienceMemberIds = nextScope === "global"
        ? []
        : uniqueRecipientIds(
          (await Promise.all(
            (nextGroupId ? [nextGroupId] : nextGroupIds)
              .filter(Boolean)
              .map((id) => listGroupMemberIds(db, id)),
          )).flat(),
        );
      transaction.update(ref, {
        scope: nextScope,
        groupId: nextGroupId,
        groupIds: nextGroupIds,
        audienceMemberIds,
        updatedAt: FieldValue.serverTimestamp(),
      });
      result = {
        eventId: ref.id,
        scope: nextScope,
        added,
        skipped: requested.filter((id) => !added.includes(id)),
      };
    });
    if (result && result.added.length > 0) {
      const snapshot = await ref.get();
      const title = (snapshot.exists ? snapshot.data() || {} : {}).title || "Event";
      for (const groupId of result.added) {
        await postEventChatActivity(db, FieldValue, {
          groupId,
          eventId: ref.id,
          kind: "created",
          text: `Event published: ${title}`,
        });
      }
    }
    return { ok: true, ...result };
  }

  async function grantEventRewards(eventId, event) {
    if (!economy || typeof economy.grantDomainRewards !== "function") return;
    const result = event && event.result ? event.result : {};
    let winners = Array.isArray(result.winnerIds) ? result.winnerIds : [];
    if (winners.length === 0) return;
    if (!["prediction", "challenge"].includes(result.kind)) {
      const winningOptions = new Set(winners);
      const responses = await eventRef(db, eventId).collection("responses").get();
      const voterIds = new Set();
      for (const entry of responses.docs) {
        const responseData = (entry.data() || {}).responseData || {};
        const chosen = result.kind === "ranking"
          ? responseData.rankedIds
          : (responseData.optionIds || responseData.optionId);
        const choices = Array.isArray(chosen) ? chosen : [chosen];
        if (choices.filter(Boolean).some((id) => winningOptions.has(id))) {
          voterIds.add(entry.id);
        }
      }
      winners = [...voterIds];
    }
    if (winners.length === 0) return;
    await economy.grantDomainRewards(winners, {
      type: "earn_event",
      referenceId: eventId,
      source: "event",
      metadata: { eventType: event.type || "" },
    });
    if (achievements && typeof achievements.evaluate === "function") {
      await achievements.evaluate({
        type: "event_won",
        userIds: winners,
        source: "event",
        metadata: { eventId },
      });
    }
  }

  // §14.6 — abuse report queue for Events. One open queue entry per
  // reporter per Event; re-reporting only retags the existing entry.
  async function reportEvent(request) {
    const actor = requireAuth(request, HttpsError);
    const rawEventId = request.data && request.data.eventId;
    if (!validString(rawEventId, EVENT_ID_MAX)) {
      throw new HttpsError("invalid-argument", "eventId is required.");
    }
    const eventId = rawEventId.trim();
    const rawCategory = request.data && request.data.category;
    const category = validString(rawCategory, 32) ? rawCategory.trim() : "";
    if (!REPORT_EVENT_CATEGORIES.has(category)) {
      throw new HttpsError("invalid-argument", "Report category is invalid.");
    }
    const rawDetail = request.data && request.data.detail;
    const detail = typeof rawDetail === "string"
      ? rawDetail.trim().slice(0, 500)
      : "";
    const ref = eventRef(db, eventId);
    const snapshot = await ref.get();
    if (!snapshot.exists) throw new HttpsError("not-found", "Event not found.");
    const current = snapshot.data() || {};
    if (current.creatorId === actor) {
      throw new HttpsError(
        "failed-precondition",
        "You cannot report your own Event.",
      );
    }
    const reportRef = ref.collection("reports").doc(actor);
    const prior = await reportRef.get();
    if (prior.exists) {
      const previous = prior.data() || {};
      await reportRef.set({
        category,
        detail: detail || previous.detail || null,
        actorId: previous.actorId || actor,
        targetId: previous.targetId || eventId,
        creatorId: previous.creatorId || current.creatorId || null,
        status: previous.status || "open",
        createdAt: previous.createdAt || FieldValue.serverTimestamp(),
        updatedAt: FieldValue.serverTimestamp(),
        repeatCount: (Number(previous.repeatCount) || 1) + 1,
      });
      return { ok: true, alreadyReported: true };
    }
    const gate = await enforceEventReportRateLimit(actor);
    if (!gate.allowed) {
      throw new HttpsError("resource-exhausted", gate.message);
    }
    await reportRef.set({
      category,
      detail: detail || null,
      actorId: actor,
      targetId: eventId,
      creatorId: current.creatorId || null,
      status: "open",
      createdAt: FieldValue.serverTimestamp(),
      updatedAt: FieldValue.serverTimestamp(),
      repeatCount: 1,
    });
    // Phase 10 — queue the event report for triage.
    await enqueueModerationCase({
      db,
      FieldValue,
      type: "event",
      targetId: eventId,
      reporterId: actor,
      creatorId: current.creatorId || null,
      reason: category,
      details: detail || null,
      sourcePath: `events/${eventId}/reports/${actor}`,
    });
    return { ok: true, alreadyReported: false };
  }

  // §14.6 — thin abuse gate on the report queue itself: the cost of a false
  // positive is a rejected report, the cost of no limit is a triage queue
  // nobody can clear.
  async function enforceEventReportRateLimit(actor, now = Date.now()) {
    const doc = db.collection("eventReportRate").doc(actor);
    const windowMs = 60 * 60 * 1000;
    const maxPerWindow = 10;
    return db.runTransaction(async (transaction) => {
      const snapshot = await transaction.get(doc);
      const startedAt = Number(snapshot.data()?.startedAt) || 0;
      const count = Number(snapshot.data()?.count) || 0;
      const elapsed = now - startedAt;
      if (elapsed > windowMs || elapsed < 0) {
        transaction.set(doc, { startedAt: now, count: 1 });
        return { allowed: true };
      }
      if (count >= maxPerWindow) {
        return {
          allowed: false,
          message: "You have sent a few reports already. Try again later.",
        };
      }
      transaction.set(doc, { startedAt, count: count + 1 });
      return { allowed: true };
    });
  }

  return {
    saveEventDraft,
    previewEvent,
    publishEvent,
    cancelEvent,
    endEvent,
    archiveEvent,
    deleteEventDraft,
    joinEvent,
    leaveEvent,
    submitEventResponse,
    resolveEvent,
    processEventLifecycle,
    getEventAnalytics,
    getGroupEvents,
    addEventComment,
    reactToEvent,
    crosspostEvent,
    getEventCreationQuota,
    reportEvent,
  };
}

module.exports = {
  EVENT_TYPES,
  MAX_DURATION_MS,
  MIN_DURATION_MS,
  EVENT_SCOPES,
  STATUSES,
  TEMPLATES,
  TRANSITIONS,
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
  CHALLENGE_KINDS,
  COMPARISON_TYPES,
  normalizeEventType,
  normalizeEventStatus,
  REPORT_EVENT_CATEGORIES,
};
