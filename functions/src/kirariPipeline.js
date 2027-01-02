"use strict";

const fs = require("node:fs");
const fsp = require("node:fs/promises");
const os = require("node:os");
const path = require("node:path");
const { randomUUID } = require("node:crypto");
const { spawn } = require("node:child_process");
const { KIRARI, transitionStatus } = require("./kirariDomain");
const { moderateEditCopy } = require("./contentFilter");

function run(binary, args) {
  return new Promise((resolve, reject) => {
    const child = spawn(binary, args, { stdio: ["ignore", "ignore", "pipe"] });
    let stderr = "";
    child.stderr.on("data", (chunk) => { stderr += chunk.toString(); });
    child.once("error", reject);
    child.once("exit", (code) => code === 0
      ? resolve(stderr)
      : reject(new Error(`Kirari FFmpeg failed (${code}): ${stderr.slice(-1200)}`)));
  });
}

function ffmpegBinary() {
  try {
    const binary = require("ffmpeg-static");
    if (binary && fs.existsSync(binary)) return binary;
  } catch (_) {
    // The deployed runtime may provide ffmpeg on PATH.
  }
  return "ffmpeg";
}

function ffprobeBinary() {
  try {
    const binary = require("ffprobe-static").path;
    if (binary && fs.existsSync(binary)) return binary;
  } catch (_) {
    // Fall back to parsing FFmpeg's input metadata.
  }
  return null;
}

async function probeVideo(binary, file) {
  const ffprobe = ffprobeBinary();
  if (ffprobe) {
    const output = await new Promise((resolve, reject) => {
      const child = spawn(ffprobe, [
        "-v", "error", "-show_entries",
        "format=duration:stream=codec_type,width,height",
        "-of", "json", file,
      ], { stdio: ["ignore", "pipe", "pipe"] });
      let stdout = "";
      let stderr = "";
      child.stdout.on("data", (chunk) => { stdout += chunk.toString(); });
      child.stderr.on("data", (chunk) => { stderr += chunk.toString(); });
      child.once("error", reject);
      child.once("exit", (code) => code === 0 ? resolve(stdout) : reject(new Error(stderr)));
    });
    const parsed = JSON.parse(output);
    const streams = parsed.streams || [];
    const video = streams.find((stream) => stream.codec_type === "video");
    const audio = streams.some((stream) => stream.codec_type === "audio");
    return {
      durationSeconds: Number(parsed.format?.duration || 0),
      width: Number(video?.width || 0),
      height: Number(video?.height || 0),
      hasAudio: audio,
    };
  }
  const stderr = await new Promise((resolve, reject) => {
    const child = spawn(binary, ["-i", file], { stdio: ["ignore", "ignore", "pipe"] });
    let output = "";
    child.stderr.on("data", (chunk) => { output += chunk.toString(); });
    child.once("error", reject);
    // ffmpeg -i without an output target exits non-zero after printing metadata.
    child.once("exit", () => resolve(output));
  });
  const match = /Duration:\s*(\d+):(\d+):(\d+(?:\.\d+)?)/.exec(stderr);
  const dimensions = /(\d{2,5})x(\d{2,5})/.exec(stderr);
  if (!match) throw new Error("Unable to read video duration.");
  return {
    durationSeconds: Number(match[1]) * 3600 + Number(match[2]) * 60 + Number(match[3]),
    width: dimensions ? Number(dimensions[1]) : 0,
    height: dimensions ? Number(dimensions[2]) : 0,
    hasAudio: /Audio:/.test(stderr),
  };
}

function renditionArgs(source, output, height, bitrate) {
  const width = Math.floor((height * 9 / 16) / 2) * 2;
  const videoFilter = [
    "scale=" + width + ":" + height + ":force_original_aspect_ratio=increase",
    "crop=" + width + ":" + height,
  ].join(",");
  return [
    "-i", source, "-map", "0:v:0", "-map", "0:a?",
    "-vf", videoFilter,
    "-c:v", "libx264", "-preset", "veryfast", "-b:v", bitrate,
    "-maxrate", bitrate, "-bufsize", bitrate,
    "-c:a", "aac", "-b:a", "96k",
    "-movflags", "+faststart", "-y", output,
  ];
}

function isPortraitVideo(metadata) {
  return Number(metadata?.width) > 0 &&
    Number(metadata?.height) > Number(metadata?.width);
}

function outputDurationSeconds(clipDuration, speed) {
  const duration = Math.max(0, Number(clipDuration) || 0);
  const rate = Math.max(0.5, Math.min(2, Number(speed) || 1));
  return duration / rate;
}

