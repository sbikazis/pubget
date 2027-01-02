// functions/index.js
//
// ✅ الإضافة الوحيدة: تصدير disconnectHandler، بنفس نمط الإضافات
// السابقة تماماً — بقية الملف (الإشعارات + lobbyManager + phaseScheduler)
// دون أي تغيير آخر.

const {
  onDocumentCreated,
  onDocumentUpdated,
  onDocumentWritten,
} = require("firebase-functions/v2/firestore");
const { onCall, HttpsError } = require("firebase-functions/v2/https");
const { initializeApp } = require("firebase-admin/app");
const { getMessaging } = require("firebase-admin/messaging");
const { getFirestore, FieldValue, Timestamp } = require("firebase-admin/firestore");
const { getStorage } = require("firebase-admin/storage");
const { getAuth } = require("firebase-admin/auth");
const { randomUUID } = require("node:crypto");
const {
  createAvatarPrivacySync,
  createUpdateSocialProfile,
} = require("./src/avatarPrivacy");
const {
  createUserNameCallables,
  createUsernameReconciliationTrigger,
} = require("./src/userNameRegistry");
const {
  buildPublicProfile,
  shouldPublishProfile,
} = require("./src/publicProfile");
const { createSocialGraph } = require("./src/socialGraph");
const { createGroupsDomain } = require("./src/groupsDomain");
const { createGroupChat } = require("./src/groupChat");
const { createPrivateChat } = require("./src/privateChat");
const {
  createChatMediaDocumentProcessor,
} = require("./src/groupMediaPipeline");
const { createR2ChatMediaStorage } = require("./src/r2ChatMediaStorage");
const { createNotificationBuilder } = require("./src/notificationBuilder");
const { createNotificationCallables } = require("./src/notificationCallables");
const { createNotificationTriggers } = require("./src/notificationTriggers");
const { createDiscoveryScheduler, onSchedule } = require("./src/discoveryEngine");
const { createRecommendationEngine } = require("./src/recommendationEngine");
const { createAnimeListsDomain } = require("./src/animeListsDomain");
const { createAnimeHubDomain } = require("./src/animeHubDomain");
const { createEditsDomain } = require("./src/editsDomain");
const { createAudioDomain } = require("./src/audioDomain");
const { createEditPipeline } = require("./src/editPipeline");
const { createR2AudioBucket } = require("./src/r2AudioStorage");
const { createR2EditsBucket } = require("./src/r2EditsStorage");
const { createKirariDomain } = require("./src/kirariDomain");
const { createKirariPipeline } = require("./src/kirariPipeline");
const { createR2KirariBucket } = require("./src/r2KirariStorage");
const { createEventsDomain } = require("./src/eventsDomain");
const { createGamesDomain } = require("./src/gamesDomain");
const { createAnimeCatalogDomain } = require("./src/animeCatalogDomain");
const { createFanWorksDomain } = require("./src/fanWorksDomain");
const { createR2FanWorksSigner } = require("./src/r2FanWorksSigner");
const { createLegacyMediaResolver } = require("./src/legacyMediaBridge");
const { createEconomyDomain } = require("./src/economyDomain");
const { createAchievementsDomain } = require("./src/achievementsDomain");
const { createAchievementEventProcessor } = require("./src/achievementEvents");
const { createHomeSections } = require("./src/homeSectionsDomain");
const { createMafiaDomain } = require("./src/mafia/mafiaDomain");
const { createModerationDomain } = require("./src/moderationDomain");

// The project's Storage bucket is the modern `{project}.firebasestorage.app`
// (a `{project}.appspot.com` bucket does not exist for it). Do not rely on the
// Admin default, which resolves through FIREBASE_CONFIG and has been seen to
// point at the legacy `appspot.com` name — every `getStorage().bucket()` call
// below would then address a bucket that does not exist.
const STORAGE_BUCKET =
  process.env.STORAGE_BUCKET ||
  `${process.env.GCLOUD_PROJECT || "pubget-aaf27"}.firebasestorage.app`;

initializeApp({ storageBucket: STORAGE_BUCKET });

// Lazy admin clients (see src/lazyAdmin.js): the Functions deploy
// discovery process loads this module and gives it a 10s window to
// start, so cloud-resource clients must initialize on first use, not
// at module load.
const {
  firestore: lazyFirestore,
  storageBucket: lazyStorageBucket,
} = require("./src/lazyAdmin");

// Load Mafia actions after Admin initialization because the action domain
// obtains its Firestore handle at module load time.
const mafiaActions = require("./src/mafia/actionDomain");
exports.syncAvatarPrivacy = onDocumentWritten(
  "users/{uid}",
  createAvatarPrivacySync({
    db: lazyFirestore,
    bucket: lazyStorageBucket,
    randomUUID,
  }),
);
const userNameCallables = createUserNameCallables({
  db: lazyFirestore,
  HttpsError,
});
exports.syncUsernameReservation = onDocumentWritten(
  "users/{uid}",
  createUsernameReconciliationTrigger({ db: lazyFirestore }),
);

exports.checkUsernameAvailable = onCall(
  { region: "us-central1" },
  userNameCallables.checkUsernameAvailable,
);
exports.reserveUsername = onCall(
  { region: "us-central1" },
  userNameCallables.reserveUsername,
);

exports.updateSocialProfile = onCall(
  { region: "us-central1" },
  createUpdateSocialProfile({
    db: lazyFirestore,
    bucket: lazyStorageBucket,
    randomUUID,
    HttpsError,
    userNameRegistry: userNameCallables.registry,
  }),
);

// Temporary bridge: signed-in clients resolve unmigrated Firebase Storage
// objects here instead of holding the Firebase Storage SDK. Delete once the
// GCS -> R2 backfill (including fan_works/) is verified in production.
exports.resolveLegacyMedia = onCall(
  { region: "us-central1" },
  createLegacyMediaResolver({
    db: lazyFirestore,
    bucket: lazyStorageBucket,
    HttpsError,
  }),
);

exports.syncPublicProfile = onDocumentWritten("users/{uid}", async (event) => {
  const uid = event.params.uid;
  const after = event.data && event.data.after;
  const publicRef = getFirestore().collection("public_profiles").doc(uid);

  if (!after || !after.exists) {
    await publicRef.delete();
    return;
  }

  const data = after.data();
  if (!shouldPublishProfile(data)) {
    await publicRef.delete();
    return;
  }

  // Full replacement is intentional: fields removed from the allowlist or
  // source cannot linger in the public projection.
  await publicRef.set(buildPublicProfile(data));
});

