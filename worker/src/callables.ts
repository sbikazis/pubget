import { verifyFirebaseIdToken } from "./firebaseAuth";
import {
  createFirestoreGateway, FieldValue, FirestoreWriteError, Timestamp,
} from "./firestoreGateway";
import { CallableError } from "./coreReads";
import economyModule from "../../functions/src/economyDomain.js";
import achievementsModule from "../../functions/src/achievementsDomain.js";
import groupChatModule from "../../functions/src/groupChat.js";
import privateChatModule from "../../functions/src/privateChat.js";
import socialGraphModule from "../../functions/src/socialGraph.js";
import groupsDomainModule from "../../functions/src/groupsDomain.js";
import animeCatalogModule from "../../functions/src/animeCatalogDomain.js";
import { createChatMediaDiscarder, createChatMediaRegistrar } from "./chatMedia";
import eventsDomainModule from "../../functions/src/eventsDomain.js";
import fanWorksDomainModule from "../../functions/src/fanWorksDomain.js";
import kirariDomainModule from "../../functions/src/kirariDomain.js";
import fanWorksStorageModule from "../../functions/src/fanWorksStorage.js";
import animeHubDomainModule from "../../functions/src/animeHubDomain.js";
import animeListsDomainModule from "../../functions/src/animeListsDomain.js";
import editsDomainModule from "../../functions/src/editsDomain.js";
import notificationCallablesModule from "../../functions/src/notificationCallables.js";
import notificationBuilderModule from "../../functions/src/notificationBuilder.js";
import gamesDomainModule from "../../functions/src/gamesDomain.js";
import mafiaDomainModule from "../../functions/src/mafia/mafiaDomain.js";
import mafiaActionsModule from "./mafiaActionsWorker.js";
import mafiaLeaveModule from "./mafiaLeaveWorker.js";
import { createGroupDisband, runGroupDisbandRecoveryBatch } from "./groupDisband";
import homeSectionsModule from "./homeSectionsWorker.js";
import mafiaHistoryModule from "./mafiaHistoryWorker.js";
import mafiaWinModule from "./mafiaWinWorker.js";
import mafiaRewardModule from "./mafiaRewardWorker.js";
import chatCardsModule from "./chatCardWorker.js";
import phaseSchedulerModule from "./phaseSchedulerWorker.js";
import nightResolverModule from "./nightResolverWorker.js";
import voteResolverModule from "./voteResolverWorker.js";
import mafiaDisconnectModule from "./mafiaDisconnectWorker.js";
import { createWorkerMessaging } from "./fcmMessaging";

// The callable bridge owns the HTTP mapping for domain errors, so expose the
// error class its tests use to simulate domain failures.
export { CallableError };

const { createEconomyDomain } = economyModule as any;
const { createAchievementsDomain } = achievementsModule as any;
const { createGroupChat } = groupChatModule as any;
const { createPrivateChat } = privateChatModule as any;
const { createSocialGraph } = socialGraphModule as any;
const { createGroupsDomain } = groupsDomainModule as any;
const { createAnimeCatalogDomain } = animeCatalogModule as any;
const { createEventsDomain } = eventsDomainModule as any;
const { createFanWorksDomain } = fanWorksDomainModule as any;
const { createKirariDomain } = kirariDomainModule as any;
const { buildMediaPath, maxBytesFor, DOCUMENT_MIME } = fanWorksStorageModule as any;
const { createAnimeHubDomain } = animeHubDomainModule as any;
const { createAnimeListsDomain } = animeListsDomainModule as any;
const { createEditsDomain } = editsDomainModule as any;
const { createNotificationCallables } = notificationCallablesModule as any;
const { createNotificationBuilder } = notificationBuilderModule as any;
const { createGamesDomain } = gamesDomainModule as any;
const { createMafiaDomain } = mafiaDomainModule as any;
const { createMafiaActions } = mafiaActionsModule as any;
const { createMafiaLeaveGame } = mafiaLeaveModule as any;
const { createHomeSections } = homeSectionsModule as any;
const { createHistoryWriter } = mafiaHistoryModule as any;
const {
  checkWinCondition: workerCheckWinCondition,
  recoverFinishedGame: workerRecoverFinishedGame,
} = mafiaWinModule as any;
const { distributeRewards: workerDistributeRewards } = mafiaRewardModule as any;
const chatCards = chatCardsModule as any;
const { createMafiaPhaseScheduler } = phaseSchedulerModule as any;
const { createNightResolver } = nightResolverModule as any;
const { createVoteResolver } = voteResolverModule as any;
const { createMafiaDisconnectHandler } = mafiaDisconnectModule as any;

const CORS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "POST, OPTIONS",
  "access-control-allow-headers": "Authorization, Content-Type",
};

export interface CallableEnv {
  FIREBASE_PROJECT_ID: string;
  FIREBASE_STORAGE_BUCKET?: string;
  FIRESTORE_SERVICE_ACCOUNT_EMAIL: string;
  FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: string;
  MEDIA_BUCKET?: R2Bucket;
  MEDIA_SIGNING_SECRET?: string;
}

