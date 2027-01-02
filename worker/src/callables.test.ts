import { describe, expect, test, vi } from "vitest";
import {
  CallableError, CALLABLE_ROUTES, createCallableHandler, PUBLIC_CALLABLE_ROUTES,
} from "./callables";
import { FirestoreWriteError } from "./firestoreGateway";
import kirariDomainModule from "../../functions/src/kirariDomain.js";

const ORIGIN = "https://pubget-media.pubget.workers.dev";
const env = {
  FIREBASE_PROJECT_ID: "pubget-test",
  FIRESTORE_SERVICE_ACCOUNT_EMAIL: "",
  FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: "",
};

function request(path: string, body?: unknown, token = "id-token"): Request {
  return new Request(`${ORIGIN}${path}`, {
    method: "POST",
    headers: {
      "content-type": "application/json",
      ...(token ? { authorization: `Bearer ${token}` } : {}),
    },
    body: body === undefined ? undefined : JSON.stringify(body),
  });
}

describe("authenticated callable bridge", () => {
  test("routes a chat write to the correct domain method with the verified uid", async () => {
    const sendMessage = vi.fn(async () => ({ messageId: "m1", ok: true }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice", claims: { moderator: true } }),
      createDb: async () => ({}),
      createDomains: () => ({ groupChat: { sendMessage } }),
    });

    const response = await handler(
      request("/callables/sendGroupMessage", { groupId: "g1", messageId: "m1" }),
      env,
    );

    expect(response?.status).toBe(200);
    expect(await response?.json()).toEqual({ messageId: "m1", ok: true });
    expect(sendMessage).toHaveBeenCalledWith({
      auth: { uid: "alice", token: { moderator: true } },
      data: { groupId: "g1", messageId: "m1" },
    });
  });

  test("routes chat media metadata registration through the Worker domain", async () => {
    const register = vi.fn(async () => ({ ok: true, mediaId: "media-1" }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({ chatMedia: { register } }),
    });

    const response = await handler(
      request("/callables/registerChatMedia", {
        scopeType: "privateChats",
        scopeId: "chat-1",
        mediaId: "media-1",
        key: "privateChats/chat-1/alice/photo.png",
        mediaType: "image",
      }),
      env,
    );

    expect(response?.status).toBe(200);
    expect(await response?.json()).toEqual({ ok: true, mediaId: "media-1" });
    expect(register).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: {
        scopeType: "privateChats",
        scopeId: "chat-1",
        mediaId: "media-1",
        key: "privateChats/chat-1/alice/photo.png",
        mediaType: "image",
      },
    });
  });

  test("routes discardChatMedia through the authenticated chat media domain", async () => {
    const discard = vi.fn(async () => ({ ok: true, mediaId: "media-1" }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({ chatMedia: { discard } }),
    });
    const response = await handler(request("/callables/discardChatMedia", {
      scopeType: "groups", scopeId: "group-1", mediaId: "media-1",
    }), env);
    expect(response?.status).toBe(200);
    expect(await response?.json()).toEqual({ ok: true, mediaId: "media-1" });
    expect(discard).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: { scopeType: "groups", scopeId: "group-1", mediaId: "media-1" },
    });
  });

  test("maps domain errors to honest HTTP statuses", async () => {
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        social: {
          giveRespect: async () => {
            throw new CallableError("permission-denied", "Blocked relationship.");
          },
        },
      }),
    });

    const response = await handler(
      request("/callables/giveRespect", { toUserId: "bob", value: 1 }),
      env,
    );

    expect(response?.status).toBe(403);
    expect(await response?.json()).toMatchObject({
      code: "permission-denied",
      error: "Blocked relationship.",
    });
  });

  test("preserves domain detail codes for economy error mapping", async () => {
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        economy: {
          purchaseStoreItem: async () => {
            throw new CallableError(
              "failed-precondition",
              "Not enough coins.",
              { code: "insufficient_funds" },
            );
          },
        },
      }),
    });
    const response = await handler(
      request("/callables/purchaseStoreItem", { itemId: "frame-1" }),
      env,
    );
    expect(response?.status).toBe(400);
    expect(await response?.json()).toMatchObject({
      code: "insufficient_funds",
      firebaseCode: "failed-precondition",
    });
  });

  test("maps already-owned economy outcomes to HTTP conflict", async () => {
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        economy: {
          purchaseStoreItem: async () => {
            throw new CallableError("already-exists", "You already own this item.");
          },
        },
      }),
    });
    const response = await handler(
      request("/callables/purchaseStoreItem", { itemId: "frame-1" }),
      env,
    );
    expect(response?.status).toBe(409);
    expect(await response?.json()).toMatchObject({
      code: "already-exists",
      error: "You already own this item.",
    });
  });

  test("maps cancelled callable outcomes to HTTP bad request", async () => {
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        social: {
          giveRespect: async () => {
            throw new CallableError("cancelled", "Request was cancelled.");
          },
        },
      }),
    });

    const response = await handler(
      request("/callables/giveRespect", { toUserId: "bob", value: 1 }),
      env,
    );

    expect(response?.status).toBe(400);
    expect(await response?.json()).toMatchObject({
      code: "cancelled",
      error: "Request was cancelled.",
    });
  });

  test("maps Firestore REST write rejections to their real HTTP status", async () => {
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        groupChat: {
          sendMessage: async () => {
            throw new FirestoreWriteError(400, "Firestore write failed (400): invalid write shape.");
          },
        },
      }),
    });

    const response = await handler(
      request("/callables/sendGroupMessage", { groupId: "g1", messageId: "m1" }),
      env,
    );

    expect(response?.status).toBe(400);
    expect(await response?.json()).toEqual({
      error: "Database operation rejected.",
      code: "invalid-argument",
    });
  });


  test("routes Event, Fan Works and Kirari callables to their matching domains", async () => {
    const saveEventDraft = vi.fn(async () => ({ eventId: "event-1" }));
    const saveFanWorkDraft = vi.fn(async () => ({ workId: "work-1" }));
    const startUpload = vi.fn(async () => ({ reelId: "reel-1" }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        events: { saveEventDraft },
        fanWorks: { saveFanWorkDraft },
        kirari: { startUpload },
      }),
    });

    const eventResponse = await handler(
      request("/callables/saveEventDraft", { title: "Launch night" }), env,
    );
    const fanWorkResponse = await handler(
      request("/callables/saveFanWorkDraft", { type: "story", title: "Chapter 1" }), env,
    );
    const kirariResponse = await handler(
      request("/callables/startKirariUpload", { caption: "Opening edit" }), env,
    );

    expect(eventResponse?.status).toBe(200);
    expect(await eventResponse?.json()).toEqual({ eventId: "event-1" });
    expect(fanWorkResponse?.status).toBe(200);
    expect(await fanWorkResponse?.json()).toEqual({ workId: "work-1" });
    expect(kirariResponse?.status).toBe(200);
    expect(await kirariResponse?.json()).toEqual({ reelId: "reel-1" });
    expect(saveEventDraft).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { title: "Launch night" },
    });
    expect(saveFanWorkDraft).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { type: "story", title: "Chapter 1" },
    });
    expect(startUpload).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { caption: "Opening edit" },
    });
  });

  test("allows only public Kirari reads without a Firebase token", async () => {
    const getFeed = vi.fn(async () => ({ items: [] }));
    const getReelsByEntity = vi.fn(async () => ({ items: [{ id: "reel-1" }] }));
    const startUpload = vi.fn(async () => ({ reelId: "reel-1" }));
    const verifyToken = vi.fn(async () => ({ uid: "alice" }));
    const handler = createCallableHandler({
      verifyToken,
      createDb: async () => ({}),
      createDomains: () => ({ kirari: { getFeed, getReelsByEntity, startUpload } }),
    });

    const guest = await handler(
      request("/callables/getKirariFeed", { type: "forYou" }, ""), env,
    );
    expect(guest?.status).toBe(200);
    expect(await guest?.json()).toEqual({ items: [] });
    expect(getFeed).toHaveBeenCalledWith({
      auth: { uid: "", token: {} },
      data: { type: "forYou" },
    });
    expect(verifyToken).not.toHaveBeenCalled();

    const taggedGuest = await handler(
      request("/callables/getKirariReelsByEntity", {
        entityType: "anime", entityId: "jikan:21", limit: 8,
      }, ""), env,
    );
    expect(taggedGuest?.status).toBe(200);
    expect(await taggedGuest?.json()).toEqual({ items: [{ id: "reel-1" }] });
    expect(getReelsByEntity).toHaveBeenCalledWith({
      auth: { uid: "", token: {} },
      data: { entityType: "anime", entityId: "jikan:21", limit: 8 },
    });

    const tagged = await handler(
      request("/callables/getKirariReelsByEntity", {
        entityType: "anime", entityId: "jikan:21", limit: 8,
      }, "valid-token"), env,
    );
    expect(tagged?.status).toBe(200);
    expect(await tagged?.json()).toEqual({ items: [{ id: "reel-1" }] });
    expect(getReelsByEntity).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: { entityType: "anime", entityId: "jikan:21", limit: 8 },
    });

    const privateWrite = await handler(
      request("/callables/startKirariUpload", {}, ""), env,
    );
    expect(privateWrite?.status).toBe(401);
    expect(startUpload).not.toHaveBeenCalled();
  });

  test("Worker public route allowlist matches the Kirari domain public reads", () => {
    const publicMethods = new Set<string>(kirariDomainModule.KIRARI_PUBLIC_READS);
    const publicRoutes = new Set(
      Object.entries(CALLABLE_ROUTES)
        .filter(([, method]) => method.startsWith("kirari.") &&
          publicMethods.has(method.slice("kirari.".length)))
        .map(([route]) => route),
    );
    expect([...PUBLIC_CALLABLE_ROUTES].sort()).toEqual([...publicRoutes].sort());
    expect(PUBLIC_CALLABLE_ROUTES.has("startKirariUpload")).toBe(false);
  });

  test("default Worker domains expose real chat, Event, Fan Work and Kirari handlers", async () => {
    const bucket = {
      head: vi.fn(async () => null),
      get: vi.fn(async () => null),
      put: vi.fn(async () => undefined),
      delete: vi.fn(async () => undefined),
      createMultipartUpload: vi.fn(async () => ({ uploadId: "upload-1" })),
    } as any;
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
    });
    const domainEnv = {
      ...env,
      MEDIA_BUCKET: bucket,
      MEDIA_SIGNING_SECRET: "ab".repeat(32),
    };

    for (const [name, payload] of [
      ["sendPrivateMessage", {}],
      ["registerChatMedia", {}],
      ["saveEventDraft", {}],
      ["saveFanWorkDraft", {}],
      ["startKirariUpload", {}],
      ["postCharacterDiscussion", {}],
      ["startEditUpload", { visibility: "invalid" }],
      ["startReelUpload", { visibility: "invalid" }],
    ] as const) {
      const response = await handler(
        request(`/callables/${name}`, payload),
        domainEnv,
      );
      expect(response?.status, name).toBe(400);
      expect(await response?.json()).toMatchObject({ code: "invalid-argument" });
    }

    // Invalid input is rejected by the real default economy domain. A missing
    // domain would instead return 503 before reaching its validation.
    const premiumCodeResponse = await handler(
      request("/callables/redeemPremiumCode", { code: "" }),
      domainEnv,
    );
    expect(premiumCodeResponse?.status).toBe(400);
    expect(await premiumCodeResponse?.json()).toMatchObject({
      firebaseCode: "invalid-argument",
    });
  });

  test("routes Edit and Reel lifecycle callables through the shared Edits domain", async () => {
    const startUpload = vi.fn(async () => ({ editId: "edit-1", videoPath: "edits/alice/edit-1.mp4" }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({ edits: { startUpload } }),
    });

    for (const route of ["startEditUpload", "startReelUpload"]) {
      const response = await handler(
        request(`/callables/${route}`, { caption: "test" }),
        env,
      );
      expect(response?.status, route).toBe(200);
      expect(await response?.json()).toEqual({
        editId: "edit-1",
        videoPath: "edits/alice/edit-1.mp4",
      });
    }
    expect(startUpload).toHaveBeenCalledTimes(2);
    expect(startUpload).toHaveBeenNthCalledWith(1, {
      auth: { uid: "alice", token: {} }, data: { caption: "test" },
    });
  });


  test("routes premium and economy mutations through the Worker economy domain", async () => {
    const getPremiumEntitlement = vi.fn(async () => ({ tier: "premium" }));
    const purchaseStoreItem = vi.fn(async () => ({ ok: true }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        economy: { getPremiumEntitlement, purchaseStoreItem },
      }),
    });
    const premium = await handler(request("/callables/getPremiumEntitlement", {}), env);
    const purchase = await handler(
      request("/callables/purchaseStoreItem", { itemId: "profile-frame-1" }), env,
    );
    expect(premium?.status).toBe(200);
    expect(await premium?.json()).toEqual({ tier: "premium" });
    expect(purchase?.status).toBe(200);
    expect(await purchase?.json()).toEqual({ ok: true });
    expect(getPremiumEntitlement).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: {},
    });
    expect(purchaseStoreItem).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { itemId: "profile-frame-1" },
    });
  });

  test("routes notification callables to the migrated domain with the verified uid", async () => {
    const registerToken = vi.fn(async () => ({ ok: true, tokenId: "t1" }));
    const markRead = vi.fn(async () => ({ ok: true }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({ notifications: { registerToken, markRead } }),
    });

    const register = await handler(
      request("/callables/registerFcmToken", { token: "token-123456789" }), env,
    );
    const read = await handler(
      request("/callables/markNotificationRead", { notificationId: "n1" }), env,
    );

    expect(register?.status).toBe(200);
    expect(await register?.json()).toEqual({ ok: true, tokenId: "t1" });
    expect(registerToken).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: { token: "token-123456789" },
    });
    expect(read?.status).toBe(200);
    expect(markRead).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: { notificationId: "n1" },
    });
  });

  test("routes game callables to the migrated domain with the verified uid", async () => {
    const createGame = vi.fn(async () => ({ gameId: "game-1", status: "created" }));
    const searchAnimeCatalog = vi.fn(async () => ({ items: [] }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({ games: { createGame, searchAnimeCatalog } }),
    });

    const created = await handler(
      request("/callables/createGame", { type: "animeChain", animeId: "1" }), env,
    );
    const search = await handler(
      request("/callables/searchAnimeCatalog", { query: "naruto" }), env,
    );

    expect(created?.status).toBe(200);
    expect(await created?.json()).toEqual({ gameId: "game-1", status: "created" });
    expect(createGame).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: { type: "animeChain", animeId: "1" },
    });
    expect(search?.status).toBe(200);
    expect(searchAnimeCatalog).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} },
      data: { query: "naruto" },
    });
  });

  test("routes mafia callables to their migrated domains", async () => {
    const createMafiaGame = vi.fn(async () => ({ gameId: "mafia-1" }));
    const heartbeatMafia = vi.fn(async () => ({ ok: true }));
    const leaveMafiaGame = vi.fn(async () => ({ ok: true, outcome: "left-active" }));
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({
        mafia: { createMafiaGame },
        mafiaActions: { heartbeatMafia },
        mafiaLeave: { leaveMafiaGame },
      }),
    });

    const created = await handler(
      request("/callables/createMafiaGame", { groupId: "g1" }), env,
    );
    const heartbeat = await handler(
      request("/callables/heartbeatMafia", { gameId: "mafia-1" }), env,
    );
    const left = await handler(
      request("/callables/leaveMafiaGame", { gameId: "mafia-1" }), env,
    );

    expect(created?.status).toBe(200);
    expect(await created?.json()).toEqual({ gameId: "mafia-1" });
    expect(createMafiaGame).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { groupId: "g1" },
    });
    expect(heartbeat?.status).toBe(200);
    expect(heartbeatMafia).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { gameId: "mafia-1" },
    });
    expect(left?.status).toBe(200);
    expect(leaveMafiaGame).toHaveBeenCalledWith({
      auth: { uid: "alice", token: {} }, data: { gameId: "mafia-1" },
    });
  });

  test("rejects unknown routes and anonymous callers", async () => {
    const handler = createCallableHandler({
      verifyToken: async () => ({ uid: "alice" }),
      createDb: async () => ({}),
      createDomains: () => ({}),
    });

    expect((await handler(request("/callables/notARealCallable", {}), env))?.status)
      .toBe(404);
    expect((await handler(request("/callables/giveRespect", {}, ""), env))?.status)
      .toBe(401);
  });

  test("registers every chat and social callable used by the Flutter client", () => {
    for (const name of [
      "sendGroupMessage", "editGroupMessage", "deleteGroupMessage",
      "pinGroupMessage", "addGroupMessageReaction", "markGroupMessagesRead",
      "markGroupMessagesDelivered", "updateGroupChatBackground",
      "forwardGroupMessage", "reportGroupMessage",
      "startPrivateChat", "sendPrivateMessage", "deletePrivateMessage",
      "editPrivateMessage", "pinPrivateMessage", "addPrivateMessageReaction",
      "reportPrivateMessage", "markPrivateMessagesRead",
      "markPrivateMessagesDelivered", "deletePrivateChat",
      "giveRespect", "sendFriendRequest", "cancelFriendRequest",
      "respondToFriendRequest", "removeFriend", "blockUser", "unblockUser",
      "joinGroup", "requestToJoin", "leaveGroup", "updateGroupSettings",
      "promoteGroup", "createGroupInvite", "updateRolePermissions",
      "changeRole", "kickMember", "banMember", "transferOwnership",
      "acceptJoinRequest", "rejectJoinRequest", "unbanMember", "warnMember",
      "prepareOwnershipTransfer", "registerChatMedia", "discardChatMedia", "reserveRoleplayCharacter",
      "saveEventDraft", "publishEvent", "deleteEventDraft", "getEventCreationQuota",
      "previewEvent", "resolveEvent", "getEventAnalytics", "addEventComment",
      "reactToEvent", "crosspostEvent", "reportEvent",
      "saveFanWorkDraft", "publishFanWork", "revisePublishedFanWork",
      "requestFanWorkRemoval", "archiveFanWork", "deleteFanWorkDraft",
      "startFanWorkMediaUpload", "confirmFanWorkMedia", "getFanWorkDocumentAccess",
      "saveFanWorkReadingProgress", "markFanWorkAsRead", "likeFanWork",
      "bookmarkFanWork", "reportFanWork", "rateFanWork", "addFanWorkComment",
      "fanWorkCommentAction",
      "startKirariUpload", "finalizeKirariUpload", "retryKirariProcessing",
      "cancelKirariUpload", "deleteKirariReel", "kirariAction", "addKirariComment",
      "kirariCommentAction", "startKirariPlayback", "recordKirariPlayback",
      "getKirariFeed", "getKirariHashtagFeed", "getKirariAudioLibrary",
      "getKirariAudioTrack", "reportKirariAudioTrack", "reviewKirariAudioTrack",
      "publishKirariAudioTrack", "getKirariComments", "getKirariReelsByAudio",
      "getKirariReelsByEntity", "getKirariCreatorReels", "getKirariCreatorAnalytics", "getSavedKirariReels",
      "getKirariReel", "reviewKirariContent", "getKirariModerationQueue",
      "setKirariCreatorMute", "resetKirariRecommendationProfile",
      "upsertAnimeRating", "deleteAnimeRating", "reportAnimeReview", "reportAnime",
      "getAnimeCommunityStats", "postCharacterDiscussion", "deleteCharacterDiscussion",
      "getAnimeList", "setAnimeListEntry", "syncAnimeFavorites", "removeAnimeListEntry",
      "getCharacterFavorites", "setCharacterFavorite",
      "getCustomAnimeLists", "getCustomAnimeList", "createCustomAnimeList",
      "updateCustomAnimeList", "deleteCustomAnimeList", "addAnimeToCustomList",
      "removeAnimeFromCustomList", "getCustomListsForAnime",
      "startEditUpload", "finalizeEditUpload", "retryEditProcessing",
      "repostEdit", "deleteEdit", "likeEdit", "addEditComment",
      "startEditPlayback", "recordEditView", "recordEditSignal",
      "editCommentAction", "getEditFeed", "muteReelCreator",
      "listSavedReels", "reportEdit",
      "startReelUpload", "finalizeReelUpload", "retryReelProcessing",
      "repostReel", "deleteReel", "likeReel", "addReelComment",
      "startReelPlayback", "recordReelView", "recordReelSignal",
      "reelCommentAction", "getReelFeed", "reportReel",
      "registerFcmToken", "unregisterFcmToken", "markNotificationRead",
      "markAllNotificationsRead", "deleteNotification",
      "createGame", "initializeGame", "joinGame", "leaveGame", "startGame",
      "submitGameAction", "endGame", "cancelGame",
      "searchAnimeCatalog", "searchCharacterCatalog",
      "createMafiaGame", "joinMafiaGame", "leaveMafiaGame", "startMafiaGame",
      "heartbeatMafia", "sendMafiaChat", "submitMafiaAction", "disbandGroup",
      "getHomeSections",
      "getPremiumEntitlement", "restorePremiumPurchases", "redeemPremiumCode",
      "purchaseStoreItem", "equipCosmetic", "unequipCosmetic", "claimEconomyReward",
      "releaseRoleplayCharacter", "browseAnimeCatalog",
      "browseRoleplayCharacters", "reservedGroupCharacters",
    ]) {
      expect(CALLABLE_ROUTES[name]).toBeTruthy();
    }
  });
});