const privateChat = createPrivateChat({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
});
const notificationBuilder = createNotificationBuilder({
  db: lazyFirestore,
  messaging: getMessaging(),
  FieldValue,
});
const economyDomain = createEconomyDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  notificationBuilder,
});
const achievementsDomain = createAchievementsDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  economy: economyDomain,
  notificationBuilder,
});
const achievementEventProcessor = createAchievementEventProcessor({
  db: lazyFirestore,
  achievements: achievementsDomain,
  FieldValue,
});
const groupChat = createGroupChat({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  bucket: lazyStorageBucket,
  randomUUID,
  achievements: achievementsDomain,
});
const socialGraph = createSocialGraph({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  achievements: achievementsDomain,
});
// Canonical Anime/Character repository (Master Spec 16.2). Games validate every
// submitted ID through it, and the roleplay group pickers read it, so no engine
// and no picker ever decides from a local table.
const animeCatalog = createAnimeCatalogDomain({ db: lazyFirestore });
const groupsDomain = createGroupsDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  randomUUID,
  achievements: achievementsDomain,
  catalog: animeCatalog,
});
const eventsDomain = createEventsDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  notificationBuilder,
  economy: economyDomain,
  achievements: achievementsDomain,
});
// Canonical Anime/Character repository (Master Spec 16.2). Games validate every
// submitted ID through it, so no engine ever decides from a local table.
const gamesDomain = createGamesDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  notificationBuilder,
  economy: economyDomain,
  achievements: achievementsDomain,
  catalog: animeCatalog,
});
const mafiaDomain = createMafiaDomain({
  db: lazyFirestore,
  FieldValue,
  Timestamp,
  HttpsError,
  notificationBuilder,
});
// The signer is what turns "a client may upload here" into a short-lived,
// scoped capability. It is created once and injected into the domain so the
// callables never touch the bucket directly.
const fanWorksSigner = createR2FanWorksSigner();
const fanWorksDomain = createFanWorksDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  notificationBuilder,
  // readMediaMetadata() calls storage.metadata(path); the R2 signer exposes
  // that shape so confirmMedia keeps verifying real size and MIME.
  storage: fanWorksSigner,
  signer: fanWorksSigner,
  economy: economyDomain,
  achievements: achievementsDomain,
});
const notificationCallables = createNotificationCallables({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
});
const notificationTriggers = createNotificationTriggers({
  db: lazyFirestore,
  builder: notificationBuilder,
});
const discoveryScheduler = createDiscoveryScheduler({
  db: lazyFirestore,
  FieldValue,
});
const recommendationEngine = createRecommendationEngine({
  db: lazyFirestore,
  HttpsError,
});
const animeListsDomain = createAnimeListsDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
});
const animeHubDomain = createAnimeHubDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
});
const r2EditsBucket = createR2EditsBucket();
const processEditVideo = createEditPipeline({
  db: lazyFirestore,
  r2Bucket: r2EditsBucket,
  economy: economyDomain,
  achievements: achievementsDomain,
  notifications: notificationBuilder,
});
// Kirari bytes live in Cloudflare R2. The adapter speaks the small
// GCS-style surface the existing pipeline/domain already use, so a single
// bucket instance governs source, renditions, covers, audio and deletion.
const kirariBucket = createR2KirariBucket();
const processKirariVideo = createKirariPipeline({
  db: getFirestore(),
  bucket: kirariBucket,
});
const kirariDomain = createKirariDomain({
  db: getFirestore(),
  FieldValue,
  HttpsError,
  bucket: kirariBucket,
  // Processing is woken by the Firestore trigger below, not by a direct call.
  processVideo: null,
  catalog: animeCatalog,
});
const editsDomain = createEditsDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  achievements: achievementsDomain,
  r2Bucket: r2EditsBucket,
});