type VerifiedIdentity = { uid: string; claims?: Record<string, unknown> };
type CallableFunction = (request: {
  auth: { uid: string; token: Record<string, unknown> };
  data: Record<string, unknown>;
}) => Promise<unknown>;

export interface CallableDependencies {
  verifyToken?: (
    token: string,
    projectId: string,
  ) => Promise<VerifiedIdentity | null>;
  createDb?: (env: CallableEnv) => Promise<unknown>;
  createDomains?: (db: unknown, env: CallableEnv) => Record<string, CallableFunction>;
}

const GROUP_CHAT_ROUTES: Record<string, string> = {
  sendGroupMessage: "sendMessage",
  editGroupMessage: "editMessage",
  deleteGroupMessage: "deleteMessage",
  pinGroupMessage: "pinMessage",
  addGroupMessageReaction: "addReaction",
  markGroupMessagesRead: "markMessagesRead",
  markGroupMessagesDelivered: "markMessagesDelivered",
  updateGroupChatBackground: "updateBackground",
  forwardGroupMessage: "forwardMessage",
  reportGroupMessage: "reportMessage",
};

const PRIVATE_CHAT_ROUTES: Record<string, string> = {
  startPrivateChat: "startPrivateChat",
  sendPrivateMessage: "sendPrivateMessage",
  deletePrivateMessage: "deleteMessage",
  editPrivateMessage: "editMessage",
  pinPrivateMessage: "pinMessage",
  addPrivateMessageReaction: "addReaction",
  reportPrivateMessage: "reportMessage",
  markPrivateMessagesRead: "markMessagesRead",
  markPrivateMessagesDelivered: "markMessagesDelivered",
  deletePrivateChat: "deleteChat",
};

const CHAT_MEDIA_ROUTES: Record<string, string> = {
  registerChatMedia: "register",
  discardChatMedia: "discard",
};

const SOCIAL_ROUTES: Record<string, string> = {
  giveRespect: "giveRespect",
  sendFriendRequest: "sendFriendRequest",
  cancelFriendRequest: "cancelFriendRequest",
  respondToFriendRequest: "respondToFriendRequest",
  removeFriend: "removeFriend",
  blockUser: "blockUser",
  unblockUser: "unblockUser",
};

// Group administration callables whose logic already lives in groupsDomain.
// `disbandGroup` is intentionally absent: its Firebase Storage prefix delete
// needs a dedicated Worker route rather than this generic domain bridge.
const GROUP_ADMIN_ROUTES: Record<string, string> = {
  joinGroup: "joinGroup",
  requestToJoin: "requestToJoin",
  leaveGroup: "leaveGroup",
  updateGroupSettings: "updateGroupSettings",
  promoteGroup: "promoteGroup",
  createGroupInvite: "createInvite",
  updateRolePermissions: "updateRolePermissions",
  changeRole: "changeRole",
  kickMember: "kickMember",
  banMember: "banMember",
  transferOwnership: "transferOwnership",
  acceptJoinRequest: "acceptJoinRequest",
  rejectJoinRequest: "rejectJoinRequest",
  unbanMember: "unbanMember",
  warnMember: "warnMember",
  prepareOwnershipTransfer: "prepareOwnershipTransfer",
  reserveRoleplayCharacter: "reserveRoleplayCharacter",
  releaseRoleplayCharacter: "releaseRoleplayCharacter",
  browseAnimeCatalog: "browseAnimeCatalog",
  browseRoleplayCharacters: "browseRoleplayCharacters",
  reservedGroupCharacters: "reservedCharacterKeys",
};


// Event lifecycle and interaction callables.
const EVENT_ROUTES: Record<string, string> = {
  saveEventDraft: "saveEventDraft",
  publishEvent: "publishEvent",
  cancelEvent: "cancelEvent",
  endEvent: "endEvent",
  archiveEvent: "archiveEvent",
  deleteEventDraft: "deleteEventDraft",
  joinEvent: "joinEvent",
  leaveEvent: "leaveEvent",
  submitEventResponse: "submitEventResponse",
  previewEvent: "previewEvent",
  resolveEvent: "resolveEvent",
  getEventAnalytics: "getEventAnalytics",
  getGroupEvents: "getGroupEvents",
  addEventComment: "addEventComment",
  reactToEvent: "reactToEvent",
  crosspostEvent: "crosspostEvent",
  getEventCreationQuota: "getEventCreationQuota",
  reportEvent: "reportEvent",
};

// Fan Works lifecycle, media grants and engagement callables.
const FAN_WORK_ROUTES: Record<string, string> = {
  saveFanWorkDraft: "saveFanWorkDraft",
  publishFanWork: "publishFanWork",
  revisePublishedFanWork: "revisePublishedFanWork",
  requestFanWorkRemoval: "requestFanWorkRemoval",
  archiveFanWork: "archiveFanWork",
  deleteFanWorkDraft: "deleteFanWorkDraft",
  startFanWorkMediaUpload: "startFanWorkMediaUpload",
  confirmFanWorkMedia: "confirmFanWorkMedia",
  getFanWorkDocumentAccess: "getFanWorkDocumentAccess",
  saveFanWorkReadingProgress: "saveFanWorkReadingProgress",
  markFanWorkAsRead: "markFanWorkAsRead",
  likeFanWork: "likeFanWork",
  bookmarkFanWork: "bookmarkFanWork",
  reportFanWork: "reportFanWork",
  rateFanWork: "rateFanWork",
  addFanWorkComment: "commentFanWork",
  fanWorkCommentAction: "fanWorkCommentAction",
};

