"use strict";

const { spawn } = require("node:child_process");
const fs = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");

// Shared by group chat (PROMPT 07) and private chats. Captures collection,
// owner id (groupId or chatId), mediaId, and the original file extension.
const ORIGINAL_PATTERN =
  /^(groups|privateChats)\/([^/]+)\/media\/([^/]+)_original\.([a-zA-Z0-9]+)$/;

// Derivative sizes. The chat bubble is at most ~75% of the viewport width and
// the pipeline runs on phones with DPR 3, so a 250-logical-px bubble needs up
// to ~750 physical px to stay sharp. 320px thumbnails were visibly upscaled and
// therefore blurry; 640 covers DPR 3 with headroom, and 1600 covers the
// full-screen viewer without making the bubble payload heavy.
const THUMBNAIL_MAX_EDGE = 640;
const MEDIUM_MAX_EDGE = 1600;

// R2 chat originals are capability-issued scoped keys, not GCS object names.
const CHAT_R2_ORIGINAL =
  /^(groups|privateChats)\/([^/]+)\/([A-Za-z0-9_-]{1,128})\/([A-Za-z0-9_-]{1,80})\.(jpg|jpeg|png|webp|gif|mp4|webm|mov|mp3|aac|ogg|m4a)$/;

function isChatR2Original(key) {
  return typeof key === "string" && CHAT_R2_ORIGINAL.test(key) &&
    !/_(?:thumb|medium)\.jpg$/.test(key);
}

function chatDerivativeKey(originalPath, suffix) {
  const match = CHAT_R2_ORIGINAL.exec(originalPath || "");
  if (!match) return null;
  return `${match[1]}/${match[2]}/${match[3]}/${match[4]}_${suffix}.jpg`;
}

function runFfmpeg(binary, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(binary, args, { stdio: "ignore" });
    child.once("error", reject);
    child.once("exit", (code) => {
      if (code === 0) resolve();
      else reject(new Error(`ffmpeg exited with code ${code}`));
    });
  });
}

/// Display-oriented pixel dimensions of an already-rotated raster.
async function readDimensions(file) {
  const sharp = require("sharp");
  const metadata = await sharp(file).metadata();
  const width = Number(metadata.width) || 0;
  const height = Number(metadata.height) || 0;
  if (width <= 0 || height <= 0) return null;
  return { width, height };
}