exports.refreshGroupActivityScores = onSchedule(
  { schedule: "every 1 hours", region: "us-central1" },
  discoveryScheduler.updateScores,
);
exports.getDiscoveryFeed = onCall(
  { region: "us-central1" },
  recommendationEngine.getDiscoveryFeed,
);
// Home sections that Master Spec 5.3 requires but that getDiscoveryFeed could
// not honestly serve (anime of the week, popular characters, friends' activity,
// rising creators, freshest content). Each returns only real signals: an empty
// list is the correct answer when there is no signal, never filler.
const homeSectionsDomain = createHomeSections({
  db: lazyFirestore,
  HttpsError,
});
exports.getHomeSections = onCall(
  { region: "us-central1" },
  homeSectionsDomain.getHomeSections,
);
exports.setAnimeListEntry = onCall(
  { region: "us-central1" },
  animeListsDomain.setAnimeListEntry,
);
exports.syncAnimeFavorites = onCall(
  { region: "us-central1" },
  animeListsDomain.syncAnimeFavorites,
);
exports.removeAnimeListEntry = onCall(
  { region: "us-central1" },
  animeListsDomain.removeAnimeListEntry,
);
exports.getAnimeList = onCall(
  { region: "us-central1" },
  animeListsDomain.getAnimeList,
);
exports.setCharacterFavorite = onCall(
  { region: "us-central1" },
  animeListsDomain.setCharacterFavorite,
);
exports.getCharacterFavorites = onCall(
  { region: "us-central1" },
  animeListsDomain.getCharacterFavorites,
);
exports.createCustomAnimeList = onCall(
  { region: "us-central1" },
  animeListsDomain.createCustomAnimeList,
);
exports.updateCustomAnimeList = onCall(
  { region: "us-central1" },
  animeListsDomain.updateCustomAnimeList,
);
exports.deleteCustomAnimeList = onCall(
  { region: "us-central1" },
  animeListsDomain.deleteCustomAnimeList,
);
exports.addAnimeToCustomList = onCall(
  { region: "us-central1" },
  animeListsDomain.addAnimeToCustomList,
);
exports.removeAnimeFromCustomList = onCall(
  { region: "us-central1" },
  animeListsDomain.removeAnimeFromCustomList,
);
exports.getCustomAnimeLists = onCall(
  { region: "us-central1" },
  animeListsDomain.getCustomAnimeLists,
);
exports.getCustomAnimeList = onCall(
  { region: "us-central1" },
  animeListsDomain.getCustomAnimeList,
);
exports.getCustomListsForAnime = onCall(
  { region: "us-central1" },
  animeListsDomain.getCustomListsForAnime,
);
exports.upsertAnimeRating = onCall(
  { region: "us-central1" },
  animeHubDomain.upsertAnimeRating,
);
exports.deleteAnimeRating = onCall(
  { region: "us-central1" },
  animeHubDomain.deleteAnimeRating,
);
exports.reportAnimeReview = onCall(
  { region: "us-central1" },
  animeHubDomain.reportAnimeReview,
);
exports.startKirariUpload = onCall(
  { region: "us-central1" },
  kirariDomain.startUpload,
);
exports.finalizeKirariUpload = onCall(
  { region: "us-central1", timeoutSeconds: 60 },
  kirariDomain.finalizeUpload,
);
exports.retryKirariProcessing = onCall(
  { region: "us-central1", timeoutSeconds: 540, memory: "2GiB" },
  kirariDomain.retryProcessing,
);
exports.cancelKirariUpload = onCall(
  { region: "us-central1" },
  kirariDomain.cancelUpload,
);
exports.deleteKirariReel = onCall(
  { region: "us-central1" },
  kirariDomain.deleteReel,
);
exports.kirariAction = onCall(
  { region: "us-central1" },
  kirariDomain.action,
);
exports.addKirariComment = onCall(
  { region: "us-central1" },
  kirariDomain.addComment,
);
exports.kirariCommentAction = onCall(
  { region: "us-central1" },
  kirariDomain.commentAction,
);
exports.startKirariPlayback = onCall(
  { region: "us-central1" },
  kirariDomain.startPlayback,
);
exports.recordKirariPlayback = onCall(
  { region: "us-central1" },
  kirariDomain.recordPlayback,
);
exports.getKirariFeed = onCall(
  { region: "us-central1" },
  kirariDomain.getFeed,
);
exports.getKirariHashtagFeed = onCall(
  { region: "us-central1" },
  kirariDomain.getHashtagFeed,
);
exports.getKirariAudioLibrary = onCall(
  { region: "us-central1" },
  kirariDomain.getAudioLibrary,
);
exports.publishKirariAudioTrack = onCall(
  { region: "us-central1" },
  kirariDomain.publishAudioTrack,
);
exports.getKirariComments = onCall(
  { region: "us-central1" },
  kirariDomain.getComments,
);
exports.getKirariReelsByAudio = onCall(
  { region: "us-central1" },
  kirariDomain.getReelsByAudio,
);
exports.getKirariReelsByEntity = onCall(
  { region: "us-central1" },
  kirariDomain.getReelsByEntity,
);
exports.getKirariCreatorReels = onCall(
  { region: "us-central1" },
  kirariDomain.getCreatorReels,
);
exports.getKirariCreatorAnalytics = onCall(
  { region: "us-central1" },
  kirariDomain.getCreatorAnalytics,
);
exports.getKirariReel = onCall(
  { region: "us-central1" },
  kirariDomain.getReel,
);
exports.getSavedKirariReels = onCall(
  { region: "us-central1" },
  kirariDomain.getSavedReels,
);
exports.reviewKirariContent = onCall(
  { region: "us-central1" },
  kirariDomain.reviewContent,
);
exports.getKirariModerationQueue = onCall(
  { region: "us-central1" },
  kirariDomain.getModerationQueue,
);
exports.setKirariCreatorMute = onCall(
  { region: "us-central1" },
  kirariDomain.setCreatorMute,
);
exports.resetKirariRecommendationProfile = onCall(
  { region: "us-central1", timeoutSeconds: 120 },
  kirariDomain.resetRecommendationProfile,
);
exports.submitKirariAppeal = onCall(
  { region: "us-central1" },
  kirariDomain.submitKirariAppeal,
);
exports.getKirariAppealStatus = onCall(
  { region: "us-central1" },
  kirariDomain.getKirariAppealStatus,
);
exports.resolveKirariAppeal = onCall(
  { region: "us-central1" },
  kirariDomain.resolveKirariAppeal,
);
// R2 has no onObjectFinalized. A transition into `processing` is the single
// wake-up signal, whether it came from finalizeUpload or retryProcessing.
// The pipeline sets a lease in the same transition, so its own status writes
// cannot re-enter this trigger.
exports.processKirariVideo = onDocumentUpdated(
  {
    document: "kirari/{reelId}",
    region: "europe-west3",
    memory: "2GiB",
    timeoutSeconds: 540,
  },
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!before || !after) return null;
    if (before.status === "processing" || after.status !== "processing") return null;
    if (after.processingLeaseId) return null;
    const key = after.originalStoragePath || after.storagePath;
    if (typeof key !== "string" || !/^kirari\/[^/]+\/[^/]+\/source\.mp4$/.test(key)) {
      return null;
    }
    const [metadata] = await kirariBucket.file(key).getMetadata();
    const size = Number(metadata.size || 0);
    return processKirariVideo({
      data: {
        name: key,
        bucket: kirariBucket.name,
        size,
        contentType: metadata.contentType || "video/mp4",
        generation: after.processingStartedAt?.toMillis?.() || Date.now(),
      },
    });
  },
);


exports.reportAnime = onCall(
  { region: "us-central1" },
  animeHubDomain.reportAnime,
);
exports.getAnimeCommunityStats = onCall(
  { region: "us-central1" },
  animeHubDomain.getAnimeCommunityStats,
);
exports.postCharacterDiscussion = onCall(
  { region: "us-central1" },
  animeHubDomain.postCharacterDiscussion,
);
exports.deleteCharacterDiscussion = onCall(
  { region: "us-central1" },
  animeHubDomain.deleteCharacterDiscussion,
);
exports.startEditUpload = onCall(
  { region: "us-central1" },
  editsDomain.startUpload,
);
exports.repostEdit = onCall(
  { region: "us-central1" },
  editsDomain.repost,
);
exports.deleteEdit = onCall(
  { region: "us-central1" },
  editsDomain.deleteEdit,
);
exports.likeEdit = onCall(
  { region: "us-central1" },
  editsDomain.like,
);
exports.addEditComment = onCall(
  { region: "us-central1" },
  editsDomain.comment,
);
exports.startEditPlayback = onCall(
  { region: "us-central1" },
  editsDomain.startPlayback,
);
exports.recordEditView = onCall(
  { region: "us-central1" },
  editsDomain.recordView,
);
exports.recordEditSignal = onCall(
  { region: "us-central1" },
  editsDomain.signal,
);
exports.editCommentAction = onCall(
  { region: "us-central1" },
  editsDomain.commentAction,
);
exports.reportEdit = onCall(
  { region: "us-central1" },
  editsDomain.reportEdit,
);
exports.muteReelCreator = onCall(
  { region: "us-central1" },
  editsDomain.muteReelCreator,
);
exports.listSavedReels = onCall(
  { region: "us-central1" },
  editsDomain.listSavedReels,
);
exports.getEditFeed = onCall(
  { region: "us-central1" },
  editsDomain.getEditFeed,
);
// The retry path runs the *same* ffmpeg work as the R2 transition trigger: it
// downloads the full source and walks the rendition ladder. It therefore needs
// the trigger's budget. It used to run on the v2 defaults (256 MiB / 60 s),
// so retrying a large Reel — precisely the case a retry exists for — OOM'd or
// timed out on 1/4 the memory and 1/5 the timeout. The region stays
// us-central1 because the client invokes this callable without an override.
exports.retryEditProcessing = onCall(
  { region: "us-central1", memory: "1GiB", timeoutSeconds: 300 },
  editsDomain.retryProcessing,
);
exports.finalizeEditUpload = onCall(
  { region: "us-central1", timeoutSeconds: 60, memory: "512MiB" },
  editsDomain.finalizeUpload,
);