// Kirari publishing, feed, moderation and engagement callables.
const KIRARI_ROUTES: Record<string, string> = {
  startKirariUpload: "startUpload",
  finalizeKirariUpload: "finalizeUpload",
  retryKirariProcessing: "retryProcessing",
  cancelKirariUpload: "cancelUpload",
  deleteKirariReel: "deleteReel",
  kirariAction: "action",
  addKirariComment: "addComment",
  kirariCommentAction: "commentAction",
  startKirariPlayback: "startPlayback",
  recordKirariPlayback: "recordPlayback",
  getKirariFeed: "getFeed",
  getKirariHashtagFeed: "getHashtagFeed",
  getKirariAudioLibrary: "getAudioLibrary",
  getKirariAudioTrack: "getAudioTrack",
  reportKirariAudioTrack: "reportAudioTrack",
  reviewKirariAudioTrack: "reviewAudioTrack",
  publishKirariAudioTrack: "publishAudioTrack",
  getKirariComments: "getComments",
  getKirariReelsByAudio: "getReelsByAudio",
  getKirariReelsByEntity: "getReelsByEntity",
  getKirariCreatorReels: "getCreatorReels",
  getKirariCreatorAnalytics: "getCreatorAnalytics",
  getSavedKirariReels: "getSavedReels",
  getKirariReel: "getReel",
  reviewKirariContent: "reviewContent",
  getKirariModerationQueue: "getModerationQueue",
  setKirariCreatorMute: "setCreatorMute",
  resetKirariRecommendationProfile: "resetRecommendationProfile",
  submitKirariAppeal: "submitKirariAppeal",
  getKirariAppealStatus: "getKirariAppealStatus",
  resolveKirariAppeal: "resolveKirariAppeal",
};
const ANIME_HUB_ROUTES: Record<string, string> = {
  upsertAnimeRating: "upsertAnimeRating",
  deleteAnimeRating: "deleteAnimeRating",
  reportAnimeReview: "reportAnimeReview",
  reportAnime: "reportAnime",
  getAnimeCommunityStats: "getAnimeCommunityStats",
  postCharacterDiscussion: "postCharacterDiscussion",
  deleteCharacterDiscussion: "deleteCharacterDiscussion",
};
const ECONOMY_ROUTES: Record<string, string> = {
  getPremiumEntitlement: "getPremiumEntitlement",
  restorePremiumPurchases: "restorePremiumPurchases",
  redeemPremiumCode: "redeemPremiumCode",
  purchaseStoreItem: "purchaseStoreItem",
  equipCosmetic: "equipCosmetic",
  unequipCosmetic: "unequipCosmetic",
  claimEconomyReward: "claimEconomyReward",
};

const NOTIFICATION_ROUTES: Record<string, string> = {
  registerFcmToken: "registerToken",
  unregisterFcmToken: "unregisterToken",
  markNotificationRead: "markRead",
  markAllNotificationsRead: "markAllRead",
  deleteNotification: "deleteNotification",
};

const GAME_ROUTES: Record<string, string> = {
  createGame: "createGame",
  initializeGame: "initializeGame",
  joinGame: "joinGame",
  leaveGame: "leaveGame",
  startGame: "startGame",
  submitGameAction: "submitGameAction",
  endGame: "endGame",
  cancelGame: "cancelGame",
  searchAnimeCatalog: "searchAnimeCatalog",
  searchCharacterCatalog: "searchCharacterCatalog",
};

const MAFIA_ROUTES: Record<string, string> = {
  createMafiaGame: "mafia.createMafiaGame",
  joinMafiaGame: "mafia.joinMafiaGame",
  startMafiaGame: "mafia.startMafiaGame",
  submitMafiaAction: "mafiaActions.submitMafiaAction",
  sendMafiaChat: "mafiaActions.sendMafiaChat",
  heartbeatMafia: "mafiaActions.heartbeatMafia",
  leaveMafiaGame: "mafiaLeave.leaveMafiaGame",
};

const GROUP_DISBAND_ROUTES: Record<string, string> = {
  disbandGroup: "groupDisband.disbandGroup",
};

const ANIME_LIST_ROUTES: Record<string, string> = {
  getAnimeList: "getAnimeList",
  setAnimeListEntry: "setAnimeListEntry",
  syncAnimeFavorites: "syncAnimeFavorites",
  removeAnimeListEntry: "removeAnimeListEntry",
  getCharacterFavorites: "getCharacterFavorites",
  setCharacterFavorite: "setCharacterFavorite",
  getCustomAnimeLists: "getCustomAnimeLists",
  getCustomAnimeList: "getCustomAnimeList",
  createCustomAnimeList: "createCustomAnimeList",
  updateCustomAnimeList: "updateCustomAnimeList",
  deleteCustomAnimeList: "deleteCustomAnimeList",
  addAnimeToCustomList: "addAnimeToCustomList",
  removeAnimeFromCustomList: "removeAnimeFromCustomList",
  getCustomListsForAnime: "getCustomListsForAnime",
};