function createGroupMediaPipeline({ db, bucket, randomUUID, preserveReadyStatus = false }) {
  return async function processGroupMedia(event) {
    const object = event.data || {};
    const match = ORIGINAL_PATTERN.exec(object.name || "");
    const r2Original = !match && isChatR2Original(object.name);
    if (!match && !r2Original) return null;
    const collection = match ? match[1] : event.collection;
    const ownerId = match ? match[2] : event.ownerId;
    const mediaId = match ? match[3] : event.mediaId;
    if (!collection || !ownerId || !mediaId) return null;
    const contentType = object.contentType || "";
    const isImage = contentType.startsWith("image/");
    const isVideo = contentType.startsWith("video/");
    const isAudio = contentType.startsWith("audio/");
    if (!isImage && !isVideo && !isAudio) return null;

    const sourcePath = object.name;
    const extension = match ? match[4] : sourcePath.split(".").pop();
    const workDir = await fs.mkdtemp(path.join(os.tmpdir(), "pubget-chat-"));
    const sourceFile = path.join(workDir, `source.${extension}`);
    const thumbnailFile = path.join(workDir, "thumbnail.jpg");
    const mediumFile = path.join(workDir, "medium.jpg");
    const thumbPath = r2Original
      ? chatDerivativeKey(sourcePath, "thumb")
      : `${collection}/${ownerId}/media/${mediaId}_thumb.jpg`;
    const mediumPath = r2Original
      ? chatDerivativeKey(sourcePath, "medium")
      : `${collection}/${ownerId}/media/${mediaId}_medium.jpg`;
    const mediaRef = db.collection(collection).doc(ownerId)
      .collection("media").doc(mediaId);

    // R2 chat registration owns the original and its ready state. A
    // Firestore create trigger may run after the message has already been
    // deleted, so it must never recreate a missing/deleting media document.
    if (preserveReadyStatus) {
      const active = await db.runTransaction(async (transaction) => {
        const current = await transaction.get(mediaRef);
        if (!current.exists) return false;
        const saved = current.data() || {};
        if (saved.status !== "ready" || saved.originalPath !== sourcePath ||
            saved.uploaderId !== (object.metadata && object.metadata.uploadedBy)) {
          return false;
        }
        transaction.update(mediaRef, {
          derivativeStatus: "processing",
          derivativeAttempts: (Number(saved.derivativeAttempts) || 0) + 1,
          derivativeStartedAt: new Date(),
          processingError: null,
        });
        return true;
      });
      if (!active) {
        // A cleanup job can win the race before this trigger starts. Delete
        // deterministic derivative names as well, in case a previous attempt
        // wrote them before the metadata document was removed.
        await Promise.all([thumbPath, mediumPath].filter(Boolean).map(async (key) => {
          await bucket.file(key).delete({ ignoreNotFound: true });
        }));
        return null;
      }
    } else {
      await mediaRef.set({
        mediaId,
        uploaderId: object.metadata && object.metadata.uploadedBy || null,
        mediaType: isImage ? "image" : isVideo ? "video" : "audio",
        originalPath: sourcePath,
        status: "processing",
        createdAt: new Date(),
      }, { merge: true });
    }

    // Voice notes: 60s / 10MB client contract. Storage allows 25MB; reject
    // oversized originals here so sendGroupMessage never sees them as ready.
    if (isAudio) {
      const size = Number(object.size) || 0;
      if (size > 10 * 1024 * 1024) {
        if (preserveReadyStatus) {
          await db.runTransaction(async (transaction) => {
            const current = await transaction.get(mediaRef);
            if (!current.exists || current.data()?.status !== "ready" ||
                current.data()?.originalPath !== sourcePath) return;
            transaction.update(mediaRef, {
              derivativeStatus: "failed",
              processingError: "audio-too-large",
              failedAt: new Date(),
            });
          });
        } else {
          await mediaRef.set({
            status: "failed",
            errorCode: "audio-too-large",
            failedAt: new Date(),
          }, { merge: true });
        }
        return null;
      }
      if (preserveReadyStatus) {
        await db.runTransaction(async (transaction) => {
          const current = await transaction.get(mediaRef);
          if (!current.exists || current.data()?.status !== "ready" ||
              current.data()?.originalPath !== sourcePath) return;
          transaction.update(mediaRef, {
            derivativeStatus: "ready",
            thumbnailPath: null,
            mediumPath: null,
            processedAt: new Date(),
            maxDurationSeconds: 60,
            processingError: null,
          });
        });
      } else {
        await mediaRef.set({
          status: "ready",
          thumbnailPath: null,
          mediumPath: null,
          processedAt: new Date(),
          maxDurationSeconds: 60,
        }, { merge: true });
      }
      return null;
    }

    try {
      await bucket.file(sourcePath).download({ destination: sourceFile });
      if (isImage) {
        const sharp = require("sharp");
        // fit: "inside" never crops, so the derivative keeps the source ratio
        // and the client can render the bubble at the real aspect ratio.
        await sharp(sourceFile).rotate().resize({
          width: THUMBNAIL_MAX_EDGE,
          height: THUMBNAIL_MAX_EDGE,
          fit: "inside",
          withoutEnlargement: true,
        }).jpeg({ quality: 74, mozjpeg: true }).toFile(thumbnailFile);
        await sharp(sourceFile).rotate().resize({
          width: MEDIUM_MAX_EDGE,
          height: MEDIUM_MAX_EDGE,
          fit: "inside",
          withoutEnlargement: true,
        }).jpeg({ quality: 84, mozjpeg: true }).toFile(mediumFile);
      } else {
        const ffmpeg = require("ffmpeg-static");
        await runFfmpeg(ffmpeg, [
          "-ss", "00:00:00.500", "-i", sourceFile,
          "-frames:v", "1", "-vf",
          `scale='min(${THUMBNAIL_MAX_EDGE},iw)':-2:force_original_aspect_ratio=decrease`,
          "-q:v", "4", "-y", thumbnailFile,
        ]);
      }

      // Display-oriented dimensions of the source. Without these the client has
      // to guess an aspect ratio and every photo gets cropped or letterboxed in
      // the bubble, and the image has to be probed (a full decode) at render
      // time. Read them once here, server-side, and ship them on the document.
      const dimensions = await readDimensions(
        isImage ? mediumFile : thumbnailFile,
      );
      const width = dimensions ? dimensions.width : null;
      const height = dimensions ? dimensions.height : null;

      const uploadOptions = {
        resumable: false,
        metadata: {
          contentType: "image/jpeg",
          metadata: {
            generatedBy: "pubget-chat-v1",
          },
        },
      };
      await bucket.upload(thumbnailFile, {
        ...uploadOptions,
        destination: thumbPath,
      });
      if (isImage) {
        await bucket.upload(mediumFile, {
          ...uploadOptions,
          destination: mediumPath,
        });
      }
      if (preserveReadyStatus) {
        const finalized = await db.runTransaction(async (transaction) => {
          const current = await transaction.get(mediaRef);
          if (!current.exists || current.data()?.status !== "ready" ||
              current.data()?.originalPath !== sourcePath) return false;
          transaction.update(mediaRef, {
            derivativeStatus: "ready",
            thumbnailPath: thumbPath,
            mediumPath: isImage ? mediumPath : null,
            ...(width && height ? { width, height } : {}),
            processedAt: new Date(),
            processingError: null,
          });
          return true;
        });
        if (!finalized) {
          // Deletion won while FFmpeg/Sharp or the R2 writes were in flight.
          // Remove every derivative produced by this attempt. If this fails,
          // the trigger retry re-enters the inactive-media branch above.
          await Promise.all([thumbPath, ...(isImage ? [mediumPath] : [])].map(async (key) => {
            await bucket.file(key).delete({ ignoreNotFound: true });
          }));
          return null;
        }
      } else {
        await mediaRef.set({
          status: "ready",
          thumbnailPath: thumbPath,
          mediumPath: isImage ? mediumPath : null,
          ...(width && height ? { width, height } : {}),
          processedAt: new Date(),
        }, { merge: true });
      }

      const messages = await db.collection(collection).doc(ownerId)
        .collection("messages").where("mediaId", "==", mediaId).limit(10).get();
      const batch = db.batch();
      messages.docs.forEach((doc) => batch.update(doc.ref, {
        thumbnailUrl: thumbPath,
        ...(isImage ? { mediaUrl: mediumPath } : {}),
        ...(width && height ? { mediaWidth: width, mediaHeight: height } : {}),
      }));
      if (!messages.empty) await batch.commit();
    } catch (error) {
      if (preserveReadyStatus) {
        // Remove partial outputs before recording a failed derivative attempt.
        // If R2 is still unavailable this throws, allowing the trigger retry to
        // finish cleanup rather than leaving an unreferenced rendition behind.
        await Promise.all([thumbPath, ...(isImage ? [mediumPath] : [])].map(async (key) => {
          await bucket.file(key).delete({ ignoreNotFound: true });
        }));
        // Never resurrect a deleted attachment or overwrite its deletion state.
        await db.runTransaction(async (transaction) => {
          const current = await transaction.get(mediaRef);
          if (!current.exists || current.data()?.status !== "ready" ||
              current.data()?.originalPath !== sourcePath) return;
          transaction.update(mediaRef, {
            derivativeStatus: "failed",
            processingError: "processing-failed",
            failedAt: new Date(),
          });
        });
      } else {
        await mediaRef.set({
          status: "failed",
          errorCode: "processing-failed",
          failedAt: new Date(),
        }, { merge: true });
      }
      console.error("Chat media processing failed", {
        collection,
        ownerId,
        mediaId,
        error: error && error.message,
      });
      throw error;
    } finally {
      await fs.rm(workDir, { recursive: true, force: true });
    }
    return null;
  };
}