// Axis 15 §15.8 — audio is reachable from the client, not just defined.
// The domain is built on the same collection the Edit domain uses, so audio
// attaches to real Reels instead of an empty parallel `reels` collection.
const r2AudioBucket = createR2AudioBucket();
const audioDomain = createAudioDomain({
  db: lazyFirestore,
  bucket: r2AudioBucket,
  FieldValue,
  HttpsError,
  reelCollection: "edits",
});
exports.listReelAudios = onCall({ region: "us-central1" }, audioDomain.listAudios);
exports.getReelAudio = onCall({ region: "us-central1" }, audioDomain.getAudio);
exports.useReelAudio = onCall({ region: "us-central1" }, audioDomain.useAudio);
exports.removeReelAudio = onCall({ region: "us-central1" }, audioDomain.removeAudio);
exports.searchReelAudios = onCall({ region: "us-central1" }, audioDomain.searchAudios);
// R2 has no object-finalize signal; a Firestore transition into `processing`
// is the only wake-up for Edits processing.
exports.processEditR2Video = onDocumentUpdated(
  { document: "edits/{editId}", region: "us-central1", memory: "1GiB", timeoutSeconds: 300 },
  async (event) => {
    const before = event.data?.before?.data();
    const after = event.data?.after?.data();
    if (!after || after.mediaBackend !== "r2" || after.status !== "processing" ||
        before?.status === "processing") return null;
    const ownerUid = after.creatorId;
    const editId = event.params.editId;
    const sourcePath = after.originalStoragePath || after.videoPath;
    if (typeof ownerUid !== "string" || sourcePath !== `edits/${ownerUid}/${editId}.mp4`) return null;
    const [meta] = await r2EditsBucket.file(sourcePath).getMetadata();
    return processEditVideo({ data: {
      name: sourcePath,
      contentType: meta.contentType || "video/mp4",
      size: Number(meta.size || 0),
    } });
  },
);