const EDIT_ROUTES: Record<string, string> = {
  startEditUpload: "startUpload",
  finalizeEditUpload: "finalizeUpload",
  retryEditProcessing: "retryProcessing",
  repostEdit: "repost",
  deleteEdit: "deleteEdit",
  likeEdit: "like",
  addEditComment: "comment",
  startEditPlayback: "startPlayback",
  recordEditView: "recordView",
  recordEditSignal: "signal",
  editCommentAction: "commentAction",
  getEditFeed: "getEditFeed",
  muteReelCreator: "muteReelCreator",
  listSavedReels: "listSavedReels",
  reportEdit: "reportEdit",
  startReelUpload: "startUpload",
  finalizeReelUpload: "finalizeUpload",
  retryReelProcessing: "retryProcessing",
  repostReel: "repost",
  deleteReel: "deleteEdit",
  likeReel: "like",
  addReelComment: "comment",
  startReelPlayback: "startPlayback",
  recordReelView: "recordView",
  recordReelSignal: "signal",
  reelCommentAction: "commentAction",
  getReelFeed: "getEditFeed",
  reportReel: "reportEdit",
};

export const CALLABLE_PATH_PREFIX = "/callables/";

// Public Kirari reads are the only callable routes that may run without a
// Firebase identity. The domain still applies publication, privacy and
// block/mute visibility rules; writes and private reads stay authenticated.
export const PUBLIC_CALLABLE_ROUTES = new Set([
  "getKirariFeed",
  "getKirariHashtagFeed",
  "getKirariReel",
  "getKirariReelsByAudio",
  "getKirariReelsByEntity",
  "getKirariCreatorReels",
  "getKirariAudioLibrary",
  "getKirariAudioTrack",
  "getKirariComments",
]);