/**
 * Firestore-triggered entry point for R2-backed chat media. The client has
 * already uploaded the original and written a ready media document, so the
 * trigger only enriches it with real derivatives; it never delays sending by
 * flipping the status back to `processing`.
 */
function createChatMediaDocumentProcessor({ db, bucket, randomUUID }) {
  const process = createGroupMediaPipeline({
    db,
    bucket,
    randomUUID,
    preserveReadyStatus: true,
  });
  return async function processChatMediaDocument(event) {
    const data = event && event.data && typeof event.data.data === "function"
      ? event.data.data() || {}
      : {};
    if (data.mediaBackend !== "r2") return null;
    const groupId = event && event.params && event.params.groupId;
    const chatId = event && event.params && event.params.chatId;
    const mediaId = event && event.params && event.params.mediaId;
    if (!mediaId || (!groupId && !chatId)) return null;
    const originalPath = data.originalPath;
    if (!isChatR2Original(originalPath)) return null;
    if (originalPath.split("/")[2] !== data.uploaderId) return null;
    const contentType = typeof data.contentType === "string" ? data.contentType : "";
    if (!/^(?:image|video|audio)\//.test(contentType)) return null;
    return process({
      data: {
        name: originalPath,
        contentType,
        size: Number(data.sizeBytes) || 0,
        metadata: { uploadedBy: data.uploaderId },
      },
      collection: groupId ? "groups" : "privateChats",
      ownerId: groupId || chatId,
      mediaId,
    });
  };
}

module.exports = {
  ORIGINAL_PATTERN,
  createGroupMediaPipeline,
  createChatMediaDocumentProcessor,
  isChatR2Original,
  chatDerivativeKey,
};