exports.createGroup = onCall({ region: "us-central1" }, groupsDomain.createGroup);
exports.createGroupInvite = onCall(
  { region: "us-central1" },
  groupsDomain.createInvite,
);
exports.joinGroup = onCall({ region: "us-central1" }, groupsDomain.joinGroup);
exports.requestToJoin = onCall({ region: "us-central1" }, groupsDomain.requestToJoin);
exports.leaveGroup = onCall({ region: "us-central1" }, groupsDomain.leaveGroup);
exports.acceptJoinRequest = onCall(
  { region: "us-central1" },
  groupsDomain.acceptJoinRequest,
);
exports.rejectJoinRequest = onCall(
  { region: "us-central1" },
  groupsDomain.rejectJoinRequest,
);
exports.changeRole = onCall({ region: "us-central1" }, groupsDomain.changeRole);
exports.warnMember = onCall({ region: "us-central1" }, groupsDomain.warnMember);
exports.updateGroupSettings = onCall(
  { region: "us-central1" },
  groupsDomain.updateGroupSettings,
);
exports.promoteGroup = onCall({ region: "us-central1" }, groupsDomain.promoteGroup);
exports.unbanMember = onCall({ region: "us-central1" }, groupsDomain.unbanMember);
exports.updateRolePermissions = onCall(
  { region: "us-central1" },
  groupsDomain.updateRolePermissions,
);
exports.kickMember = onCall({ region: "us-central1" }, groupsDomain.kickMember);
exports.banMember = onCall({ region: "us-central1" }, groupsDomain.banMember);
exports.transferOwnership = onCall(
  { region: "us-central1" },
  groupsDomain.transferOwnership,
);
exports.prepareOwnershipTransfer = onCall(
  { region: "us-central1" },
  groupsDomain.prepareOwnershipTransfer,
);
exports.reserveRoleplayCharacter = onCall(
  { region: "us-central1" },
  groupsDomain.reserveRoleplayCharacter,
);
exports.releaseRoleplayCharacter = onCall(
  { region: "us-central1" },
  groupsDomain.releaseRoleplayCharacter,
);
exports.sendGroupMessage = onCall(
  { region: "us-central1" },
  groupChat.sendMessage,
);
exports.editGroupMessage = onCall(
  { region: "us-central1" },
  groupChat.editMessage,
);
exports.deleteGroupMessage = onCall(
  { region: "us-central1" },
  groupChat.deleteMessage,
);
exports.pinGroupMessage = onCall(
  { region: "us-central1" },
  groupChat.pinMessage,
);
exports.addGroupMessageReaction = onCall(
  { region: "us-central1" },
  groupChat.addReaction,
);
exports.markGroupMessagesRead = onCall(
  { region: "us-central1" },
  groupChat.markMessagesRead,
);
exports.markGroupMessagesDelivered = onCall(
  { region: "us-central1" },
  groupChat.markMessagesDelivered,
);
exports.updateGroupChatBackground = onCall(
  { region: "us-central1" },
  groupChat.updateBackground,
);
exports.forwardGroupMessage = onCall(
  { region: "us-central1" },
  groupChat.forwardMessage,
);
exports.reportGroupMessage = onCall(
  { region: "us-central1" },
  groupChat.reportMessage,
);
exports.startPrivateChat = onCall(
  { region: "us-central1" },
  privateChat.startPrivateChat,
);
exports.sendPrivateMessage = onCall(
  { region: "us-central1" },
  privateChat.sendPrivateMessage,
);
exports.deletePrivateMessage = onCall(
  { region: "us-central1" },
  privateChat.deleteMessage,
);
exports.editPrivateMessage = onCall(
  { region: "us-central1" },
  privateChat.editMessage,
);
exports.pinPrivateMessage = onCall(
  { region: "us-central1" },
  privateChat.pinMessage,
);
exports.addPrivateMessageReaction = onCall(
  { region: "us-central1" },
  privateChat.addReaction,
);
exports.reportPrivateMessage = onCall(
  { region: "us-central1" },
  privateChat.reportMessage,
);
exports.markPrivateMessagesRead = onCall(
  { region: "us-central1" },
  privateChat.markMessagesRead,
);
exports.markPrivateMessagesDelivered = onCall(
  { region: "us-central1" },
  privateChat.markMessagesDelivered,
);
exports.deletePrivateChat = onCall(
  { region: "us-central1" },
  privateChat.deleteChat,
);
exports.saveEventDraft = onCall(
  { region: "us-central1" },
  eventsDomain.saveEventDraft,
);
exports.publishEvent = onCall(
  { region: "us-central1" },
  eventsDomain.publishEvent,
);
exports.cancelEvent = onCall(
  { region: "us-central1" },
  eventsDomain.cancelEvent,
);
exports.endEvent = onCall(
  { region: "us-central1" },
  eventsDomain.endEvent,
);
exports.archiveEvent = onCall(
  { region: "us-central1" },
  eventsDomain.archiveEvent,
);
exports.deleteEventDraft = onCall(
  { region: "us-central1" },
  eventsDomain.deleteEventDraft,
);
exports.joinEvent = onCall(
  { region: "us-central1" },
  eventsDomain.joinEvent,
);
exports.leaveEvent = onCall(
  { region: "us-central1" },
  eventsDomain.leaveEvent,
);
exports.submitEventResponse = onCall(
  { region: "us-central1" },
  eventsDomain.submitEventResponse,
);
exports.previewEvent = onCall(
  { region: "us-central1" },
  eventsDomain.previewEvent,
);
exports.resolveEvent = onCall(
  { region: "us-central1" },
  eventsDomain.resolveEvent,
);
exports.getEventAnalytics = onCall(
  { region: "us-central1" },
  eventsDomain.getEventAnalytics,
);
exports.getGroupEvents = onCall(
  { region: "us-central1" },
  eventsDomain.getGroupEvents,
);
exports.addEventComment = onCall(
  { region: "us-central1" },
  eventsDomain.addEventComment,
);
exports.reactToEvent = onCall(
  { region: "us-central1" },
  eventsDomain.reactToEvent,
);
exports.crosspostEvent = onCall(
  { region: "us-central1" },
  eventsDomain.crosspostEvent,
);
exports.getEventCreationQuota = onCall(
  { region: "us-central1" },
  eventsDomain.getEventCreationQuota,
);
exports.reportEvent = onCall(
  { region: "us-central1" },
  eventsDomain.reportEvent,
);
exports.createGame = onCall(
  { region: "us-central1" },
  gamesDomain.createGame,
);
exports.initializeGame = onCall(
  { region: "us-central1" },
  gamesDomain.initializeGame,
);
exports.joinGame = onCall(
  { region: "us-central1" },
  gamesDomain.joinGame,
);
exports.leaveGame = onCall(
  { region: "us-central1" },
  gamesDomain.leaveGame,
);
exports.startGame = onCall(
  { region: "us-central1" },
  gamesDomain.startGame,
);
exports.pauseGame = onCall(
  { region: "us-central1" },
  gamesDomain.pauseGame,
);
exports.resumeGame = onCall(
  { region: "us-central1" },
  gamesDomain.resumeGame,
);
exports.submitGameAction = onCall(
  { region: "us-central1" },
  gamesDomain.submitGameAction,
);
exports.endGame = onCall(
  { region: "us-central1" },
  gamesDomain.endGame,
);
exports.cancelGame = onCall(
  { region: "us-central1" },
  gamesDomain.cancelGame,
);
exports.searchAnimeCatalog = onCall(
  { region: "us-central1" },
  gamesDomain.searchAnimeCatalog,
);
exports.searchCharacterCatalog = onCall(
  { region: "us-central1" },
  gamesDomain.searchCharacterCatalog,
);
exports.browseAnimeCatalog = onCall(
  { region: "us-central1" },
  groupsDomain.browseAnimeCatalog,
);
exports.browseRoleplayCharacters = onCall(
  { region: "us-central1" },
  groupsDomain.browseRoleplayCharacters,
);
exports.reservedGroupCharacters = onCall(
  { region: "us-central1" },
  groupsDomain.reservedCharacterKeys,
);
exports.createGroupEntitlements = onCall(
  { region: "us-central1" },
  groupsDomain.createGroupEntitlements,
);
exports.processExpiredGames = onSchedule(
  { region: "us-central1", schedule: "every 1 minutes" },
  gamesDomain.processExpiredGames,
);
exports.createMafiaGame = onCall(
  { region: "us-central1" },
  mafiaDomain.createMafiaGame,
);
exports.joinMafiaGame = onCall(
  { region: "us-central1" },
  mafiaDomain.joinMafiaGame,
);
exports.startMafiaGame = onCall(
  { region: "us-central1" },
  mafiaDomain.startMafiaGame,
);
exports.submitMafiaAction = onCall(
  { region: "us-central1" },
  mafiaActions.submitMafiaAction,
);
exports.sendMafiaChat = onCall(
  { region: "us-central1" },
  mafiaActions.sendMafiaChat,
);
exports.heartbeatMafia = onCall(
  { region: "us-central1" },
  mafiaActions.heartbeatMafia,
);
exports.getAchievements = onCall(
  { region: "us-central1" },
  achievementsDomain.getAchievements,
);
exports.saveFanWorkDraft = onCall(
  { region: "us-central1" },
  fanWorksDomain.saveFanWorkDraft,
);
exports.publishFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.publishFanWork,
);
exports.revisePublishedFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.revisePublishedFanWork,
);
exports.requestFanWorkRemoval = onCall(
  { region: "us-central1" },
  fanWorksDomain.requestFanWorkRemoval,
);
exports.archiveFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.archiveFanWork,
);
exports.deleteFanWorkDraft = onCall(
  { region: "us-central1" },
  fanWorksDomain.deleteFanWorkDraft,
);
exports.startFanWorkMediaUpload = onCall(
  { region: "us-central1" },
  fanWorksDomain.startFanWorkMediaUpload,
);
exports.confirmFanWorkMedia = onCall(
  { region: "us-central1" },
  fanWorksDomain.confirmFanWorkMedia,
);
exports.getFanWorkDocumentAccess = onCall(
  { region: "us-central1" },
  fanWorksDomain.getFanWorkDocumentAccess,
);
exports.saveFanWorkReadingProgress = onCall(
  { region: "us-central1" },
  fanWorksDomain.saveFanWorkReadingProgress,
);
exports.markFanWorkAsRead = onCall(
  { region: "us-central1" },
  fanWorksDomain.markFanWorkAsRead,
);
exports.likeFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.likeFanWork,
);
exports.bookmarkFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.bookmarkFanWork,
);
exports.reportFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.reportFanWork,
);
exports.rateFanWork = onCall(
  { region: "us-central1" },
  fanWorksDomain.rateFanWork,
);
exports.addFanWorkComment = onCall(
  { region: "us-central1" },
  fanWorksDomain.commentFanWork,
);
exports.fanWorkCommentAction = onCall(
  { region: "us-central1" },
  fanWorksDomain.fanWorkCommentAction,
);
exports.getEconomy = onCall(
  { region: "us-central1" },
  economyDomain.getEconomy,
);
exports.getInventory = onCall(
  { region: "us-central1" },
  economyDomain.getInventory,
);
exports.getEconomyTransactions = onCall(
  { region: "us-central1" },
  economyDomain.getEconomyTransactions,
);
exports.getPremiumEntitlement = onCall(
  { region: "us-central1" },
  economyDomain.getPremiumEntitlement,
);
exports.restorePremiumPurchases = onCall(
  { region: "us-central1" },
  economyDomain.restorePremiumPurchases,
);
exports.claimEconomyReward = onCall(
  { region: "us-central1" },
  economyDomain.claimEconomyReward,
);
exports.purchaseStoreItem = onCall(
  { region: "us-central1" },
  economyDomain.purchaseStoreItem,
);
exports.equipCosmetic = onCall(
  { region: "us-central1" },
  economyDomain.equipCosmetic,
);
exports.unequipCosmetic = onCall(
  { region: "us-central1" },
  economyDomain.unequipCosmetic,
);
exports.redeemPremiumCode = onCall(
  { region: "us-central1" },
  economyDomain.redeemPremiumCode,
);
exports.adminGeneratePremiumCode = onCall(
  { region: "us-central1" },
  economyDomain.adminGeneratePremiumCode,
);
// Phase 10 (spec axis 23) — moderation & admin surface.
//
// Staff identity is a custom claim. This is the only place it is ever written,
// and it is reached only through an admin-gated callable; nothing here trusts a
// Firestore role, which a client could otherwise forge.
const moderationDomain = createModerationDomain({
  db: lazyFirestore,
  FieldValue,
  HttpsError,
  syncModeratorClaim: async ({ uid, moderator }) => {
    const auth = getAuth();
    const user = await auth.getUser(uid);
    const claims = { ...(user.customUserClaims || {}) };
    if (moderator) claims.moderator = true;
    else delete claims.moderator;
    await auth.setCustomUserClaims(uid, claims);
  },
});
exports.listModerationCases = onCall(
  { region: "us-central1" },
  moderationDomain.listCases,
);
exports.getModerationCase = onCall(
  { region: "us-central1" },
  moderationDomain.getCase,
);
exports.listModerationNeedsReview = onCall(
  { region: "us-central1" },
  moderationDomain.listNeedsReview,
);
exports.resolveModerationCase = onCall(
  { region: "us-central1" },
  moderationDomain.resolveCase,
);
exports.removeModeratedContent = onCall(
  { region: "us-central1" },
  moderationDomain.removeContent,
);
exports.restoreModeratedContent = onCall(
  { region: "us-central1" },
  moderationDomain.restoreContent,
);
exports.restrictUser = onCall(
  { region: "us-central1" },
  moderationDomain.restrictUser,
);
exports.unrestrictUser = onCall(
  { region: "us-central1" },
  moderationDomain.unrestrictUser,
);
exports.setModeratorRole = onCall(
  { region: "us-central1" },
  moderationDomain.setModeratorRole,
);
exports.getModerationSummary = onCall(
  { region: "us-central1" },
  moderationDomain.getModerationSummary,
);
exports.submitModerationAppeal = onCall(
  { region: "us-central1" },
  moderationDomain.submitAppeal,
);
exports.listModerationAppeals = onCall(
  { region: "us-central1" },
  moderationDomain.listAppeals,
);
exports.reviewModerationAppeal = onCall(
  { region: "us-central1" },
  moderationDomain.reviewAppeal,
);