export const CALLABLE_ROUTES: Record<string, string> = {
  ...Object.fromEntries(
    Object.entries(GROUP_CHAT_ROUTES).map(([route, method]) => [route, `groupChat.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(PRIVATE_CHAT_ROUTES).map(([route, method]) => [route, `privateChat.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(SOCIAL_ROUTES).map(([route, method]) => [route, `social.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(GROUP_ADMIN_ROUTES).map(([route, method]) => [route, `groups.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(CHAT_MEDIA_ROUTES).map(([route, method]) => [route, `chatMedia.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(EVENT_ROUTES).map(([route, method]) => [route, `events.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(FAN_WORK_ROUTES).map(([route, method]) => [route, `fanWorks.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(KIRARI_ROUTES).map(([route, method]) => [route, `kirari.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(ANIME_HUB_ROUTES).map(([route, method]) => [route, `animeHub.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(ANIME_LIST_ROUTES).map(([route, method]) => [route, `animeLists.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(ECONOMY_ROUTES).map(([route, method]) => [route, `economy.${method}`]),
  ),
  ...Object.fromEntries(
    Object.entries(NOTIFICATION_ROUTES).map(
      ([route, method]) => [route, `notifications.${method}`],
    ),
  ),
  ...Object.fromEntries(
    Object.entries(GAME_ROUTES).map(([route, method]) => [route, `games.${method}`]),
  ),
  ...MAFIA_ROUTES,
  ...GROUP_DISBAND_ROUTES,
  ...Object.fromEntries(
    Object.entries(EDIT_ROUTES).map(([route, method]) => [route, `edits.${method}`]),
  ),
  getHomeSections: "homeSections.getHomeSections",
};

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...CORS },
  });
}

function statusForCode(code: unknown): number {
  switch (typeof code === "string" ? code : "") {
    case "unauthenticated":
      return 401;
    case "permission-denied":
      return 403;
    case "not-found":
      return 404;
    case "aborted":
    case "already-exists":
      return 409;
    case "resource-exhausted":
    case "quota-exceeded":
      return 429;
    case "invalid-argument":
    case "failed-precondition":
    case "cancelled":
      return 400;
    default:
      return 503;
  }
}

function statusForFirestoreStatus(status: number): number {
  if (status === 400) return 400;
  if (status === 401) return 401;
  if (status === 403) return 403;
  if (status === 404) return 404;
  if (status === 409) return 409;
  if (status === 429) return 429;
  return 503;
}

function codeForFirestoreStatus(status: number): string {
  if (status === 400) return "invalid-argument";
  if (status === 401) return "unauthenticated";
  if (status === 403) return "permission-denied";
  if (status === 404) return "not-found";
  if (status === 409) return "aborted";
  if (status === 429) return "resource-exhausted";
  return "unavailable";
}

/** GCS-shaped adapter: the domain only needs `file(key).copy(...)`. */
function createLegacyGroupStorage(env: CallableEnv) {
  const bucket = env.FIREBASE_STORAGE_BUCKET ||
    `${env.FIREBASE_PROJECT_ID}.firebasestorage.app`;
  return {
    async deletePrefix(prefix: string) {
      const token = await getGoogleAccessToken(
        env.FIRESTORE_SERVICE_ACCOUNT_EMAIL,
        env.FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY.replace(/\\n/g, "\n"),
        ["https://www.googleapis.com/auth/devstorage.read_write"],
      );
      let pageToken: string | undefined;
      do {
        const url = new URL(
          `https://storage.googleapis.com/storage/v1/b/${encodeURIComponent(bucket)}/o`,
        );
        url.searchParams.set("prefix", prefix);
        url.searchParams.set("maxResults", "1000");
        if (pageToken) url.searchParams.set("pageToken", pageToken);
        const response = await fetch(url.toString(), {
          headers: { Authorization: `Bearer ${token}` },
        });
        if (!response.ok) {
          throw new Error(`Legacy group media listing failed (${response.status}).`);
        }
        const result = await response.json() as {
          items?: Array<{ name?: string }>;
          nextPageToken?: string;
        };
        const names = (result.items ?? [])
          .map((item) => item.name)
          .filter((name): name is string => Boolean(name && name.startsWith(prefix)));
        for (let offset = 0; offset < names.length; offset += 25) {
          const responses = await Promise.all(names.slice(offset, offset + 25).map((name) =>
            fetch(
              `https://storage.googleapis.com/storage/v1/b/${encodeURIComponent(bucket)}/o/${encodeURIComponent(name)}`,
              {
                method: "DELETE",
                headers: { Authorization: `Bearer ${token}` },
              },
            ),
          ));
          const failure = responses.find((response) => !response.ok && response.status !== 404);
          if (failure) {
            throw new Error(`Legacy group media deletion failed (${failure.status}).`);
          }
        }
        pageToken = result.nextPageToken;
      } while (pageToken);
    },
  };
}

function createGcsLikeBucket(r2: R2Bucket | undefined) {
  if (!r2) return undefined;
  return {
    file(key: string) {
      return {
        key,
        async copy(destination: { key: string }) {
          await r2.copy(key, destination.key);
        },
      };
    },
  };
}


// HMAC capabilities stay inside the Worker. Clients receive only short-lived
// R2 upload/read URLs; the signing secret is never exposed to Firebase clients.
async function signMediaCapability(env: CallableEnv, message: string): Promise<string> {
  const bytes = Uint8Array.from(
    (env.MEDIA_SIGNING_SECRET ?? "").match(/.{2}/g) ?? [],
    (value) => Number.parseInt(value, 16),
  );
  if (bytes.length !== 32) throw new Error("MEDIA_SIGNING_SECRET must be 32-byte hex.");
  const key = await crypto.subtle.importKey(
    "raw", bytes, { name: "HMAC", hash: "SHA-256" }, false, ["sign"],
  );
  const digest = new Uint8Array(
    await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message)),
  );
  return Array.from(digest, (value) => value.toString(16).padStart(2, "0")).join("");
}

function createFanWorksSigner(env: CallableEnv) {
  const origin = "https://pubget-media.pubget.workers.dev";
  return {
    async metadata(path: string) {
      const object = await env.MEDIA_BUCKET?.head(path);
      if (!object) return null;
      return {
        contentType: object.httpMetadata?.contentType ?? "application/octet-stream",
        size: object.size,
      };
    },
    async signResumableUpload(input: Record<string, any>) {
      const path = buildMediaPath(input);
      if (!path || !env.MEDIA_BUCKET) throw new CallableError("failed-precondition", "Fan Work storage is not configured.");
      const mime = input.mime || DOCUMENT_MIME;
      const maxBytes = maxBytesFor(mime);
      const expires = Math.floor(Date.now() / 1000) + 900;
      const upload = await env.MEDIA_BUCKET.createMultipartUpload(path, {
        httpMetadata: { contentType: mime, cacheControl: "private, no-store" },
        customMetadata: { mediaKind: "fan-work-document", pipeline: "fanworks-r2-v1" },
      });
      await env.MEDIA_BUCKET.put(`_fanworks-sessions/${encodeURIComponent(upload.uploadId)}.json`, "[]", {
        httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" },
      });
      const signature = await signMediaCapability(
        env, [path, upload.uploadId, maxBytes, expires].join("\n"),
      );
      const sessionUri = `${origin}/fanworks/session/${encodeURIComponent(path)}?uploadId=${encodeURIComponent(upload.uploadId)}&size=${maxBytes}&expires=${expires}&signature=${signature}`;
      return { sessionUri, path, mime, maxBytes, expiresAt: expires * 1000 };
    },
    async signWriteUrl(input: Record<string, any>) {
      const path = buildMediaPath(input);
      if (!path || !env.MEDIA_BUCKET) throw new CallableError("failed-precondition", "Fan Work storage is not configured.");
      const mime = String(input.mime || "");
      const maxBytes = maxBytesFor(mime);
      const expires = Math.floor(Date.now() / 1000) + 900;
      const signature = await signMediaCapability(
        env, [path, mime, maxBytes, expires].join("\n"),
      );
      const uploadUrl = `${origin}/fanworks/upload/${encodeURIComponent(path)}?contentType=${encodeURIComponent(mime)}&size=${maxBytes}&expires=${expires}&signature=${signature}`;
      return { url: uploadUrl, path, mime, maxBytes, expiresAt: expires * 1000 };
    },
    async signReadUrl({ path, inline = true }: { path: string; inline?: boolean }) {
      if (!path.startsWith("fan_works/") || path.includes("..")) {
        throw new CallableError("invalid-argument", "Invalid Fan Work read path.");
      }
      const expires = Math.floor(Date.now() / 1000) + 180;
      const disposition = inline ? "inline" : "attachment";
      const signature = await signMediaCapability(
        env, [path, "read", expires, disposition].join("\n"),
      );
      return {
        url: `${origin}/fanworks/read/${encodeURIComponent(path)}?expires=${expires}&disposition=${disposition}&signature=${signature}`,
        expiresAt: expires * 1000,
      };
    },
  };
}

function createKirariR2Bucket(env: CallableEnv) {
  const r2 = env.MEDIA_BUCKET;
  if (!r2) throw new CallableError("failed-precondition", "Kirari media storage is not configured.");
  return {
    file(key: string) {
      return {
        async exists() {
          return [Boolean(await r2.head(key))];
        },
        async getMetadata() {
          const object = await r2.head(key);
          if (!object) {
            const error = new Error("Kirari R2 object not found.") as Error & { code?: number };
            error.code = 404;
            throw error;
          }
          return [{
            size: String(object.size),
            contentType: object.httpMetadata?.contentType ?? "application/octet-stream",
            metadata: object.customMetadata ?? {},
          }];
        },
        async delete(_options?: { ignoreNotFound?: boolean }) {
          await r2.delete(key);
        },
        async getSignedUrl(options: { action: string; expires: number }) {
          const expires = Math.floor(options.expires / 1000);
          const signature = await signMediaCapability(env, `${key}\n${expires}`);
          return [`https://pubget-media.pubget.workers.dev/kirari/asset?key=${encodeURIComponent(key)}&expires=${expires}&signature=${signature}`];
        },
        async setMetadata(_options: { metadata: Record<string, unknown> }) {
          // R2 playback uses short-lived HMAC URLs, not Firebase download tokens.
          // The signed URL expires quickly; no object rewrite is needed here.
        },
      };
    },
  };
}
function createEditsR2Bucket(r2: R2Bucket | undefined) {
  if (!r2) throw new CallableError("failed-precondition", "Edits media storage is not configured.");
  return {
    file(key: string) {
      return {
        async exists() {
          return [Boolean(await r2.head(key))];
        },
        async getMetadata() {
          const object = await r2.head(key);
          if (!object) {
            const error = new Error("Edits R2 object not found.") as Error & { code?: number };
            error.code = 404;
            throw error;
          }
          return [{
            size: String(object.size),
            contentType: object.httpMetadata?.contentType ?? "application/octet-stream",
          }];
        },
        async delete(_options?: { ignoreNotFound?: boolean }) {
          await r2.delete(key);
        },
      };
    },
  };
}

export function defaultDomains(db: unknown, env: CallableEnv): Record<string, CallableFunction> {
  const economy = createEconomyDomain({ db, FieldValue, HttpsError: CallableError });
  const achievements = createAchievementsDomain({
    db,
    economy,
    FieldValue,
    HttpsError: CallableError,
  });
  const groupChat = createGroupChat({
    db,
    FieldValue,
    HttpsError: CallableError,
    bucket: createGcsLikeBucket(env.MEDIA_BUCKET),
    randomUUID: () => crypto.randomUUID(),
    achievements,
  });
  const privateChat = createPrivateChat({
    db,
    FieldValue,
    HttpsError: CallableError,
  });
  const social = createSocialGraph({
    db,
    FieldValue,
    HttpsError: CallableError,
    achievements,
  });
  const catalog = createAnimeCatalogDomain({ db });
  const groups = createGroupsDomain({
    db,
    FieldValue,
    HttpsError: CallableError,
    randomUUID: () => crypto.randomUUID(),
    achievements,
    catalog,
  });
  const chatMedia = createChatMediaRegistrar({
    db,
    bucket: env.MEDIA_BUCKET,
    FieldValue,
    HttpsError: CallableError,
  });
  const discardChatMedia = createChatMediaDiscarder({
    db, bucket: env.MEDIA_BUCKET, FieldValue, HttpsError: CallableError,
  });
  const events = createEventsDomain({
    db, FieldValue, HttpsError: CallableError, economy, achievements,
  });
  const fanWorksSigner = createFanWorksSigner(env);
  const fanWorks = createFanWorksDomain({
    db, FieldValue, HttpsError: CallableError,
    storage: fanWorksSigner, signer: fanWorksSigner, economy, achievements,
  });
  const kirari = createKirariDomain({
    db, FieldValue, HttpsError: CallableError,
    bucket: createKirariR2Bucket(env),
    // The Firebase FFmpeg trigger cannot deploy on the current Spark plan.
    // Publish the original R2 source instead; text-flagged uploads enter review.
    processVideo: null,
    sourceFallback: true,
    catalog,
  });
  const animeHub = createAnimeHubDomain({ db, FieldValue, HttpsError: CallableError });
  const animeLists = createAnimeListsDomain({ db, FieldValue, HttpsError: CallableError });
  const edits = createEditsDomain({
    db, FieldValue, HttpsError: CallableError, achievements,
    r2Bucket: createEditsR2Bucket(env.MEDIA_BUCKET),
  });
  const notifications = createNotificationCallables({
    db, FieldValue, HttpsError: CallableError,
  });
  // Push delivery uses the same service-account key as Firestore, narrowed to
  // the FCM scope. Notification persistence and idempotency stay untouched.
  const notificationBuilder = createNotificationBuilder({
    db,
    FieldValue,
    messaging: createWorkerMessaging(env),
  });
  const games = createGamesDomain({
    db, FieldValue, HttpsError: CallableError,
    notificationBuilder,
    economy,
    achievements,
    catalog,
  });
  const mafia = createMafiaDomain({
    db, FieldValue, Timestamp, HttpsError: CallableError, notificationBuilder,
  });
  // Master Spec §13: win detection, history and rewards are server-owned.
  // The Worker uses the same contracts as Functions, with injected services
  // instead of firebase-admin singletons.
  const mafiaHistory = createHistoryWriter({ db, FieldValue });
  const checkWinCondition = (gameId: string, gameData: any) =>
    workerCheckWinCondition(gameId, gameData, {
      db,
      FieldValue,
      writeHistory: (
        id: string,
        gameRef: any,
        winner: string | null,
        playersSnap: any,
      ) => mafiaHistory.writeHistory(id, gameRef, winner, playersSnap),
      distributeRewards: (
        id: string,
        gameRef: any,
        winner: string | null,
        playersSnap: any,
      ) =>
        workerDistributeRewards(id, gameRef, winner, playersSnap, {
          economy,
          achievements,
          FieldValue,
        }),
      postFromActivity: chatCards.postFromActivity,
    });
  const recoverFinishedGame = (gameId: string, gameData: any) =>
    workerRecoverFinishedGame(gameId, gameData, {
      db,
      FieldValue,
      writeHistory: (
        id: string,
        gameRef: any,
        winner: string | null,
        playersSnap: any,
      ) => mafiaHistory.writeHistory(id, gameRef, winner, playersSnap),
      distributeRewards: (
        id: string,
        gameRef: any,
        winner: string | null,
        playersSnap: any,
      ) =>
        workerDistributeRewards(id, gameRef, winner, playersSnap, {
          economy,
          achievements,
          FieldValue,
        }),
      postFromActivity: chatCards.postFromActivity,
    });
  const mafiaActions = createMafiaActions({
    db, FieldValue, Timestamp, HttpsError: CallableError, checkWinCondition,
  });
  const mafiaLeave = createMafiaLeaveGame({
    db, FieldValue, HttpsError: CallableError, checkWinCondition,
  });
  const legacyGroupStorage = createLegacyGroupStorage(env);
  const groupDisband = createGroupDisband({
    db,
    FieldValue,
    HttpsError: CallableError,
    bucket: env.MEDIA_BUCKET,
    legacyStorage: legacyGroupStorage,
  });
  const homeSections = createHomeSections({ db, HttpsError: CallableError });
  return {
    economy,
    groupChat, privateChat, social, groups, chatMedia: { register: chatMedia, discard: discardChatMedia },
    events, fanWorks, kirari, animeHub, animeLists, edits, notifications, games,
    mafia, mafiaActions, mafiaLeave, groupDisband, homeSections,
    checkWinCondition,
    recoverFinishedGame,
  } as any;
}

/**
 * Master Spec §12.1/§13.4: timers and recovery are server-owned. The Worker's
 * scheduled handler calls this so expired lobbies/games and Mafia phases keep
 * advancing without a billable Firebase Functions schedule.
 */
export async function runGameSchedulers(
  env: CallableEnv,
  options: { refreshKirariTrending?: boolean } = {},
) {
  const db = await createFirestoreGateway(env);
  const domains = defaultDomains(db, env);
  const night = createNightResolver({
    db,
    FieldValue,
    postFromActivity: chatCards.postFromActivity,
  });
  const votes = createVoteResolver({ db, FieldValue, Timestamp });
  const scheduler = createMafiaPhaseScheduler({
    db,
    FieldValue,
    Timestamp,
    resolveNight: night.resolveNight,
    resolveVotes: votes.resolveVotes,
    checkWinCondition: domains.checkWinCondition,
    recoverFinishedGame: domains.recoverFinishedGame,
    postFromActivity: chatCards.postFromActivity,
  });

  // Group deletion recovery runs before unrelated game maintenance. A
  // game scheduler outage must not strand a group behind deletionPending.
  let groupDisbandRecovery: {
    scanned: number;
    resumed: number;
    failed: number;
    unavailable?: boolean;
  };
  try {
    groupDisbandRecovery = await runGroupDisbandRecoveryBatch({
      db,
      FieldValue,
      HttpsError: CallableError,
      bucket: env.MEDIA_BUCKET,
      legacyStorage: createLegacyGroupStorage(env),
      batchSize: 10,
    });
  } catch (error) {
    console.error("Group disband recovery batch failed", error);
    groupDisbandRecovery = { scanned: 0, resumed: 0, failed: 0, unavailable: true };
  }
  let kirariTrending: unknown;
  if (options.refreshKirariTrending) {
    try {
      kirariTrending = await (domains as any).kirari.refreshTrendingVelocity();
    } catch (error) {
      console.error("Kirari rolling Trending refresh failed", error);
      kirariTrending = { unavailable: true };
    }
  }
  const expired = await domains.games.processExpiredGames();
  // §13.8: a vanished client must not freeze the table. Mark stale players
  // disconnected/inactive and re-check the winner before advancing phases.
  const disconnect = createMafiaDisconnectHandler({
    db,
    FieldValue,
    Timestamp,
    checkWinCondition: domains.checkWinCondition,
  });
  await disconnect.markDisconnectedPlayers();
  await scheduler.processPhaseTransitions();
  return {
    expired,
    groupDisbandRecovery,
    ...(kirariTrending === undefined ? {} : { kirariTrending }),
  };
}

/**
 * Authenticated bridge for write callables that used to require Firebase
 * Functions. The domain modules are imported unchanged from `functions/src`,
 * so request/response contracts cannot drift from the old callables.
 */
export function createCallableHandler(dependencies: CallableDependencies = {}) {
  const verifyToken = dependencies.verifyToken ?? (async (token, projectId) => {
    const result = await verifyFirebaseIdToken(token, projectId);
    return result ? { uid: result.uid, claims: result.claims } : null;
  });
  const createDb = dependencies.createDb ?? (async (env) => createFirestoreGateway(env));
  const makeDomains = dependencies.createDomains ?? defaultDomains;

  return async function handleCallablesRequest(
    request: Request,
    env: CallableEnv,
  ): Promise<Response | null> {
    const path = new URL(request.url).pathname;
    if (!path.startsWith(CALLABLE_PATH_PREFIX)) return null;
    const name = path.slice(CALLABLE_PATH_PREFIX.length);
    if (!Object.hasOwn(CALLABLE_ROUTES, name)) {
      return json({ error: "Unknown callable route.", code: "not-found" }, 404);
    }
    if (request.method !== "POST") return json({ error: "Method not allowed." }, 405);

    const token = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
    let identity: VerifiedIdentity | null;
    if (!token) {
      if (!PUBLIC_CALLABLE_ROUTES.has(name)) {
        return json({ error: "Authentication required.", code: "unauthenticated" }, 401);
      }
      identity = { uid: "", token: {} };
    } else {
      try {
        identity = await verifyToken(token, env.FIREBASE_PROJECT_ID);
      } catch {
        return json({ error: "Authentication could not be verified." }, 503);
      }
      if (!identity?.uid) {
        return json({ error: "Authentication required.", code: "unauthenticated" }, 401);
      }
    }

    let payload: Record<string, unknown> = {};
    try {
      const body = await request.text();
      if (body) {
        const decoded = JSON.parse(body);
        if (decoded && typeof decoded === "object" && !Array.isArray(decoded)) {
          payload = decoded as Record<string, unknown>;
        }
      }
    } catch {
      return json({ error: "Invalid JSON body.", code: "invalid-argument" }, 400);
    }

    try {
      const db = await createDb(env);
      const domains = makeDomains(db, env);
      const [domainName, method] = CALLABLE_ROUTES[name].split(".");
      const domain = domains[domainName];
      if (!domain || typeof domain[method] !== "function") {
        return json({ error: "Callable is not available.", code: "unavailable" }, 503);
      }
      const data = await domain[method]({
        auth: { uid: identity.uid, token: identity.claims ?? {} },
        data: payload,
      });
      // Match the Worker's other JSON routes: the domain result is the body.
      return json(data ?? {});
    } catch (error) {
      if (error instanceof CallableError) {
        const status = statusForCode(error.code);
        const details = error.details;
        const detailCode = details && typeof details === "object" &&
          typeof (details as { code?: unknown }).code === "string"
          ? (details as { code: string }).code
          : error.code;
        return json(
          {
            error: status >= 500 ? "Callable request failed." : error.message,
            code: detailCode,
            firebaseCode: error.code,
          },
          status,
        );
      }
      if (error instanceof FirestoreWriteError) {
        console.error("Firestore gateway request failed", error.message);
        const status = statusForFirestoreStatus(error.status);
        return json(
          {
            error: status >= 500 ? "Database service unavailable." : "Database operation rejected.",
            code: codeForFirestoreStatus(error.status),
          },
          status,
        );
      }
      console.error("Callable request failed", error);
      return json({ error: "Callable request failed." }, 503);
    }
  };
}

export const handleCallablesRequest = createCallableHandler();