function buildAudioAttribution(audioId, audioData) {
  if (!audioId || !audioData) return null;
  return {
    audioId,
    title: audioData.title || audioData.displayName || audioData.name || "Original audio",
    artist: audioData.artist || "",
    license: audioData.license || "unknown",
    attribution: audioData.attribution || "",
    sourceCreatorId: audioData.creatorId || null,
  };
}

function escapeDrawtext(value) {
  return String(value).replace(/\\/g, "\\\\")
    .replace(/:/g, "\\:").replace(/'/g, "\\'")
    .replace(/%/g, "\\%");
}

function editorVideoFilter(width, height, settings) {
  const requestedCropX = Number(settings.cropX ?? 0.5);
  const requestedCropY = Number(settings.cropY ?? 0.5);
  const cropX = Number.isFinite(requestedCropX) ? Math.max(0, Math.min(1, requestedCropX)) : 0.5;
  const cropY = Number.isFinite(requestedCropY) ? Math.max(0, Math.min(1, requestedCropY)) : 0.5;
  const filters = [
    "scale=" + width + ":" + height + ":force_original_aspect_ratio=increase",
    "crop=" + width + ":" + height + ":(iw-" + width + ")*" + cropX + ":(ih-" + height + ")*" + cropY,
  ];
  switch (settings.filter) {
    case "warm": filters.push("eq=saturation=1.15:contrast=1.05", "colorbalance=rs=.08:gs=.02"); break;
    case "cool": filters.push("eq=saturation=1.1", "colorbalance=bs=.10"); break;
    case "mono": filters.push("hue=s=0"); break;
    case "vivid": filters.push("eq=saturation=1.35:contrast=1.1"); break;
    default: break;
  }
  if (settings.overlayText) {
    const start = Math.max(0, Number(settings.overlayStartSeconds ?? settings.trimStartSeconds ?? 0) -
      Number(settings.trimStartSeconds || 0));
    const end = Math.max(start, Number(settings.overlayEndSeconds ?? settings.trimEndSeconds ?? 60) -
      Number(settings.trimStartSeconds || 0));
    filters.push("drawtext=text='" + escapeDrawtext(settings.overlayText) +
      "':fontcolor=white:fontsize=42:borderw=3:bordercolor=black@0.7:x=(w-text_w)/2:y=h*0.78" +
      ":enable='between(t," + start + "," + end + ")'");
  }
  filters.push("setpts=PTS/" + settings.speed);
  return filters.join(",");
}
function createKirariPipeline({ db, bucket }) {
  return async (event) => {
    const object = event.data || event;
    const objectName = object.name || "";
    const match = /^kirari\/([^/]+)\/([^/]+)\/source\.mp4$/.exec(objectName);
    if (!match || !object.bucket || object.bucket !== bucket.name) return null;
    const [, uid, reelId] = match;
    const ref = db.collection("kirari").doc(reelId);
    const snap = await ref.get();
    if (!snap.exists) return null;
    const reel = snap.data();
    if (reel.creatorId !== uid || reel.originalStoragePath !== objectName) return null;
    if (["published", "rejected", "deleted"].includes(reel.status)) return null;
    if (!["uploading", "processing"].includes(reel.status)) return null;

    const sourceSize = Number(object.size || 0);
    const sourceType = String(object.contentType || "");
    // Every invocation needs a unique lease token. Reusing the object
    // generation would let a delayed duplicate trigger share a renewed lease.
    const leaseId = randomUUID();
    const leaseAcquired = await db.runTransaction(async (tx) => {
      const current = await tx.get(ref);
      if (!current.exists || !["uploading", "processing"].includes(current.data()?.status) ||
          !transitionStatus(current.data()?.status, "processing")) return false;
      const leaseUntil = current.data()?.processingLeaseUntil?.toMillis?.() || 0;
      if (leaseUntil > Date.now()) return false;
      tx.update(ref, {
        status: "processing",
        processingLeaseId: leaseId,
        processingLeaseUntil: new Date(Date.now() + 10 * 60 * 1000),
      });
      return true;
    });
    if (!leaseAcquired) return null;

    const lockRef = db.collection("kirariUploadLocks").doc(uid);
    async function withLease(patch) {
      return db.runTransaction(async (tx) => {
        const latest = await tx.get(ref);
        if (!latest.exists) return false;
        const data = latest.data() || {};
        if (data.processingLeaseId !== leaseId ||
            !["processing", "preparing"].includes(data.status)) return false;
        if (patch.status && !transitionStatus(data.status, patch.status)) return false;
        tx.update(ref, patch);
        return true;
      });
    }
    async function releaseUploadLock() {
      await db.runTransaction(async (tx) => {
        const [lock, latest] = await Promise.all([tx.get(lockRef), tx.get(ref)]);
        if (!lock.exists || lock.data()?.reelId !== reelId) return;
        const status = latest.exists ? latest.data()?.status : "deleted";
        // A stale pipeline invocation must not release the lock while a newer
        // lease for this same reel is still processing.
        if (!["processing", "preparing"].includes(status)) tx.delete(lockRef);
      });
    }

    async function publishWithLease(patch, audioTrack) {
      return db.runTransaction(async (tx) => {
        const latest = await tx.get(ref);
        if (!latest.exists || latest.data()?.processingLeaseId !== leaseId ||
            latest.data()?.status !== "preparing" ||
            !transitionStatus(latest.data()?.status, "published")) return false;
        const latestTrack = audioTrack?.exists ? await tx.get(audioTrack.ref) : null;
        if (audioTrack?.exists && (!latestTrack?.exists ||
            latestTrack.data()?.status !== "approved" ||
            latestTrack.data()?.allowReuse !== true)) {
          throw new Error("Selected Kirari audio is no longer approved for reuse.");
        }
        if (latestTrack?.exists && latest.data()?.audioUsageCounted !== true) {
          tx.update(audioTrack.ref, {
            usageCount: Math.max(0, Number(latestTrack.data()?.usageCount) || 0) + 1,
            updatedAt: new Date(),
          });
        }
        tx.update(ref, patch);
        return true;
      });
    }
    if (sourceSize <= 0 || sourceSize > KIRARI.maxBytes || !sourceType.startsWith("video/")) {
      await withLease({
        status: "failed",
        failureReason: "invalid-source",
        failedAt: new Date(),
        processingLeaseId: null,
        processingLeaseUntil: new Date(0),
      });
      await releaseUploadLock();
      return null;
    }
    const dir = await fsp.mkdtemp(path.join(os.tmpdir(), "kirari-"));
    const source = path.join(dir, "source.mp4");
    const ffmpeg = ffmpegBinary();
    try {
      await bucket.file(objectName).download({ destination: source });
      const metadata = await probeVideo(ffmpeg, source);
      if (!isPortraitVideo(metadata)) {
        const rejected = await withLease({
          status: "rejected", moderationStatus: "rejected",
          failureReason: "orientation",
          moderationReason: "Kirari source videos must be vertical.",
          rejectedAt: new Date(),
          processingLeaseId: null,
          processingLeaseUntil: new Date(0),
        });
        if (rejected) await releaseUploadLock();
        return null;
      }
      if (metadata.durationSeconds < KIRARI.minDurationSeconds ||
          metadata.durationSeconds > KIRARI.maxDurationSeconds) {
        const rejected = await withLease({
          status: "rejected", moderationStatus: "rejected",
          failureReason: "duration",
          moderationReason: "Kirari videos must be between 3 and 60 seconds.",
          rejectedAt: new Date(),
          processingLeaseId: null,
          processingLeaseUntil: new Date(0),
        });
        if (rejected) await releaseUploadLock();
        return null;
      }
      const decision = moderateEditCopy({
        caption: reel.caption,
        animeTag: (reel.hashtags || []).join(" "),
      });
      if (decision.flagged) {
        const flagged = await withLease({
          moderationStatus: "review_pending",
          moderationReason: decision.reason || "Content did not pass moderation.",
        });
        if (!flagged) {
          await releaseUploadLock();
          return null;
        }
        await db.collection("kirariModerationQueue").doc("reel_" + reelId).set({
          contentType: "reel", reelId, status: "pending",
          reason: decision.reason || "Automated text moderation flagged this upload.",
          queuedAt: new Date(),
        }, { merge: true });
      }
      const preparing = await withLease({
        status: "preparing",
        durationSeconds: Math.round(metadata.durationSeconds * 1000) / 1000,
        sourceWidth: metadata.width,
        sourceHeight: metadata.height,
        preparingAt: new Date(),
      });
      if (!preparing) {
        await releaseUploadLock();
        return null;
      }
      const settings = reel.editSettings || {};
      const trimStart = Math.max(0, Math.min(Number(settings.trimStartSeconds) || 0, Math.max(0, metadata.durationSeconds - 3)));
      const requestedEnd = Number(settings.trimEndSeconds);
      const trimEnd = Math.min(metadata.durationSeconds, Math.max(trimStart + 3, requestedEnd > trimStart ? requestedEnd : metadata.durationSeconds));
      const clipDuration = trimEnd - trimStart;
      const speed = Math.max(0.5, Math.min(2, Number(settings.speed) || 1));
      const outputDuration = outputDurationSeconds(clipDuration, speed);
      const audioTrack = reel.audioId ? await db.collection("kirariAudio").doc(reel.audioId).get() : null;
      const audioData = audioTrack && audioTrack.exists ? audioTrack.data() : null;
      if (reel.audioId && (!audioData || audioData.status !== "approved" ||
          audioData.allowReuse !== true || !audioData.audioPath)) {
        throw new Error("Selected Kirari audio is no longer approved for reuse.");
      }
      const audioSource = reel.audioId ? path.join(dir, "selected-audio") : null;
      if (audioSource) await bucket.file(audioData.audioPath).download({ destination: audioSource });
      const originalAudioId = reel.allowOriginalAudioReuse && metadata.hasAudio
        ? "original_" + reelId : null;
      let originalAudioData = null;
      let generatedAudioPath = null;
      if (originalAudioId) {
        const originalAudioFile = path.join(dir, "original-audio.mp3");
        await run(ffmpeg, [
          "-ss", String(trimStart), "-i", source, "-t", String(clipDuration),
          "-map", "0:a:0", "-vn", "-af", "atempo=" + speed,
          "-c:a", "libmp3lame", "-b:a", "128k", "-y", originalAudioFile,
        ]);
        const originalAudioPath = `kirari-audio/${originalAudioId}/audio.mp3`;
        generatedAudioPath = originalAudioPath;
        await bucket.upload(originalAudioFile, {
          destination: originalAudioPath, resumable: false,
          metadata: {
            contentType: "audio/mpeg",
            metadata: {
              ownerUid: uid, sourceReelId: reelId,
              firebaseStorageDownloadTokens: randomUUID(),
            },
          },
        });
        const userSnap = await db.collection("users").doc(uid).get();
        const userData = userSnap.exists ? userSnap.data() || {} : {};
        const creatorName = String(userData.username || userData.displayName || "Pubget creator").slice(0, 120);
        originalAudioData = {
          title: creatorName + "'s original audio",
          artist: creatorName,
          license: "Uploader-authorized reuse; pending rights review",
          attribution: "Original audio from @" + creatorName + "'s Kirari Reel",
          creatorId: uid,
          sourceReelId: reelId,
          audioPath: originalAudioPath,
          allowReuse: false,
          status: "pending",
          usageCount: 1,
          publishedAt: new Date(),
          updatedAt: new Date(),
        };
        await db.collection("kirariAudio").doc(originalAudioId).set(originalAudioData, { merge: true });
      }
      const variants = {};
      for (const [height, bitrate] of [[360, "650k"], [540, "1200k"], [720, "2500k"]]) {
        const output = path.join(dir, String(height) + ".mp4");
        const width = Math.floor((height * 9 / 16) / 2) * 2;
        const args = ["-ss", String(trimStart), "-i", source];
        if (audioSource) args.push("-stream_loop", "-1", "-i", audioSource);
        args.push("-t", String(outputDuration), "-map", "0:v:0");
        if (audioSource && metadata.hasAudio) {
          args.push("-filter_complex",
            "[0:a]volume=" + Math.max(0, Math.min(1, Number(settings.originalAudioVolume ?? 1.0))) + ",atempo=" + speed + "[sourceaudio];" +
            "[1:a]volume=" + Math.max(0, Math.min(1, Number(settings.addedAudioVolume ?? 0.85))) + ",atempo=" + speed + "[trackaudio];" +
            "[sourceaudio][trackaudio]amix=inputs=2:duration=first:dropout_transition=2[aout]",
            "-map", "[aout]");
        } else if (audioSource) {
          args.push("-map", "1:a:0", "-af", "volume=" + Math.max(0, Math.min(1, Number(settings.addedAudioVolume ?? 0.85))) + ",atempo=" + speed);
        } else if (metadata.hasAudio) {
          args.push("-map", "0:a:0", "-af", "volume=" + Math.max(0, Math.min(1, Number(settings.originalAudioVolume ?? 1.0))) + ",atempo=" + speed);
        }
        args.push("-vf", editorVideoFilter(width, height, { ...settings, speed }));
        args.push("-c:v", "libx264", "-preset", "veryfast", "-b:v", bitrate,
          "-maxrate", bitrate, "-bufsize", bitrate, "-c:a", "aac", "-b:a", "128k",
          "-movflags", "+faststart", "-shortest", "-y", output);
        await run(ffmpeg, args);
        const destination = `kirari-processed/${uid}/${reelId}/${height}.mp4`;
        await bucket.upload(output, {
          destination, resumable: false,
          metadata: {
            contentType: "video/mp4",
            metadata: { ownerUid: uid, reelId, renditionHeight: String(height), firebaseStorageDownloadTokens: randomUUID() },
          },
        });
        const [meta] = await bucket.file(destination).getMetadata();
        variants[String(height)] = {
          path: destination,
          sizeBytes: Number(meta.size || 0),
          contentType: "video/mp4",
        };
      }
      const cover = path.join(dir, "cover.jpg");
      const coverTime = Math.max(trimStart, Math.min(Number(settings.coverTimeSeconds) || trimStart, trimEnd - 0.1));
      const customCoverPath = `kirari/${uid}/${reelId}/cover-source.jpg`;
      const [hasCustomCover] = await bucket.file(customCoverPath).exists();
      if (hasCustomCover) {
        await bucket.file(customCoverPath).download({ destination: path.join(dir, "cover-source.jpg") });
        await run(ffmpeg, [
          "-i", path.join(dir, "cover-source.jpg"), "-frames:v", "1",
          "-vf", "scale=404:720:force_original_aspect_ratio=increase,crop=404:720",
          "-q:v", "3", "-y", cover,
        ]);
      } else {
        await run(ffmpeg, [
          "-ss", String(coverTime), "-i", source, "-frames:v", "1",
          "-vf", editorVideoFilter(404, 720, { ...settings, speed: 1 }),
          "-q:v", "3", "-y", cover,
        ]);
      }
      const coverPath = `kirari-processed/${uid}/${reelId}/cover.jpg`;
      await bucket.upload(cover, {
        destination: coverPath, resumable: false,
        metadata: {
          contentType: "image/jpeg",
          metadata: { ownerUid: uid, reelId, generatedBy: "kirari-pipeline-v1", firebaseStorageDownloadTokens: randomUUID() },
        },
      });
      if (hasCustomCover) {
        await bucket.file(customCoverPath).delete({ ignoreNotFound: true }).catch(() => {});
      }
      const published = await publishWithLease({
        status: "published",
        mediaBackend: "r2",
        moderationStatus: decision.flagged ? "review_pending" : "approved",
        rankingScore: 20,
        velocityScore: 0,
        velocityUpdatedAt: new Date(),
        renditions: variants,
        coverPath,
        editSettings: { ...settings, trimStartSeconds: trimStart, trimEndSeconds: trimEnd, speed, coverTimeSeconds: coverTime },
        audioId: reel.audioId || originalAudioId || null,
        originalAudioId,
        audioAttribution: buildAudioAttribution(
          reel.audioId || originalAudioId,
          reel.audioId ? audioData : originalAudioData,
        ),
        audioUsageCounted: Boolean(reel.audioId || originalAudioId),
        publishedAt: new Date(),
        processedAt: new Date(),
        failureReason: null,
        processingLeaseId: null,
        processingLeaseUntil: new Date(0),
      }, audioTrack);
      if (!published) {
        const orphaned = [
          ...Object.values(variants).map((item) => item.path),
          `kirari-processed/${uid}/${reelId}/cover.jpg`,
          generatedAudioPath,
        ].filter(Boolean);
        await Promise.all(orphaned.map((key) =>
          bucket.file(key).delete({ ignoreNotFound: true }).catch(() => {}),
        ));
      }
      await releaseUploadLock();
      return null;
    } catch (error) {
      await withLease({
        status: "failed",
        failureReason: "processing-failed",
        processingErrorCode: "KIRARI_PROCESSING_FAILED",
        failedAt: new Date(),
        processingLeaseId: null,
        processingLeaseUntil: new Date(0),
      }).catch(() => {});
      await releaseUploadLock().catch(() => {});
      console.error("Kirari processing failed", {
        reelId, error: error && error.message ? error.message : String(error),
      });
      throw error;
    } finally {
      await fsp.rm(dir, { recursive: true, force: true });
    }
  };
}

module.exports = { createKirariPipeline, probeVideo, renditionArgs, editorVideoFilter, outputDurationSeconds, isPortraitVideo, buildAudioAttribution };