exports.processEventLifecycle = onSchedule(
  { region: "us-central1", schedule: "every 1 minutes" },
  eventsDomain.processEventLifecycle,
);
// Chat originals are uploaded to R2 by the client. These Firestore triggers
// enrich the ready media document with R2 derivatives; Firebase Storage's
// onObjectFinalized path is no longer used for new chat media.
const chatMediaBucket = createR2ChatMediaStorage();
const processChatMediaDocument = createChatMediaDocumentProcessor({
  db: lazyFirestore,
  bucket: chatMediaBucket,
  randomUUID,
});
exports.processGroupChatMediaDoc = onDocumentCreated(
  {
    document: "groups/{groupId}/media/{mediaId}",
    region: "europe-west3",
    memory: "1GiB",
    timeoutSeconds: 300,
    // R2 derivative writes are idempotent; retry transient Worker/Sharp/FFmpeg
    // failures so a ready original does not remain without its preview forever.
    retry: true,
  },
  processChatMediaDocument,
);
exports.processPrivateChatMediaDoc = onDocumentCreated(
  {
    document: "privateChats/{chatId}/media/{mediaId}",
    region: "europe-west3",
    memory: "1GiB",
    timeoutSeconds: 300,
    retry: true,
  },
  processChatMediaDocument,
);
exports.recalculateInviteRanks = onDocumentUpdated(
  "groups/{groupId}/invites/{inviteId}",
  groupsDomain.recalculateInviteRanks,
);

// Seat recalculation on membership create/delete and invite/manual-role changes.
// (Deploy retry hardening: keep this export so MIKADO seats ship with main.)
exports.recalculateAutoSeatsOnMemberWrite = onDocumentWritten(
  "groups/{groupId}/members/{memberId}",
  groupsDomain.onMemberMembershipChanged,
);

exports.giveRespect = onCall(
  { region: "us-central1" },
  socialGraph.giveRespect,
);
exports.sendFriendRequest = onCall(
  { region: "us-central1" },
  socialGraph.sendFriendRequest,
);
exports.cancelFriendRequest = onCall(
  { region: "us-central1" },
  socialGraph.cancelFriendRequest,
);
exports.respondToFriendRequest = onCall(
  { region: "us-central1" },
  socialGraph.respondToFriendRequest,
);
exports.removeFriend = onCall(
  { region: "us-central1" },
  socialGraph.removeFriend,
);
exports.blockUser = onCall(
  { region: "us-central1" },
  socialGraph.blockUser,
);
exports.markNotificationRead = onCall(
  { region: "us-central1" },
  notificationCallables.markRead,
);
exports.markAllNotificationsRead = onCall(
  { region: "us-central1" },
  notificationCallables.markAllRead,
);
exports.deleteNotification = onCall(
  { region: "us-central1" },
  notificationCallables.deleteNotification,
);
exports.registerFcmToken = onCall(
  { region: "us-central1" },
  notificationCallables.registerToken,
);
exports.unregisterFcmToken = onCall(
  { region: "us-central1" },
  notificationCallables.unregisterToken,
);

// PROMPT 08 replaces the legacy group-push implementation below with one
// central, deterministic builder and batched token lookup.
exports.onNewGroupMessage = onDocumentCreated(
  "groups/{groupId}/messages/{messageId}",
  notificationTriggers.groupMessage,
);
exports.onGroupRankAuditCreated = onDocumentCreated(
  "groups/{groupId}/rankAudit/{auditId}",
  notificationTriggers.groupRankAudit,
);
exports.onAchievementEvent = onDocumentCreated(
  "achievementEvents/{eventId}",
  achievementEventProcessor.handleEvent,
);
exports.onJoinRequest = onDocumentWritten(
  "groups/{groupId}/requests/{requestId}",
  notificationTriggers.joinRequest,
);
exports.onJoinRequestDecision = onDocumentUpdated(
  "groups/{groupId}/requests/{requestId}",
  notificationTriggers.joinDecision,
);
exports.onFriendRequest = onDocumentCreated(
  "friendships/{friendshipId}",
  notificationTriggers.friendRequest,
);
exports.onFriendRequestAccepted = onDocumentUpdated(
  "friendships/{friendshipId}",
  notificationTriggers.friendAccepted,
);
exports.onRespectReceived = onDocumentWritten(
  "respects/{respectId}",
  notificationTriggers.respectReceived,
);
exports.onKirariPublished = onDocumentUpdated(
  "kirari/{reelId}",
  notificationTriggers.kirariPublished,
);
exports.onKirariComment = onDocumentCreated(
  "kirari/{reelId}/comments/{commentId}",
  notificationTriggers.kirariComment,
);
exports.onKirariLike = onDocumentCreated(
  "kirari/{reelId}/actions/{actionId}",
  notificationTriggers.kirariLike,
);
exports.onKirariCommentLike = onDocumentCreated(
  "kirari/{reelId}/comments/{commentId}/likes/{uid}",
  notificationTriggers.kirariCommentLike,
);
exports.onKirariAppealResolved = onDocumentUpdated(
  "kirariAppeals/{appealId}",
  notificationTriggers.kirariAppealResolved,
);
exports.onKirariModerationChanged = onDocumentUpdated(
  "kirari/{reelId}",
  notificationTriggers.kirariModerationChanged,
);
exports.onKirariCommentModerationChanged = onDocumentUpdated(
  "kirari/{reelId}/comments/{commentId}",
  notificationTriggers.kirariCommentModerationChanged,
);
exports.onKirariAudioModerationChanged = onDocumentUpdated(
  "kirariAudio/{audioId}",
  notificationTriggers.kirariAudioModerationChanged,
);
exports.unblockUser = onCall(
  { region: "us-central1" },
  socialGraph.unblockUser,
);

const sounds = [
  'an1','an2','an3','an4','an5','an6','an7',
  'an8','an9','an10','an11','an12','an13','an14',
  'an15','an16','an17','an18','an19','an20','an21'
];

function randomSound() {
  return sounds[Math.floor(Math.random() * sounds.length)];
}

const MAX_NOTIFICATION_TEXT = 240;
const MAX_NOTIFICATION_NAME = 80;

function validId(value) {
  return typeof value === "string" && value.length > 0 && value.length <= 128;
}

function displayText(value, fallback, limit = MAX_NOTIFICATION_NAME) {
  return typeof value === "string" && value.trim()
    ? value.trim().slice(0, limit)
    : fallback;
}

const ROLLBACK_MAX_AGE_MS = 30 * 60 * 1000;
const MAX_FAREWELL_LENGTH = 500;

function callableString(value, maxLength) {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= maxLength;
}

function createdAtMillis(value) {
  if (value && typeof value.toDate === "function") return value.toDate().getTime();
  if (value instanceof Date) return value.getTime();
  return NaN;
}

function callableError(error) {
  if (error instanceof HttpsError) throw error;
  console.error("disbandGroup cleanup failed", error);
  throw new HttpsError("internal", "Group cleanup did not complete. Please retry.");
}

exports.disbandGroup = onCall({ region: "us-central1" }, async (request) => {
  if (!request.auth) {
    throw new HttpsError("unauthenticated", "Authentication is required.");
  }

  const data = request.data;
  if (!data || typeof data !== "object" || !callableString(data.groupId, 128)) {
    throw new HttpsError("invalid-argument", "groupId must be a non-empty string of at most 128 characters.");
  }
  if (data.mode !== "disband" && data.mode !== "rollback") {
    throw new HttpsError("invalid-argument", "mode must be disband or rollback.");
  }
  if (data.farewellMessage !== undefined &&
      (typeof data.farewellMessage !== "string" ||
       data.farewellMessage.trim().length > MAX_FAREWELL_LENGTH)) {
    throw new HttpsError("invalid-argument", "farewellMessage must be at most 500 characters.");
  }

  const groupId = data.groupId.trim();
  const mode = data.mode;
  const uid = request.auth.uid;
  const db = getFirestore();
  const groupRef = db.collection("groups").doc(groupId);
  let groupData;

  try {
    const transactionResult = await db.runTransaction(async (transaction) => {
      const groupSnap = await transaction.get(groupRef);
      if (!groupSnap.exists) return null; // Idempotent success after deletion.

      const current = groupSnap.data() || {};
      const founderId = current.founderId || current.ownerId;
      if (founderId !== uid) {
        throw new HttpsError("permission-denied", "Only the group founder may remove this group.");
      }
      if (current.deletionPending === true &&
          (current.deletionRequestedBy !== uid || current.deletionMode !== mode)) {
        throw new HttpsError("failed-precondition", "Group deletion is already in progress.");
      }
      if (mode === "rollback") {
        const ageMs = Date.now() - createdAtMillis(current.createdAt);
        if (!Number.isInteger(current.membersCount) || current.membersCount > 1 ||
            !Number.isFinite(ageMs) || ageMs < 0 || ageMs > ROLLBACK_MAX_AGE_MS) {
          throw new HttpsError(
            "failed-precondition",
            "Rollback is only available for a recently created one-member group.",
          );
        }
      }

      // This marker closes all rule-based client access while the privileged
      // cleanup below is in progress. A retry by the same founder/mode resumes it.
      if (current.deletionPending !== true) {
        transaction.update(groupRef, {
          deletionPending: true,
          isSearchable: false,
          deletionRequestedBy: uid,
          deletionMode: mode,
          deletionMarkedAt: FieldValue.serverTimestamp(),
        });
      }
      return current;
    });
    if (transactionResult === null) return { ok: true, alreadyDeleted: true };
    groupData = transactionResult;
  } catch (error) {
    callableError(error);
  }

  try {
    // Read recipients only after the marker is committed, preventing clients
    // from changing membership during the teardown.
    const membersSnap = await groupRef.collection("members").get();
    const memberIds = membersSnap.docs
      .map((member) => member.id)
      .filter((memberId) => validId(memberId));
    const founderId = groupData.founderId || groupData.ownerId;

    // Delete storage first: if it fails, the marked group remains so a retry
    // can finish cleanup instead of silently leaving orphaned objects.
    await getStorage().bucket().deleteFiles({ prefix: `groups/${groupId}/` });

    if (mode === "disband") {
      const groupName = displayText(groupData.name, "مجموعة");
      const farewell = typeof data.farewellMessage === "string"
        ? data.farewellMessage.trim()
        : "";
      const body = farewell || `تم تفكيك مجموعة "${groupName}".`;
      for (const memberId of memberIds) {
        if (memberId === founderId) continue;
        const userRef = db.collection("users").doc(memberId);
        const notificationRef = userRef.collection("notifications")
          .doc(`group_disbanded_${groupId}`);
        await db.runTransaction(async (transaction) => {
          const [existing, userSnapshot] = await Promise.all([
            transaction.get(notificationRef),
            transaction.get(userRef),
          ]);
          if (existing.exists) return;
          const preferences = userSnapshot.data()?.notificationPreferences || {};
          if (preferences.groups === false || preferences.inAppEnabled === false) return;
          transaction.create(notificationRef, {
            type: "group_disbanded",
            actorId: founderId,
            targetId: groupId,
            action: "group_disbanded",
            destination: "/groups",
            metadata: {
              groupId,
              groupName,
              title: "تم تفكيك المجموعة",
              body: body.slice(0, 1000),
            },
            groupKey: null,
            createdAt: FieldValue.serverTimestamp(),
            firstCreatedAt: FieldValue.serverTimestamp(),
            lastActivityAt: FieldValue.serverTimestamp(),
            readAt: null,
            pushWorthy: false,
          });
          transaction.set(userRef, {
            unreadNotificationsCount: FieldValue.increment(1),
          }, { merge: true });
        });
      }
    }

    await db.recursiveDelete(groupRef);
    return { ok: true, alreadyDeleted: false };
  } catch (error) {
    callableError(error);
  }
});

function messagePreview(message, senderName, includeSender) {
  const text = typeof message.text === "string" ? message.text.trim().slice(0, MAX_NOTIFICATION_TEXT) : "";
  const prefix = includeSender ? `${senderName}: ` : "";
  if (text) return `${prefix}${text}`;
  const media = { image: "🖼️ صورة", gif: "🎞️ GIF", sticker: "🏷️ ملصق", audio: "🎤 رسالة صوتية", video: "🎥 فيديو" };
  return `${prefix}${media[message.mediaType] || "📎 ملف"}`;
}

async function removeInvalidToken(db, userId, token, error) {
  const invalid = error && (
    error.code === "messaging/registration-token-not-registered" ||
    error.code === "messaging/invalid-registration-token"
  );
  if (!invalid || !validId(userId) || typeof token !== "string") return;
  // Do not erase a freshly rotated token after an old send fails.
  await db.runTransaction(async (tx) => {
    const ref = db.collection("users").doc(userId);
    const snap = await tx.get(ref);
    if (snap.exists && snap.data().fcmToken === token) {
      tx.update(ref, { fcmToken: FieldValue.delete() });
    }
  }).catch(() => {});
}

const legacyOnNewGroupMessage = onDocumentCreated(
  "groups/{groupId}/messages/{messageId}",
  async (event) => {
    const message = event.data && event.data.data();
    const groupId = event.params.groupId;
    const messageId = event.params.messageId;
    const db = getFirestore();

    if (!message || typeof message !== "object" || message.type === 'systemEvent' || !validId(message.senderId)) return;
    if (typeof message.text !== "undefined" && typeof message.text !== "string") return;
    if (message.text && message.text.length > 4000) return;
    if (message.mediaType && typeof message.mediaType !== "string") return;
    const groupRef = db.collection("groups").doc(groupId);
    const [groupDoc, senderDoc, senderMember] = await Promise.all([
      groupRef.get(), db.collection("users").doc(message.senderId).get(), groupRef.collection("members").doc(message.senderId).get(),
    ]);
    if (!groupDoc.exists || !senderDoc.exists || !senderMember.exists) return;

    const membersSnap = await db
      .collection("groups")
      .doc(groupId)
      .collection("members")
      .get();

    const senderId = message.senderId;
    const recipients = [];

    for (const memberDoc of membersSnap.docs) {
      const memberId = memberDoc.id;
      if (memberId === senderId) continue;
      if (memberId === 'system') continue;

      const userDoc = await db.collection("users").doc(memberId).get();
      const token = userDoc.data()?.fcmToken;
      if (typeof token === "string" && token.length <= 4096) recipients.push({ memberId, token });
    }

    if (recipients.length === 0) return;

    const senderName = displayText(senderDoc.data()?.username, "شخص ما");
    const groupName = displayText(groupDoc.data()?.name, "مجموعة");

    const body = messagePreview(message, senderName, true);

    const sound = randomSound();

    // FCM accepts at most 500 registration tokens per multicast request.
    for (let offset = 0; offset < recipients.length; offset += 500) {
      const chunk = recipients.slice(offset, offset + 500);
      const result = await getMessaging().sendEachForMulticast({
        tokens: chunk.map(({ token }) => token),
        notification: { title: groupName, body },
        android: {
          notification: {
            sound,
            channelId: `pubget_reply_group`,
          },
        },
        data: {
          type: 'group_chat',
          refId: groupId,
          senderId: senderId,
          senderName: senderName,
          contextName: groupName,
          commentId: '',
          messageId: messageId,
        },
      });
      await Promise.all(result.responses.map((response, index) =>
        response.success ? null : removeInvalidToken(db, chunk[index].memberId, chunk[index].token, response.error)
      ));
    }
  }
);

// Replaces the legacy per-token FCM path with the PROMPT 08 builder so
// unreadPrivateMessagesCount and push share one idempotent write.
exports.onNewPrivateMessage = onDocumentCreated(
  "privateChats/{chatId}/messages/{messageId}",
  notificationTriggers.privateMessage,
);

const legacyOnJoinRequest = onDocumentCreated(
  "groups/{groupId}/requests/{requestId}",
  async (event) => {
    const request = event.data && event.data.data();
    const groupId = event.params.groupId;
    const db = getFirestore();

    if (!request || typeof request !== "object" || !validId(request.userId) ||
        (typeof request.status !== "undefined" && request.status !== "pending")) return;
    const groupDoc = await db.collection("groups").doc(groupId).get();
    if (!groupDoc.exists) return;
    const groupData = groupDoc.data() || {};
    const ownerId = groupData.founderId || groupData.ownerId;
    const groupName = displayText(groupDoc.data()?.name, "مجموعة");
    if (!validId(ownerId)) return;

    const ownerDoc = await db.collection("users").doc(ownerId).get();
    const token = ownerDoc.data()?.fcmToken;
    if (typeof token !== "string" || token.length > 4096) return;

    const requesterDoc = await db
      .collection("users")
      .doc(request.userId)
      .get();
    if (!requesterDoc.exists) return;
    const requesterName = displayText(requesterDoc.data()?.username, "شخص ما");

    const sound = randomSound();

    await getMessaging().send({
      token,
      notification: {
        title: groupName,
        body: `${requesterName} يريد الانضمام للمجموعة`,
      },
      android: {
        notification: {
          sound,
          channelId: `pubget_channel_${sound}`,
        },
      },
      data: {
        type: 'join_request',
        refId: groupId,
        senderId: request.userId ?? '',
        senderName: requesterName,
        contextName: groupName,
        commentId: '',
        messageId: '',
      },
    }).catch(async (error) => {
      await removeInvalidToken(db, ownerId, token, error);
    });
  }
);

// ══════════════════════════════════════════════════════════════
// ✅ لعبة المافيا (مجلد منفصل تماماً src/mafia/)
// ══════════════════════════════════════════════════════════════
const lobbyManager = require("./src/mafia/lobbyManager");
const phaseScheduler = require("./src/mafia/phaseScheduler");
const disconnectHandler = require("./src/mafia/disconnectHandler");
const mafiaLeaveGame = require("./src/mafia/leaveGame");

exports.processExpiredLobbies = lobbyManager.processExpiredLobbies;
exports.processPhaseTransitions = phaseScheduler.processPhaseTransitions;
exports.markDisconnectedPlayers = disconnectHandler.markDisconnectedPlayers;
exports.leaveMafiaGame = onCall({ region: "us-central1" }, mafiaLeaveGame.leaveMafiaGame);