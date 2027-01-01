import { authenticateKirariService } from "./kirariServiceAuth.cjs";
import { getGoogleAccessToken, verifyFirebaseIdToken } from "./firebaseAuth";
import { handleIdentityRequest } from "./identity";
import { handleStorageMigrationRequest, isVerifiedMigratedObject } from "./storageMigration";
import { createAchievementCoinRewardEffectHandler } from "./achievementCoinReward";
import { createFirestoreAchievementOutboxStore, runAchievementOutboxBatch } from "./achievementOutboxStore";
import {
  createAchievementFcmPushDelivery,
  createAchievementNotificationDelivery,
} from "./achievementNotifications";
import { handleGroupsRequest } from "./groups";
import { handleCoreReadsRequest } from "./coreReads";
import {
  handleCallablesRequest,
  runGameSchedulers,
  runKirariTrendingRefresh,
} from "./callables";
import { runChatMediaCleanupBatch } from "./chatMediaCleanup";
import { cleanupExpiredMediaUploadSessions, handleMediaMultipart } from "./mediaMultipart";

export interface Env {
  MEDIA_BUCKET: R2Bucket;
  FIREBASE_PROJECT_ID: string;
  FIREBASE_STORAGE_BUCKET?: string;
  MEDIA_SIGNING_SECRET: string;
  KIRARI_R2_SERVICE_ACCOUNT_EMAIL: string;
  KIRARI_R2_SERVICE_AUDIENCE: string;
  FIRESTORE_SERVICE_ACCOUNT_EMAIL: string;
  FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: string;
}

const CORS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET, HEAD, POST, PUT, DELETE, OPTIONS",
  "access-control-allow-headers": "Authorization, Content-Type, Range, Content-Range, X-Kirari-Size, X-Goog-Content-Length-Range",
  "access-control-expose-headers": "Content-Length, Content-Type, ETag, Accept-Ranges, Content-Range, Range",
};

const LIMITS = {
  image: {
    max: 10 * 1024 * 1024,
    types: { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp", gif: "image/gif" },
  },
  reels: {
    max: 100 * 1024 * 1024,
    types: { mp4: "video/mp4", webm: "video/webm", mov: "video/quicktime" },
  },
  audio: {
    // Chat voice notes are capped at 60s/10MB by the processing contract.
    // Service-side audio pipelines do not use this client capability path.
    max: 10 * 1024 * 1024,
    types: { mp3: "audio/mpeg", aac: "audio/aac", ogg: "audio/ogg", m4a: "audio/mp4" },
  },
  documents: {
    // Keep chat documents deliberately narrow: PDF and plain text only.
    max: 25 * 1024 * 1024,
    types: { pdf: "application/pdf" },
  },
} as const;

function json(data: unknown, status = 200, extra: HeadersInit = {}): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", ...CORS, ...extra },
  });
}

async function authenticate(request: Request, projectId: string): Promise<string | null> {
  const token = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!token) return null;
  const result = await verifyFirebaseIdToken(token, projectId);
  return result?.uid ?? null;
}

async function hmac(env: Env, message: string): Promise<string> {
  const bytes = Uint8Array.from(
    env.MEDIA_SIGNING_SECRET.match(/.{2}/g) ?? [],
    (value) => Number.parseInt(value, 16),
  );
  if (bytes.length !== 32) throw new Error("MEDIA_SIGNING_SECRET must be 32-byte hex.");

  const key = await crypto.subtle.importKey(
    "raw",
    bytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const digest = new Uint8Array(
    await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message)),
  );
  return Array.from(digest, (value) => value.toString(16).padStart(2, "0")).join("");
}

function validUpload(
  kind: keyof typeof LIMITS,
  contentType: string,
  extension: string,
  size: number,
): boolean {
  const rule = LIMITS[kind];
  return Number.isSafeInteger(size) &&
    size > 0 &&
    size <= rule.max &&
    rule.types[extension as keyof typeof rule.types] === contentType;
}

function asciiAt(bytes: Uint8Array, offset: number, length: number): string {
  return String.fromCharCode(...bytes.slice(offset, offset + length));
}

function startsWithBytes(bytes: Uint8Array, signature: number[]): boolean {
  return signature.every((value, index) => bytes[index] === value);
}

/// Verify the first bytes independently of the client-provided MIME type and
/// extension. This is a server-side gate: the Flutter preflight is not trusted.
export function validFileSignature(
  kind: keyof typeof LIMITS,
  contentType: string,
  bytes: Uint8Array,
): boolean {
  if (kind === "image") {
    if (contentType === "image/jpeg") {
      return bytes.length >= 3 && startsWithBytes(bytes, [0xff, 0xd8, 0xff]);
    }
    if (contentType === "image/png") {
      return bytes.length >= 8 &&
        startsWithBytes(bytes, [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
    }
    if (contentType === "image/gif") {
      if (bytes.length < 6) return false;
      const header = asciiAt(bytes, 0, 6);
      return header === "GIF87a" || header === "GIF89a";
    }
    if (contentType === "image/webp") {
      return bytes.length >= 12 &&
        asciiAt(bytes, 0, 4) === "RIFF" &&
        asciiAt(bytes, 8, 4) === "WEBP";
    }
    return false;
  }

  if (kind === "documents") {
    if (contentType === "application/pdf") {
      return bytes.length >= 5 && asciiAt(bytes, 0, 5) === "%PDF-";
    }
    return false;
  }

  if (kind === "reels") {
    if (contentType === "video/webm") {
      return bytes.length >= 4 && startsWithBytes(bytes, [0x1a, 0x45, 0xdf, 0xa3]);
    }
    if (bytes.length < 12 || asciiAt(bytes, 4, 4) !== "ftyp") return false;
    if (contentType === "video/quicktime") return asciiAt(bytes, 8, 2) === "qt";
    return contentType === "video/mp4";
  }

  if (contentType === "audio/mpeg") {
    const hasId3Header = bytes.length >= 10 && asciiAt(bytes, 0, 3) === "ID3";
    const hasMpegFrameSync =
      bytes.length >= 2 && bytes[0] === 0xff && (bytes[1] & 0xe0) === 0xe0;
    return hasId3Header || hasMpegFrameSync;
  }
  if (contentType === "audio/aac") {
    return bytes.length >= 2 && bytes[0] === 0xff && (bytes[1] & 0xf6) === 0xf0;
  }
  if (contentType === "audio/ogg") {
    return bytes.length >= 4 && asciiAt(bytes, 0, 4) === "OggS";
  }
  if (contentType === "audio/mp4") {
    return bytes.length >= 12 && asciiAt(bytes, 4, 4) === "ftyp";
  }
  return false;
}

/// Reads only the first 16 bytes and reconstructs the original stream, so
/// large video uploads are not buffered into Worker memory for inspection.
async function inspectAndRestoreBody(body: ReadableStream<Uint8Array>): Promise<{
  prefix: Uint8Array;
  stream: ReadableStream<Uint8Array>;
}> {
  const reader = body.getReader();
  const buffered: Uint8Array[] = [];
  let bufferedLength = 0;
  while (bufferedLength < 16) {
    const next = await reader.read();
    if (next.done) break;
    buffered.push(next.value);
    bufferedLength += next.value.length;
  }
  const prefix = new Uint8Array(Math.min(16, bufferedLength));
  let copied = 0;
  for (const chunk of buffered) {
    const count = Math.min(chunk.length, prefix.length - copied);
    if (count <= 0) break;
    prefix.set(chunk.subarray(0, count), copied);
    copied += count;
  }
  const stream = new ReadableStream<Uint8Array>({
    start(controller) {
      for (const chunk of buffered) controller.enqueue(chunk);
    },
    async pull(controller) {
      const next = await reader.read();
      if (next.done) controller.close();
      else controller.enqueue(next.value);
    },
    cancel(reason) {
      return reader.cancel(reason);
    },
  });
  return { prefix, stream };
}

export function isSafeMediaKey(key: string): boolean {
  const parts = key.split("/");
  const imageExtension = /^(jpg|jpeg|png|webp|gif)$/;
  const videoExtension = /^(mp4|webm|mov)$/;
  const audioExtension = /^(mp3|aac|ogg|m4a)$/;
  const documentExtension = /^(pdf)$/;
  const safeFileName = (name: string, allowed: RegExp): boolean => {
    const match = /^([A-Za-z0-9_-]{1,80})\.([a-z0-9]{2,5})$/.exec(name);
    return match != null && allowed.test(match[2]);
  };

  if (parts.length === 3) {
    const [folder, uid, name] = parts;
    if (!/^[A-Za-z0-9_-]{1,128}$/.test(uid)) return false;
    if (folder === "images") return safeFileName(name, imageExtension);
    if (folder === "reels") return safeFileName(name, videoExtension);
    if (folder === "audio") return safeFileName(name, audioExtension);
    if (folder === "documents") return safeFileName(name, documentExtension);
    return false;
  }

  if (parts.length !== 4) return false;
  const [scope, scopeId, uid, name] = parts;
  return ["groups", "privateChats"].includes(scope) &&
    /^[A-Za-z0-9_:-]{1,320}$/.test(scopeId) &&
    /^[A-Za-z0-9_-]{1,128}$/.test(uid) &&
    safeFileName(name, /^(jpg|jpeg|png|webp|gif|mp4|webm|mov|mp3|aac|ogg|m4a|pdf)$/);
}

/**
 * Fan Works media keys: `fan_works/{uid}/{workId}/{nonce}_{mediaId}.{ext}`.
 * The uid/workId/mediaId/nonce segments are the ones `buildMediaPath` in
 * `functions/src/fanWorksStorage.js` has always minted, so existing documents
 * keep their exact path shape when the backend flips to R2.
 */
export function isFanWorksKey(key: string): boolean {
  const parts = key.split("/");
  if (parts.length !== 4 || parts[0] !== "fan_works") return false;
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(parts[1])) return false;
  if (!/^[A-Za-z0-9_-]{1,128}$/.test(parts[2])) return false;
  return /^[A-Za-z0-9]{1,128}_[A-Za-z0-9_-]{1,128}\.(?:jpg|jpeg|png|webp|gif|pdf)$/.test(parts[3]);
}

/**
 * Private state for an in-flight Fan Works resumable PDF upload.
 *
 * R2's multipart `complete()` needs every part's ETag. The Flutter client
 * speaks the plain GCS Content-Range protocol and receives only a `Range`
 * header, so the Worker has to remember the ETags itself. They live in a
 * separate object outside the `fan_works/` namespace, which none of the
 * public object routes can serve.
 */
export function fanWorksSessionStateKey(uploadId: string): string {
  return `_fanworks-sessions/${encodeURIComponent(uploadId)}.json`;
}

function createKey(
  kind: keyof typeof LIMITS,
  uid: string,
  extension: string,
  scopeType?: string,
  scopeId?: string,
): string {
  const filename = `${crypto.randomUUID()}.${extension}`;
  if (scopeType && scopeId) return `${scopeType}/${scopeId}/${uid}/${filename}`;
  const folder = kind === "image" ? "images" : kind;
  return `${folder}/${uid}/${filename}`;
}

/// Uses the caller's Firebase ID token against Firestore's REST API, so the
/// exact same Firestore Security Rules that protect chat metadata also gate
/// access to the corresponding R2 objects. No Admin credential is stored here.
async function authorizePublishedOwnerAsset(
  request: Request,
  projectId: string,
  ownerUid: string,
  key: string,
): Promise<boolean> {
  const token = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!token) return false;
  const base = `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents`;
  try {
    const profile = await fetch(`${base}/public_profiles/${encodeURIComponent(ownerUid)}`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (profile.ok) {
      const document = await profile.json() as { fields?: Record<string, { stringValue?: string }> };
      if (Object.values(document.fields ?? {}).some((value) => value.stringValue === key)) return true;
    }

    // Event options are nested in configuration arrays, so the callable
    // maintains a compact mediaKeys index. Only published/non-deleted events
    // make these owner-scoped option images visible to other participants.
    const eventRefs = await fetch(`${base}:runQuery`, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        structuredQuery: {
          from: [{ collectionId: "events" }],
          where: {
            compositeFilter: {
              op: "AND",
              filters: [
                {
                  fieldFilter: {
                    field: { fieldPath: "mediaKeys" },
                    op: "ARRAY_CONTAINS",
                    value: { stringValue: key },
                  },
                },
                {
                  fieldFilter: {
                    field: { fieldPath: "scope" },
                    op: "EQUAL",
                    value: { stringValue: "global" },
                  },
                },
                {
                  fieldFilter: {
                    field: { fieldPath: "status" },
                    op: "IN",
                    value: {
                      arrayValue: {
                        values: ["ACTIVE", "active", "ENDED", "ended"]
                          .map((value) => ({ stringValue: value })),
                      },
                    },
                  },
                },
              ],
            },
          },
          limit: 5,
        },
      }),
    });
    if (eventRefs.ok) {
      const rows = await eventRefs.json() as Array<{
        document?: { fields?: Record<string, { stringValue?: string }> };
      }>;
      if (rows.some((row) => {
        const status = row.document?.fields?.status?.stringValue?.toLowerCase();
        return status != null && !["draft", "deleted", "archived"].includes(status);
      })) return true;
    }

    // Group and event documents expose only their published image references.
    // Firestore rules still decide whether the caller may query each collection.
    for (const [collection, fields] of [
      ["groups", ["imageUrl", "coverUrl", "chatBackgroundUrl"]],
      ["events", ["imageUrl", "coverUrl", "bannerUrl", "thumbnailUrl"]],
    ] as const) {
      for (const field of fields) {
        const response = await fetch(`${base}:runQuery`, {
          method: "POST",
          headers: {
            Authorization: `Bearer ${token}`,
            "content-type": "application/json",
          },
          body: JSON.stringify({
            structuredQuery: {
              from: [{ collectionId: collection }],
              where: {
                fieldFilter: {
                  field: { fieldPath: field },
                  op: "EQUAL",
                  value: { stringValue: key },
                },
              },
              limit: 1,
            },
          }),
        });
        if (!response.ok) continue;
        const rows = await response.json() as Array<{ document?: unknown }>;
        if (rows.some((row) => row.document != null)) return true;
      }
    }
  } catch {
    return false;
  }
  return false;
}

type ChatMediaResolveState = "ready" | "deleting" | "missing" | "unavailable";

/**
 * Chat attachments are registered under the conversation's media subcollection.
 * Resolve by the immutable originalPath, never by guessing a media ID from the
 * uploader-controlled R2 filename. Service credentials are required because
 * chat media metadata is intentionally not client-readable.
 */
async function getChatMediaResolveState(
  env: Env,
  scopeType: string,
  scopeId: string,
  key: string,
): Promise<ChatMediaResolveState> {
  try {
    const token = await getGoogleAccessToken(
      env.FIRESTORE_SERVICE_ACCOUNT_EMAIL,
      env.FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY.replace(/\\n/g, "\n"),
      ["https://www.googleapis.com/auth/datastore"],
    );
    const parent = `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/${scopeType}/${encodeURIComponent(scopeId)}:runQuery`;
    const response = await fetch(parent, {
      method: "POST",
      headers: {
        Authorization: `Bearer ${token}`,
        "content-type": "application/json",
      },
      body: JSON.stringify({
        structuredQuery: {
          from: [{ collectionId: "media" }],
          // The original and both server-generated derivatives share one
          // media record. Requiring originalPath alone makes the very
          // thumbnail/medium paths written by the processor impossible to
          // resolve, even for an authorized member.
          where: {
            compositeFilter: {
              op: "OR",
              filters: ["originalPath", "thumbnailPath", "mediumPath"].map((fieldPath) => ({
                fieldFilter: {
                  field: { fieldPath },
                  op: "EQUAL",
                  value: { stringValue: key },
                },
              })),
            },
          },
          limit: 1,
        },
      }),
    });
    if (!response.ok) return "unavailable";
    const rows = await response.json() as Array<{
      document?: { fields?: Record<string, { stringValue?: string }> };
    }>;
    const document = rows.find((row) => row.document)?.document;
    if (!document) return "missing";
    const status = document.fields?.status?.stringValue;
    if (status === "ready") return "ready";
    if (status === "deleting") return "deleting";
    return "unavailable";
  } catch {
    return "unavailable";
  }
}

async function authorizeConversation(
  request: Request,
  projectId: string,
  scopeType: string,
  scopeId: string,
  uid: string,
): Promise<boolean> {
  if (!["groups", "privateChats"].includes(scopeType) ||
      !/^[A-Za-z0-9_:-]{1,320}$/.test(scopeId)) return false;
  const token = request.headers.get("authorization")?.match(/^Bearer\s+(.+)$/i)?.[1];
  if (!token) return false;
  const base = `https://firestore.googleapis.com/v1/projects/${projectId}/databases/(default)/documents`;
  try {
    // Match the Firestore rules and callable boundary: a valid Firebase ID
    // token does not make a currently restricted account eligible to upload
    // or resolve private conversation media.
    const accountResponse = await fetch(
      `${base}/users/${encodeURIComponent(uid)}`,
      { headers: { Authorization: `Bearer ${token}` } },
    );
    if (!accountResponse.ok) return false;
    const account = await accountResponse.json() as {
      fields?: Record<string, { stringValue?: string; timestampValue?: string }>;
    };
    const accountFields = account.fields ?? {};
    if (accountFields.moderationState?.stringValue === "restricted") {
      const expiry = accountFields.restrictedUntil?.timestampValue;
      const expiryMs = expiry ? Date.parse(expiry) : Number.NaN;
      if (!Number.isFinite(expiryMs) || expiryMs > Date.now()) return false;
    }

    if (scopeType === "groups") {
      const groupPath = `${base}/groups/${encodeURIComponent(scopeId)}`;
      const [group, member, ban] = await Promise.all([
        fetch(groupPath, {
          headers: { Authorization: `Bearer ${token}` },
        }),
        fetch(`${groupPath}/members/${encodeURIComponent(uid)}`, {
          headers: { Authorization: `Bearer ${token}` },
        }),
        fetch(`${groupPath}/bans/${encodeURIComponent(uid)}`, {
          headers: { Authorization: `Bearer ${token}` },
        }),
      ]);
      // Membership alone is insufficient if a stale member record remains
      // after a ban. Fail closed when the ban lookup itself is not readable.
      if (!group.ok || !member.ok || ban.ok || ban.status !== 404) return false;
      const data = await group.json() as { fields?: Record<string, { booleanValue?: boolean }> };
      return data.fields?.deletionPending?.booleanValue !== true;
    }
    const chat = await fetch(`${base}/privateChats/${encodeURIComponent(scopeId)}`, {
      headers: { Authorization: `Bearer ${token}` },
    });
    if (!chat.ok) return false;
    const document = await chat.json() as {
      fields?: Record<string, { stringValue?: string; arrayValue?: { values?: Array<{ stringValue?: string }> } }>;
    };
    const fields = document.fields ?? {};
    const participants = fields.participantIds?.arrayValue?.values?.map((v) => v.stringValue) ?? [];
    return participants.includes(uid) ||
      fields.userA?.stringValue === uid ||
      fields.userB?.stringValue === uid;
  } catch {
    return false;
  }
}

export function validEditsServiceKey(key: string): boolean {
  return /^(?:edits\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\.mp4|edits-processed\/[A-Za-z0-9_-]{1,128}\/(?![A-Za-z0-9_-]{1,128}_360\.mp4$)[A-Za-z0-9_-]{1,128}(?:_(?:720|480))?\.mp4|edits\/[A-Za-z0-9_-]{1,128}\/t_[A-Za-z0-9_-]{1,128}\.jpg)$/.test(key);
}

export function validAudioServiceKey(key: string): boolean {
  return /^(?:edits\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\.mp4|edits-processed\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}(?:_(?:720|480))?\.mp4|reelAudios\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\.m4a)$/.test(key);
}

export function validKirariServiceKey(key: string): boolean {
  return /^(?:kirari\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\/(?:source\.mp4|cover-source\.jpg)|kirari-processed\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\/(?:360|540|720)\.mp4|kirari-processed\/[A-Za-z0-9_-]{1,128}\/[A-Za-z0-9_-]{1,128}\/cover\.jpg|kirari-audio\/[A-Za-z0-9_-]{1,128}\/audio\.(?:mp3|m4a|aac|ogg))$/.test(key);
}

function isExpiredKirariMultipartError(error: unknown): boolean {
  const value = error as { name?: unknown; message?: unknown; code?: unknown };
  const detail = [value?.name, value?.message, value?.code, error]
    .map((part) => String(part ?? ""))
    .join(" ");
  return /NoSuchUpload|NoSuchKey|unknown.{0,20}multipart.{0,20}upload|upload.{0,30}(?:not found|expired|does not exist)|(?:not found|expired).{0,30}upload/i.test(detail);
}

export async function cleanupExpiredKirariMultipartSessions(
  env: Env,
  now = Date.now(),
): Promise<{ inspected: number; removed: number; aborted: number }> {
  const listed = await env.MEDIA_BUCKET.list({
    prefix: "_kirari-multipart-sessions/",
    limit: 1000,
  });
  let inspected = 0;
  let removed = 0;
  let aborted = 0;
  for (const item of listed.objects) {
    inspected++;
    const object = await env.MEDIA_BUCKET.get(item.key);
    if (!object) continue;
    let session: { uploadId?: string; key?: string; createdAt?: number };
    try { session = await object.json<{ uploadId?: string; key?: string; createdAt?: number }>(); }
    catch {
      await env.MEDIA_BUCKET.delete(item.key);
      removed++;
      continue;
    }
    if (typeof session.createdAt !== "number" || !Number.isFinite(session.createdAt) ||
        now - Number(session.createdAt) <= 7 * 24 * 60 * 60 * 1000) continue;
    if (session.uploadId && session.key) {
      try {
        await env.MEDIA_BUCKET.resumeMultipartUpload(session.key, session.uploadId).abort();
        aborted++;
      } catch {
        // R2 may already have expired the multipart handle.
      }
    }
    await env.MEDIA_BUCKET.delete(item.key);
    removed++;
  }
  return { inspected, removed, aborted };
}

function constantTimeEqual(left: string, right: string): boolean {
  if (!left || left.length !== right.length) return false;
  let difference = 0;
  for (let index = 0; index < left.length; index++) {
    difference |= left.charCodeAt(index) ^ right.charCodeAt(index);
  }
  return difference === 0;
}

export default {
  async scheduled(controller: { scheduledTime: number }, env: Env): Promise<void> {
    try {
      const mediaUploads = await cleanupExpiredMediaUploadSessions(env);
      console.log("Expired media upload sessions cleaned", mediaUploads);
    } catch (error) {
      console.error("Media upload session cleanup failed", error);
    }

    try {
      const kirariUploads = await cleanupExpiredKirariMultipartSessions(env);
      console.log("Expired Kirari multipart sessions cleaned", kirariUploads);
    } catch (error) {
      console.error("Kirari multipart session cleanup failed", error);
    }

    // Cloudflare already runs this Worker every minute. Refresh rolling
    // Trending buckets every 15 minutes without depending on Firebase
    // scheduled Functions or the Firebase billing plan.
    if (new Date(controller.scheduledTime).getUTCMinutes() % 15 === 0) {
      try {
        const trending = await runKirariTrendingRefresh(env);
        console.log("Kirari rolling Trending scores refreshed", trending);
      } catch (error) {
        console.error("Kirari rolling Trending refresh failed", error);
      }
    }

    const store = createFirestoreAchievementOutboxStore(env);
    const deliverCoins = createAchievementCoinRewardEffectHandler(env);
    const deliverNotification = createAchievementNotificationDelivery(env);
    const deliverPush = createAchievementFcmPushDelivery(env);
    const result = await runAchievementOutboxBatch({
      store,
      batchSize: 25,
      leaseMs: 120_000,
      deliver: async (effect) => {
        if (effect.kind === "coin_reward") return deliverCoins(effect);
        if (effect.kind === "in_app_notification") {
          await deliverNotification(effect);
          return;
        }
        if (effect.kind === "fcm_push") {
          await deliverPush(effect);
          return;
        }
        throw new Error("OUTBOX_EFFECT_KIND_UNSUPPORTED");
      },
    });
    console.log("Achievement outbox batch completed", result);

    // Chat attachment deletion is durable: message tombstoning writes a
    // Firestore cleanup job, and this minute-level pass retries R2 + metadata
    // deletion until the job can be removed.
    try {
      const chatMedia = await runChatMediaCleanupBatch(env);
      console.log("Chat media cleanup batch completed", chatMedia);
    } catch (error) {
      console.error("Chat media cleanup batch failed", error);
    }

    // Game/Mafia timers used to live on Firebase scheduled functions, which
    // cannot deploy on the billing-free project. Run them here so expired
    // lobbies, game deadlines and Mafia phases keep advancing (§12.1/§13.4).
    try {
      const games = await runGameSchedulers(env);
      console.log("Game schedulers completed", games);
    } catch (error) {
      console.error("Game schedulers failed", error);
    }
  },

  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS });
    }

    const url = new URL(request.url);

    if (url.pathname.startsWith("/media/multipart")) {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);
      try {
        const response = await handleMediaMultipart(
          request,
          env,
          uid,
          (scopeType, scopeId) => authorizeConversation(
            request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid,
          ),
        );
        if (response) return response;
      } catch (error) {
        console.error("Media multipart request failed", error);
        return json({ error: "Media upload operation failed." }, 503);
      }
    }

    try {
      const migrationResponse = await handleStorageMigrationRequest(request, env);
      if (migrationResponse) return migrationResponse;
    } catch (error) {
      console.error("Storage migration request failed", error);
      return json({ error: "Storage migration request failed." }, 503);
    }

    if (url.pathname.startsWith("/identity/")) {
      try {
        const identityResponse = await handleIdentityRequest(request, env);
        if (identityResponse) return identityResponse;
      } catch (error) {
        if (error instanceof Error && error.message === "TRANSACTION_CONFLICT") {
          return json({ error: "Username reservation changed concurrently. Please retry." }, 409);
        }
        return json({ error: "Identity operation failed." }, 503);
      }
    }

    // Read-only core callables moved off Firebase Functions because that
    // project cannot be billed. The Worker reuses the exact domain modules.
    if (url.pathname.startsWith("/core/")) {
      try {
        const coreResponse = await handleCoreReadsRequest(request, env);
        if (coreResponse) return coreResponse;
      } catch {
        return json({ error: "Core read failed." }, 503);
      }
    }

    // Group chat, private chat and social writes moved off Firebase Functions
    // because the project cannot be billed. Domain logic is reused verbatim.
    if (url.pathname.startsWith("/callables/")) {
      try {
        const callableResponse = await handleCallablesRequest(request, env);
        if (callableResponse) return callableResponse;
      } catch {
        return json({ error: "Callable request failed." }, 503);
      }
    }

    // Privileged group creation moved off the Firebase callable so a cold or
    // misconfigured callable can no longer surface as a false offline error.
    if (url.pathname.startsWith("/groups/")) {
      try {
        const groupsResponse = await handleGroupsRequest(request, env);
        if (groupsResponse) return groupsResponse;
      } catch {
        return json({ error: "Group operation failed." }, 503);
      }
    }

    // Resolve a published Kirari object to a short-lived signed playback URL.
    // Public, published media is available to guests; the Worker uses its own
    // least-scope Firestore identity for that check and never exposes it.
    if (url.pathname === "/kirari/resolve" && request.method === "GET") {
      const callerToken = request.headers.get("authorization") ?? "";
      if (callerToken) {
        const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
        if (!uid) return json({ error: "Authentication required." }, 401);
      }
      const key = url.searchParams.get("key") ?? "";
      if (!validKirariServiceKey(key)) {
        return json({ error: "Invalid playback key." }, 400);
      }
      const token = callerToken || `Bearer ${await getGoogleAccessToken(
        env.FIRESTORE_SERVICE_ACCOUNT_EMAIL,
        env.FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY.replace(/\\n/g, "\n"),
        ["https://www.googleapis.com/auth/datastore"],
      )}`;
      const parts = key.split("/");
      let permitted = false;
      if (parts[0] === "kirari-processed" && parts.length === 4) {
        const [, ownerUid, reelId, filename] = parts;
        const response = await fetch(
          `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/kirari/${encodeURIComponent(reelId)}`,
          { headers: { Authorization: token } },
        );
        if (response.ok) {
          const document = await response.json() as {
            fields?: Record<string, any>;
          };
          const fields = document.fields ?? {};
          const renditionFields = fields.renditions?.mapValue?.fields ?? {};
          const paths = Object.values(renditionFields).map((item: any) =>
            item?.mapValue?.fields?.path?.stringValue);
          permitted = fields.creatorId?.stringValue === ownerUid &&
            fields.status?.stringValue === "published" &&
            fields.moderationStatus?.stringValue === "approved" &&
            (fields.coverPath?.stringValue === key || paths.includes(key));
        }
      } else if (parts[0] === "kirari" && parts.length === 4 &&
          (parts[3] === "source.mp4" || parts[3] === "cover-source.jpg")) {
        const ownerUid = parts[1];
        const reelId = parts[2];
        const response = await fetch(
          `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/kirari/${encodeURIComponent(reelId)}`,
          { headers: { Authorization: token } },
        );
        if (response.ok) {
          const document = await response.json() as { fields?: Record<string, any> };
          const fields = document.fields ?? {};
          const renditionFields = fields.renditions?.mapValue?.fields ?? {};
          const paths = Object.values(renditionFields).map((item: any) =>
            item?.mapValue?.fields?.path?.stringValue);
          permitted = fields.creatorId?.stringValue === ownerUid &&
            fields.status?.stringValue === "published" &&
            fields.moderationStatus?.stringValue === "approved" &&
            (parts[3] === "source.mp4"
              ? paths.includes(key)
              : fields.coverPath?.stringValue === key);
        }
      } else if (parts[0] === "kirari-audio" && parts.length === 3) {
        const audioId = parts[1];
        const response = await fetch(
          `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/kirariAudio/${encodeURIComponent(audioId)}`,
          { headers: { Authorization: token } },
        );
        if (response.ok) {
          const document = await response.json() as { fields?: Record<string, any> };
          const fields = document.fields ?? {};
          permitted = fields.status?.stringValue === "approved" &&
            fields.allowReuse?.booleanValue === true &&
            fields.audioPath?.stringValue === key;
        }
      }
      if (!permitted) return json({ error: "This Kirari media is not available." }, 403);
      const expires = Math.floor(Date.now() / 1000) + 300;
      const signature = await hmac(env, `${key}\n${expires}`);
      return json({ url: `${url.origin}/kirari/asset?key=${encodeURIComponent(key)}&expires=${expires}&signature=${signature}`, expires });
    }

    // Signed media URLs are deliberately short-lived and support byte ranges
    // so video playback can seek without exposing the R2 bucket.
    if (url.pathname === "/kirari/asset" && ["GET", "HEAD"].includes(request.method)) {
      const key = url.searchParams.get("key") ?? "";
      const expires = Number(url.searchParams.get("expires"));
      const supplied = url.searchParams.get("signature") ?? "";
      const now = Math.floor(Date.now() / 1000);
      if (!validKirariServiceKey(key) ||
          !Number.isSafeInteger(expires) || expires < now || expires > now + 360 ||
          !constantTimeEqual(supplied, await hmac(env, `${key}\n${expires}`))) {
        return json({ error: "Playback link expired or invalid." }, 403);
      }
      const head = await env.MEDIA_BUCKET.head(key);
      if (!head) return json({ error: "Not found." }, 404);
      const rangeHeader = request.headers.get("range");
      if (request.method === "HEAD") {
        return new Response(null, { headers: {
          ...CORS,
          "content-type": head.httpMetadata?.contentType ?? "application/octet-stream",
          "content-length": String(head.size),
          "accept-ranges": "bytes",
          "cache-control": "private, max-age=60",
        } });
      }
      if (rangeHeader) {
        const match = /^bytes=(\d+)-(\d*)$/.exec(rangeHeader);
        if (!match) return new Response(null, { status: 416, headers: { "content-range": `bytes */${head.size}` } });
        const start = Number(match[1]);
        const end = match[2] ? Math.min(Number(match[2]), head.size - 1) : head.size - 1;
        if (start >= head.size || end < start) {
          return new Response(null, { status: 416, headers: { "content-range": `bytes */${head.size}` } });
        }
        const object = await env.MEDIA_BUCKET.get(key, { range: { offset: start, length: end - start + 1 } });
        if (!object) return json({ error: "Not found." }, 404);
        return new Response(object.body, { status: 206, headers: {
          ...CORS,
          "content-type": object.httpMetadata?.contentType ?? "application/octet-stream",
          "content-length": String(end - start + 1),
          "content-range": `bytes ${start}-${end}/${head.size}`,
          "accept-ranges": "bytes",
          "cache-control": "private, max-age=60",
        } });
      }
      const object = await env.MEDIA_BUCKET.get(key);
      if (!object) return json({ error: "Not found." }, 404);
      return new Response(object.body, { headers: {
        ...CORS,
        "content-type": object.httpMetadata?.contentType ?? "application/octet-stream",
        "content-length": String(object.size),
        "accept-ranges": "bytes",
        "cache-control": "private, max-age=60",
      } });
    }

    // Multipart upload keeps each Worker request small while supporting the
    // full 500 MB Kirari source limit. The object key is always read from the
    // owner's Firestore reel document; clients never choose it.
    if (url.pathname.startsWith("/kirari/multipart/")) {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);
      const token = request.headers.get("authorization") ?? "";
      const routeParts = url.pathname.split("/").filter(Boolean);
      const reelId = routeParts[2] ?? "";
      if (!/^[A-Za-z0-9_-]{1,128}$/.test(reelId)) return json({ error: "Invalid reel id." }, 400);
      const documentUrl = `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/kirari/${encodeURIComponent(reelId)}`;
      const reelResponse = await fetch(documentUrl, { headers: { Authorization: token } });
      if (!reelResponse.ok) return json({ error: "Kirari upload not found or not permitted." }, 403);
      const reelDocument = await reelResponse.json() as { fields?: Record<string, { stringValue?: string }> };
      const fields = reelDocument.fields ?? {};
      const key = fields.originalStoragePath?.stringValue ?? fields.storagePath?.stringValue ?? "";
      if (fields.creatorId?.stringValue !== uid || fields.status?.stringValue !== "uploading" ||
          key !== `kirari/${uid}/${reelId}/source.mp4` || !validKirariServiceKey(key)) {
        return json({ error: "This Kirari upload is not available." }, 403);
      }

      // Lets the client skip a completed upload after an app restart without
      // trusting a local "finished" flag or re-sending the whole source.
      if (routeParts.length === 3 && request.method === "HEAD") {
        const object = await env.MEDIA_BUCKET.head(key);
        if (!object) return json({ error: "Kirari source not found." }, 404);
        return new Response(null, { headers: {
          ...CORS,
          "content-length": String(object.size),
          "content-type": object.httpMetadata?.contentType ?? "video/mp4",
        } });
      }

      // Custom covers are written by the same authenticated client before
      // finalization; the FFmpeg pipeline consumes this exact object key.
      if (routeParts.length === 4 && routeParts[3] === "cover" && request.method === "PUT") {
        const size = Number(request.headers.get("content-length"));
        const contentType = request.headers.get("content-type");
        if (!request.body || !Number.isSafeInteger(size) || size <= 0 ||
            size > 5 * 1024 * 1024 || contentType !== "image/jpeg") {
          return json({ error: "Invalid Kirari cover upload." }, 400);
        }
        const inspected = await inspectAndRestoreBody(request.body);
        if (!validFileSignature("image", "image/jpeg", inspected.prefix)) {
          return json({ error: "The cover file is not a valid JPEG." }, 415);
        }
        const coverKey = `kirari/${uid}/${reelId}/cover-source.jpg`;
        await env.MEDIA_BUCKET.put(coverKey, inspected.stream, {
          httpMetadata: { contentType: "image/jpeg", cacheControl: "private, no-store" },
          customMetadata: { uploadedBy: uid, reelId, mediaKind: "kirari-cover" },
        });
        return json({ key: coverKey }, 201);
      }

      if (routeParts.length === 3 && request.method === "POST") {
        const size = Number(request.headers.get("x-kirari-size"));
        if (!Number.isSafeInteger(size) || size <= 0 || size > 500 * 1024 * 1024 ||
            request.headers.get("content-type") !== "application/json") {
          return json({ error: "Invalid Kirari source size." }, 400);
        }
        // The stable per-reel session record makes a retry of session creation
        // idempotent even when the first response was lost after R2 created it.
        const sessionKey = `_kirari-multipart-sessions/${uid}/${reelId}.json`;
        const restart = url.searchParams.get("restart") === "1";
        const stored = await env.MEDIA_BUCKET.get(sessionKey);
        if (stored) {
          try {
            const previous = await stored.json() as {
              uploadId?: string; declaredSizeBytes?: number; createdAt?: number;
            };
            const fresh = Number(previous.createdAt) > Date.now() - 7 * 24 * 60 * 60 * 1000;
            if (!restart && fresh && previous.uploadId &&
                Number(previous.declaredSizeBytes) === size) {
              return json({ uploadId: previous.uploadId, key, resumed: true }, 201);
            }
            if (previous.uploadId) {
              try { await env.MEDIA_BUCKET.resumeMultipartUpload(key, previous.uploadId).abort(); }
              catch { /* R2 may already have expired the multipart handle. */ }
            }
          } catch { /* Corrupt/expired session state is replaced below. */ }
          await env.MEDIA_BUCKET.delete(sessionKey);
        }
        const upload = await env.MEDIA_BUCKET.createMultipartUpload(key, {
          httpMetadata: { contentType: "video/mp4", cacheControl: "private, no-store" },
          customMetadata: { uploadedBy: uid, reelId, mediaKind: "kirari-source", declaredSizeBytes: String(size) },
        });
        try {
          await env.MEDIA_BUCKET.put(sessionKey, JSON.stringify({
            uploadId: upload.uploadId, key, declaredSizeBytes: size, createdAt: Date.now(),
          }), { httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" } });
        } catch (error) {
          try { await upload.abort(); }
          catch { /* R2 will expire the orphaned handle if abort is unavailable. */ }
          throw error;
        }
        return json({ uploadId: upload.uploadId, key }, 201);
      }

      if (routeParts.length === 5 && request.method === "PUT") {
        const uploadId = routeParts[3];
        const partNumber = Number(routeParts[4]);
        const contentLength = Number(request.headers.get("content-length"));
        if (!uploadId || !Number.isInteger(partNumber) || partNumber < 1 || partNumber > 10000 ||
            !request.body || !Number.isSafeInteger(contentLength) ||
            contentLength <= 0 || contentLength > 16 * 1024 * 1024) {
          return json({ error: "Invalid multipart chunk." }, 400);
        }
        try {
          const upload = env.MEDIA_BUCKET.resumeMultipartUpload(key, uploadId);
          let partBody = request.body;
          if (partNumber === 1) {
            const inspected = await inspectAndRestoreBody(partBody);
            if (!validFileSignature("reels", "video/mp4", inspected.prefix)) {
              return json({ error: "The source file is not a valid MP4." }, 415);
            }
            partBody = inspected.stream;
          }
          const part = await upload.uploadPart(partNumber, partBody);
          return json({ partNumber, etag: part.etag }, 201);
        } catch (error) {
          if (isExpiredKirariMultipartError(error)) {
            return json({ error: "Kirari multipart session expired." }, 410);
          }
          throw error;
        }
      }

      if (routeParts.length === 5 && routeParts[4] === "complete" && request.method === "POST") {
        const uploadId = routeParts[3];
        let payload: { parts?: Array<{ partNumber?: number; etag?: string }> };
        try { payload = await request.json() as { parts?: Array<{ partNumber?: number; etag?: string }> }; }
        catch { return json({ error: "Invalid multipart completion request." }, 400); }
        const parts = payload.parts ?? [];
        if (!uploadId || parts.length < 1 || parts.length > 10000 ||
            parts.some((part) => !Number.isInteger(part.partNumber) || !part.etag ||
              typeof part.etag !== "string")) {
          return json({ error: "Invalid multipart completion parts." }, 400);
        }
        let object: { size: number; customMetadata?: Record<string, string> };
        try {
          const upload = env.MEDIA_BUCKET.resumeMultipartUpload(key, uploadId);
          object = await upload.complete(parts as Array<{ partNumber: number; etag: string }>);
        } catch (error) {
          if (isExpiredKirariMultipartError(error)) {
            return json({ error: "Kirari multipart session expired." }, 410);
          }
          throw error;
        }
        await env.MEDIA_BUCKET.delete(`_kirari-multipart-sessions/${uid}/${reelId}.json`);
        const declaredSize = Number(object.customMetadata?.declaredSizeBytes);
        if (!Number.isSafeInteger(object.size) || object.size <= 0 ||
            object.size > 500 * 1024 * 1024 || object.size !== declaredSize) {
          await env.MEDIA_BUCKET.delete(key);
          return json({ error: "Completed Kirari upload size does not match its declaration." }, 400);
        }
        return json({ key, sizeBytes: object.size }, 201);
      }

      if (routeParts.length === 5 && routeParts[4] === "abort" && request.method === "DELETE") {
        try {
          const upload = env.MEDIA_BUCKET.resumeMultipartUpload(key, routeParts[3]);
          await upload.abort();
        } catch (error) {
          if (!isExpiredKirariMultipartError(error)) throw error;
        }
        await env.MEDIA_BUCKET.delete(`_kirari-multipart-sessions/${uid}/${reelId}.json`);
        return new Response(null, { status: 204, headers: CORS });
      }
      return json({ error: "Unsupported Kirari multipart operation." }, 405);
    }

    // Private R2 bridge for the Edits/Reels FFmpeg pipeline.
    // Only the verified Functions runtime identity can read/write these keys.
    if (url.pathname.startsWith("/_internal/edits/objects/")) {
      if (!await authenticateKirariService(request, {
        audience: env.KIRARI_R2_SERVICE_AUDIENCE,
        serviceAccountEmail: env.KIRARI_R2_SERVICE_ACCOUNT_EMAIL,
      })) return json({ error: "Service authentication required." }, 401);
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/_internal/edits/objects/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      if (!validEditsServiceKey(key)) return json({ error: "Invalid Edits object key." }, 400);
      if (request.method === "HEAD") {
        const object = await env.MEDIA_BUCKET.head(key);
        if (!object) return json({ error: "Not found." }, 404);
        return new Response(null, { headers: {
          ...CORS,
          "content-length": String(object.size),
          "content-type": object.httpMetadata?.contentType ?? "application/octet-stream",
        } });
      }
      if (request.method === "GET") {
        const object = await env.MEDIA_BUCKET.get(key);
        if (!object) return json({ error: "Not found." }, 404);
        const headers = new Headers(CORS);
        object.writeHttpMetadata(headers);
        headers.set("content-length", String(object.size));
        headers.set("cache-control", "private, no-store");
        return new Response(object.body, { headers });
      }
      if (request.method === "PUT") {
        const size = Number(request.headers.get("content-length"));
        const contentType = request.headers.get("content-type") ?? "";
        const allowed = key.endsWith(".mp4") ? "video/mp4" : "image/jpeg";
        if (!request.body || !Number.isSafeInteger(size) || size <= 0 ||
            size > 100 * 1024 * 1024 || contentType !== allowed) {
          return json({ error: "Invalid Edits media upload." }, 400);
        }
        await env.MEDIA_BUCKET.put(key, request.body, {
          httpMetadata: { contentType, cacheControl: "private, no-store" },
          customMetadata: { pipeline: "edits-ffmpeg-v1" },
        });
        return json({ key }, 201);
      }
      if (request.method === "DELETE") {
        await env.MEDIA_BUCKET.delete(key);
        return new Response(null, { status: 204, headers: CORS });
      }
      return json({ error: "Method not allowed." }, 405);
    }

    // Private R2 bridge for Firestore-triggered chat media derivatives.
    // Only the verified Functions runtime identity can read/write these keys;
    // originals stay client-owned through the signed capability routes.
    if (url.pathname.startsWith("/_internal/chat/objects/")) {
      if (!await authenticateKirariService(request, {
        audience: env.KIRARI_R2_SERVICE_AUDIENCE,
        serviceAccountEmail: env.KIRARI_R2_SERVICE_ACCOUNT_EMAIL,
      })) return json({ error: "Service authentication required." }, 401);
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/_internal/chat/objects/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      const parts = key.split("/");
      if (!isSafeMediaKey(key) || parts.length !== 4 ||
          !["groups", "privateChats"].includes(parts[0])) {
        return json({ error: "Invalid chat media key." }, 400);
      }
      const isDerivative = /_(?:thumb|medium)\.jpg$/.test(parts[3]);
      if (request.method === "HEAD") {
        const object = await env.MEDIA_BUCKET.head(key);
        if (!object) return json({ error: "Not found." }, 404);
        return new Response(null, { headers: {
          ...CORS,
          "content-length": String(object.size),
          "content-type": object.httpMetadata?.contentType ?? "application/octet-stream",
        } });
      }
      if (request.method === "GET") {
        const object = await env.MEDIA_BUCKET.get(key);
        if (!object) return json({ error: "Not found." }, 404);
        const headers = new Headers(CORS);
        object.writeHttpMetadata(headers);
        headers.set("content-length", String(object.size));
        headers.set("cache-control", "private, no-store");
        return new Response(object.body, { headers });
      }
      if (request.method === "PUT") {
        // A pipeline may only create derived renditions. Letting it replace an
        // original would let a service-side bug overwrite client-owned bytes.
        if (!isDerivative) {
          return json({ error: "Only derivative objects can be written by the pipeline." }, 403);
        }
        const size = Number(request.headers.get("content-length"));
        const contentType = request.headers.get("content-type") ?? "";
        if (!request.body || !Number.isSafeInteger(size) || size <= 0 ||
            size > 25 * 1024 * 1024 || contentType !== "image/jpeg") {
          return json({ error: "Invalid chat derivative upload." }, 400);
        }
        await env.MEDIA_BUCKET.put(key, request.body, {
          httpMetadata: { contentType, cacheControl: "private, no-store" },
          customMetadata: {
            uploadedBy: parts[2],
            scopeType: parts[0],
            scopeId: parts[1],
            mediaKind: "image",
            pipeline: "chat-derivatives-v1",
          },
        });
        return json({ key }, 201);
      }
      if (request.method === "DELETE") {
        if (!isDerivative) {
          return json({ error: "Only derivative objects can be deleted by the pipeline." }, 403);
        }
        await env.MEDIA_BUCKET.delete(key);
        return new Response(null, { status: 204, headers: CORS });
      }
      return json({ error: "Method not allowed." }, 405);
    }

    // Private R2 bridge for Reel audio extraction. The Functions runtime may
    // read published Edit sources and write only server-owned reelAudios keys.
    if (url.pathname.startsWith("/_internal/audio/objects/")) {
      if (!await authenticateKirariService(request, {
        audience: env.KIRARI_R2_SERVICE_AUDIENCE,
        serviceAccountEmail: env.KIRARI_R2_SERVICE_ACCOUNT_EMAIL,
      })) return json({ error: "Service authentication required." }, 401);
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/_internal/audio/objects/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      if (!validAudioServiceKey(key)) return json({ error: "Invalid audio object key." }, 400);
      const parts = key.split("/");
      const isExtractedAudio = parts[0] === "reelAudios";
      if (request.method === "HEAD") {
        const object = await env.MEDIA_BUCKET.head(key);
        if (!object) return json({ error: "Not found." }, 404);
        return new Response(null, { headers: {
          ...CORS,
          "content-length": String(object.size),
          "content-type": object.httpMetadata?.contentType ?? "application/octet-stream",
        } });
      }
      if (request.method === "GET") {
        const object = await env.MEDIA_BUCKET.get(key);
        if (!object) return json({ error: "Not found." }, 404);
        const headers = new Headers(CORS);
        object.writeHttpMetadata(headers);
        headers.set("content-length", String(object.size));
        headers.set("cache-control", "private, no-store");
        return new Response(object.body, { headers });
      }
      if (request.method === "PUT") {
        if (!isExtractedAudio) {
          return json({ error: "Only extracted audio objects can be written." }, 403);
        }
        const size = Number(request.headers.get("content-length"));
        const contentType = request.headers.get("content-type") ?? "";
        if (!request.body || !Number.isSafeInteger(size) || size <= 0 ||
            size > 25 * 1024 * 1024 ||
            !["audio/mp4", "audio/m4a"].includes(contentType)) {
          return json({ error: "Invalid extracted-audio upload." }, 400);
        }
        await env.MEDIA_BUCKET.put(key, request.body, {
          httpMetadata: { contentType, cacheControl: "private, no-store" },
          customMetadata: {
            uploadedBy: parts[1],
            mediaKind: "audio",
            pipeline: "audio-extractor-v1",
          },
        });
        return json({ key }, 201);
      }
      if (request.method === "DELETE") {
        if (!isExtractedAudio) {
          return json({ error: "Only extracted audio objects can be deleted." }, 403);
        }
        await env.MEDIA_BUCKET.delete(key);
        return new Response(null, { status: 204, headers: CORS });
      }
      return json({ error: "Method not allowed." }, 405);
    }

    // ---- Fan Works R2 media -------------------------------------------------
    // Fan Works keeps the exact ticket contract the Flutter client already
    // speaks: a resumable session URI for PDFs, a one-shot signed PUT for
    // images, and a short-lived inline read URL for the reader. The bytes live
    // in R2 instead of Firebase Storage, and every capability is HMAC-signed
    // with the same MEDIA_SIGNING_SECRET used by the rest of this Worker.

    // Internal bridge: the Functions signer opens sessions / mints read URLs
    // using its Google service identity; no signing secret reaches Functions.
    if (url.pathname === "/_internal/fanworks/sign" && request.method === "POST") {
      if (!await authenticateKirariService(request, {
        audience: env.KIRARI_R2_SERVICE_AUDIENCE,
        serviceAccountEmail: env.KIRARI_R2_SERVICE_ACCOUNT_EMAIL,
      })) return json({ error: "Service authentication required." }, 401);
      let body: { op?: string; key?: string; contentType?: string; size?: number; disposition?: string };
      try {
        body = await request.json();
      } catch {
        return json({ error: "Invalid request body." }, 400);
      }
      if (!body.key || !isFanWorksKey(body.key)) {
        return json({ error: "Invalid Fan Works object key." }, 400);
      }
      if (body.op === "metadata") {
        const object = await env.MEDIA_BUCKET.head(body.key);
        if (!object) return json({ error: "Not found." }, 404);
        return json({
          size: object.size,
          contentType: object.httpMetadata?.contentType ?? "application/octet-stream",
        });
      }
      if (body.op === "read") {
        // Reader URLs are inline for PDFs so a browser never offers to save
        // the object; `nosniff` is added at serve time.
        const expires = Math.floor(Date.now() / 1000) + 180;
        const disposition = body.disposition === "attachment" ? "attachment" : "inline";
        const signature = await hmac(env, [body.key, "read", expires, disposition].join("\n"));
        const readerUrl = `${url.origin}/fanworks/read/${encodeURIComponent(body.key)}?expires=${expires}&disposition=${disposition}&signature=${signature}`;
        return json({ url: readerUrl, expiresAt: expires * 1000 });
      }
      if (body.op === "upload") {
        const size = Number(body.size);
        const contentType = String(body.contentType ?? "");
        const isPdf = body.key.endsWith(".pdf");
        if (!Number.isSafeInteger(size) || size <= 0 ||
            size > (isPdf ? 50 : 12) * 1024 * 1024) {
          return json({ error: "Invalid Fan Works upload size." }, 400);
        }
        if (!isPdf && !/^image\/(jpeg|png|webp|gif)$/.test(contentType)) {
          return json({ error: "Invalid Fan Works image type." }, 400);
        }
        if (isPdf && contentType !== "application/pdf") {
          return json({ error: "Invalid Fan Works document type." }, 400);
        }
        const expires = Math.floor(Date.now() / 1000) + 900;
        if (isPdf) {
          // Multipart session for the resumable PDF protocol. The uploadId is
          // signed into every chunk URL so a session cannot be hijacked.
          const upload = await env.MEDIA_BUCKET.createMultipartUpload(body.key, {
            httpMetadata: { contentType, cacheControl: "private, no-store" },
            customMetadata: { mediaKind: "fan-work-document", pipeline: "fanworks-r2-v1" },
          });
          await env.MEDIA_BUCKET.put(fanWorksSessionStateKey(upload.uploadId), "[]", {
            httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" },
          });
          const signature = await hmac(env, [body.key, upload.uploadId, size, expires].join("\n"));
          const sessionUrl = `${url.origin}/fanworks/session/${encodeURIComponent(body.key)}?uploadId=${encodeURIComponent(upload.uploadId)}&size=${size}&expires=${expires}&signature=${signature}`;
          return json({ sessionUrl, expiresAt: expires * 1000 });
        }
        const signature = await hmac(env, [body.key, contentType, size, expires].join("\n"));
        const uploadUrl = `${url.origin}/fanworks/upload/${encodeURIComponent(body.key)}?contentType=${encodeURIComponent(contentType)}&size=${size}&expires=${expires}&signature=${signature}`;
        return json({ uploadUrl, expiresAt: expires * 1000 });
      }
      return json({ error: "Unsupported Fan Works operation." }, 400);
    }

    // One-shot signed PUT for Fan Works images.
    if (url.pathname.startsWith("/fanworks/upload/") && request.method === "PUT") {
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/fanworks/upload/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      const contentType = url.searchParams.get("contentType") ?? "";
      const size = Number(url.searchParams.get("size"));
      const expires = Number(url.searchParams.get("expires"));
      const signature = url.searchParams.get("signature") ?? "";
      const now = Math.floor(Date.now() / 1000);
      if (!isFanWorksKey(key) || !/^image\/(jpeg|png|webp|gif)$/.test(contentType) ||
          !Number.isSafeInteger(expires) || expires < now || expires > now + 930) {
        return json({ error: "Invalid or expired upload authorization." }, 403);
      }
      const expected = await hmac(env, [key, contentType, size, expires].join("\n"));
      const length = Number(request.headers.get("content-length"));
      // `size` is the ticket's maxBytes, not the exact file size — the client
      // picks the file after the ticket is minted. Enforce the signed ceiling.
      if (signature !== expected || !Number.isSafeInteger(length) || length <= 0 ||
          length > size || request.headers.get("content-type") !== contentType) {
        return json({ error: "Upload signature or size mismatch." }, 403);
      }
      await env.MEDIA_BUCKET.put(key, request.body, {
        httpMetadata: { contentType, cacheControl: "private, no-store" },
        customMetadata: { mediaKind: "fan-work-image", pipeline: "fanworks-r2-v1" },
      });
      return json({ key }, 201);
    }

    // Resumable session for Fan Works PDFs. Each chunk carries a Content-Range
    // header exactly like the GCS protocol the client already speaks.
    if (url.pathname.startsWith("/fanworks/session/") && request.method === "PUT") {
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/fanworks/session/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      const uploadId = url.searchParams.get("uploadId") ?? "";
      const size = Number(url.searchParams.get("size"));
      const expires = Number(url.searchParams.get("expires"));
      const signature = url.searchParams.get("signature") ?? "";
      const now = Math.floor(Date.now() / 1000);
      if (!isFanWorksKey(key) || !uploadId ||
          !Number.isSafeInteger(expires) || expires < now || expires > now + 930) {
        return json({ error: "Invalid or expired upload session." }, 403);
      }
      const expected = await hmac(env, [key, uploadId, size, expires].join("\n"));
      if (signature !== expected) {
        return json({ error: "Invalid upload session signature." }, 403);
      }
      const range = /^bytes=(\d+)-(\d+)\/(\d+)$/.exec(request.headers.get("content-range") ?? "");
      if (!range) return json({ error: "Invalid Content-Range." }, 400);
      const start = Number(range[1]);
      const end = Number(range[2]);
      const total = Number(range[3]);
      if (start > end || end >= total || total <= 0 || total > size ||
          start % (8 * 1024 * 1024) !== 0) {
        return json({ error: "Upload chunk is out of bounds." }, 400);
      }
      const partNumber = Math.floor(start / (8 * 1024 * 1024)) + 1;
      if (!request.body) return json({ error: "Upload body is required." }, 400);
      const length = end - start + 1;
      if (Number(request.headers.get("content-length")) !== length) {
        return json({ error: "Chunk size mismatch." }, 400);
      }
      const upload = env.MEDIA_BUCKET.resumeMultipartUpload(key, uploadId);
      const part = await upload.uploadPart(partNumber, request.body);
      // R2 returns a real ETag per part; keep it in a private sidecar because
      // the GCS-shaped client ack carries a Range, not an ETag. A retry of the
      // same part replaces its entry rather than duplicating it.
      const stateKey = fanWorksSessionStateKey(uploadId);
      const state = await env.MEDIA_BUCKET.get(stateKey);
      let parts: Array<{ partNumber: number; etag: string }> = [];
      if (state) {
        try {
          const stored: unknown = await state.json();
          if (!Array.isArray(stored)) throw new Error("invalid session state");
          parts = stored.filter((entry): entry is { partNumber: number; etag: string } =>
            !!entry && typeof entry === "object" &&
            Number.isInteger((entry as { partNumber?: unknown }).partNumber) &&
            typeof (entry as { etag?: unknown }).etag === "string");
        } catch {
          await upload.abort();
          return json({ error: "Upload session state is corrupt." }, 409);
        }
      } else if (partNumber !== 1) {
        await upload.abort();
        return json({ error: "Upload session state is unavailable." }, 409);
      }
      parts = parts.filter((entry) => entry.partNumber !== partNumber);
      parts.push({ partNumber, etag: part.etag });
      parts.sort((a, b) => a.partNumber - b.partNumber);
      if (end === total - 1) {
        await upload.complete(parts);
        await env.MEDIA_BUCKET.delete(stateKey);
        return json({ key }, 201);
      }
      await env.MEDIA_BUCKET.put(stateKey, JSON.stringify(parts), {
        httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" },
      });
      return new Response(null, {
        status: 308,
        headers: { ...CORS, range: `bytes=0-${end}` },
      });
    }

    // Short-lived inline read URL for the Fan Works reader.
    if (url.pathname.startsWith("/fanworks/read/") &&
        (request.method === "GET" || request.method === "HEAD")) {
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/fanworks/read/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      const expires = Number(url.searchParams.get("expires"));
      const disposition = url.searchParams.get("disposition") === "attachment" ? "attachment" : "inline";
      const signature = url.searchParams.get("signature") ?? "";
      const now = Math.floor(Date.now() / 1000);
      if (!isFanWorksKey(key) || !Number.isSafeInteger(expires) || expires < now || expires > now + 200) {
        return json({ error: "Invalid or expired read authorization." }, 403);
      }
      const expected = await hmac(env, [key, "read", expires, disposition].join("\n"));
      if (signature !== expected) {
        return json({ error: "Invalid read signature." }, 403);
      }
      const object = await env.MEDIA_BUCKET.get(key);
      if (!object) return json({ error: "Not found." }, 404);
      const headers = new Headers(CORS);
      object.writeHttpMetadata(headers);
      headers.set("content-length", String(object.size));
      headers.set("cache-control", "private, no-store");
      headers.set("x-content-type-options", "nosniff");
      headers.set("content-disposition", `${disposition}; filename="fanwork"`);
      return new Response(request.method === "HEAD" ? null : object.body, { headers });
    }

    // Resolve a published R2-backed Edit to a short-lived byte-range URL.
    if (url.pathname === "/edits/resolve" && request.method === "GET") {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);
      const key = url.searchParams.get("key") ?? "";
      if (!validEditsServiceKey(key) || key.startsWith("edits/") && !key.includes("/t_")) {
        return json({ error: "Invalid Edit playback key." }, 400);
      }
      const parts = key.split("/");
      const ownerUid = parts[1];
      const fileName = parts[2];
      const editId = fileName.replace(/^t_/, "").replace(/(?:_720|_480)?\.mp4$/, "").replace(/\.jpg$/, "");
      if (!/^[A-Za-z0-9_-]{1,128}$/.test(editId)) {
        return json({ error: "Edit media access denied." }, 403);
      }
      const token = request.headers.get("authorization") ?? "";
      const docResponse = await fetch(
        `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/edits/${encodeURIComponent(editId)}`,
        { headers: { Authorization: token } },
      );
      if (!docResponse.ok) return json({ error: "Edit not found or not accessible." }, 404);
      const doc = await docResponse.json() as { fields?: Record<string, any> };
      const fields = doc.fields ?? {};
      const renditionFields = fields.renditions?.mapValue?.fields ?? {};
      const renditionPaths = Object.values(renditionFields).map((item: any) =>
        item?.mapValue?.fields?.path?.stringValue);
      const allowed = fields.processedStoragePath?.stringValue === key ||
        fields.thumbnailStoragePath?.stringValue === key || renditionPaths.includes(key);
      if (fields.creatorId?.stringValue !== ownerUid ||
          fields.mediaBackend?.stringValue !== "r2" ||
          fields.status?.stringValue !== "published" ||
          fields.moderationStatus?.stringValue !== "approved" || !allowed) {
        return json({ error: "This Edit media is not published." }, 403);
      }
      const expires = Math.floor(Date.now() / 1000) + 600;
      const signature = await hmac(env, `${key}\n${expires}`);
      return json({ url: `${url.origin}/edits/asset?key=${encodeURIComponent(key)}&expires=${expires}&signature=${signature}`, expires });
    }

    if (url.pathname === "/edits/asset" && ["GET", "HEAD"].includes(request.method)) {
      const key = url.searchParams.get("key") ?? "";
      const expires = Number(url.searchParams.get("expires"));
      const supplied = url.searchParams.get("signature") ?? "";
      const now = Math.floor(Date.now() / 1000);
      if (!validEditsServiceKey(key) || key.startsWith("edits/") && !key.includes("/t_") ||
          !Number.isSafeInteger(expires) || expires < now || expires > now + 630 ||
          !constantTimeEqual(supplied, await hmac(env, `${key}\n${expires}`))) {
        return json({ error: "Edit media link expired or invalid." }, 403);
      }
      const head = await env.MEDIA_BUCKET.head(key);
      if (!head) return json({ error: "Not found." }, 404);
      const headers = new Headers(CORS);
      headers.set("content-type", head.httpMetadata?.contentType ?? "application/octet-stream");
      headers.set("accept-ranges", "bytes");
      headers.set("cache-control", "private, max-age=60");
      if (request.method === "HEAD") {
        headers.set("content-length", String(head.size));
        return new Response(null, { headers });
      }
      const range = request.headers.get("range");
      if (range) {
        const match = /^bytes=(\d+)-(\d*)$/.exec(range);
        if (!match) return new Response(null, { status: 416, headers: { "content-range": `bytes */${head.size}` } });
        const start = Number(match[1]);
        const end = match[2] ? Math.min(Number(match[2]), head.size - 1) : head.size - 1;
        if (start >= head.size || end < start) {
          return new Response(null, { status: 416, headers: { "content-range": `bytes */${head.size}` } });
        }
        const object = await env.MEDIA_BUCKET.get(key, { range: { offset: start, length: end - start + 1 } });
        if (!object) return json({ error: "Not found." }, 404);
        headers.set("content-length", String(end - start + 1));
        headers.set("content-range", `bytes ${start}-${end}/${head.size}`);
        return new Response(request.method === "HEAD" ? null : object.body, { status: 206, headers });
      }
      const object = await env.MEDIA_BUCKET.get(key);
      if (!object) return json({ error: "Not found." }, 404);
      headers.set("content-length", String(object.size));
      return new Response(request.method === "HEAD" ? null : object.body, { headers });
    }

    // Authenticated Edits source upload. The object key is derived from the
    // creator-owned Firestore document; callers cannot choose arbitrary R2 keys.
    if (url.pathname.startsWith("/edits/upload/") && ["PUT", "DELETE"].includes(request.method)) {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);
      const editId = url.pathname.split("/").filter(Boolean)[2] ?? "";
      if (!/^[A-Za-z0-9_-]{1,128}$/.test(editId)) return json({ error: "Invalid edit id." }, 400);
      const token = request.headers.get("authorization") ?? "";
      const documentUrl = `https://firestore.googleapis.com/v1/projects/${env.FIREBASE_PROJECT_ID}/databases/(default)/documents/edits/${encodeURIComponent(editId)}`;
      const response = await fetch(documentUrl, { headers: { Authorization: token } });
      if (!response.ok) return json({ error: "Edit upload not found or not permitted." }, 403);
      const doc = await response.json() as { fields?: Record<string, any> };
      const fields = doc.fields ?? {};
      const key = `edits/${uid}/${editId}.mp4`;
      if (fields.creatorId?.stringValue !== uid || fields.mediaBackend?.stringValue !== "r2" ||
          fields.status?.stringValue !== "uploading" ||
          (fields.originalStoragePath?.stringValue ?? fields.videoPath?.stringValue) !== key) {
        return json({ error: "This Edit upload is not available." }, 403);
      }
      if (request.method === "DELETE") {
        await env.MEDIA_BUCKET.delete(key);
        return new Response(null, { status: 204, headers: CORS });
      }
      const size = Number(request.headers.get("content-length"));
      if (!request.body || !Number.isSafeInteger(size) || size <= 0 ||
          size > 100 * 1024 * 1024 || request.headers.get("content-type") !== "video/mp4") {
        return json({ error: "Invalid Edit video upload." }, 400);
      }
      const inspected = await inspectAndRestoreBody(request.body);
      if (!validFileSignature("reels", "video/mp4", inspected.prefix)) {
        return json({ error: "The uploaded file is not a valid MP4 video." }, 415);
      }
      // Recheck the owner-controlled state immediately before and after the
      // R2 write. This closes the cancellation/delete race: a stream that was
      // already accepted cannot recreate a source after the draft is deleted.
      const currentResponse = await fetch(documentUrl, { headers: { Authorization: token } });
      if (!currentResponse.ok) return json({ error: "Edit upload was cancelled." }, 409);
      const currentDoc = await currentResponse.json() as { fields?: Record<string, any> };
      if (currentDoc.fields?.creatorId?.stringValue !== uid ||
          currentDoc.fields?.mediaBackend?.stringValue !== "r2" ||
          currentDoc.fields?.status?.stringValue !== "uploading" ||
          (currentDoc.fields?.originalStoragePath?.stringValue ??
            currentDoc.fields?.videoPath?.stringValue) !== key) {
        return json({ error: "Edit upload was cancelled." }, 409);
      }
      await env.MEDIA_BUCKET.put(key, inspected.stream, {
        httpMetadata: { contentType: "video/mp4", cacheControl: "private, no-store" },
        customMetadata: { uploadedBy: uid, editId, mediaKind: "edit-source" },
      });
      const finalResponse = await fetch(documentUrl, { headers: { Authorization: token } });
      if (!finalResponse.ok) {
        await env.MEDIA_BUCKET.delete(key);
        return json({ error: "Edit upload was cancelled." }, 409);
      }
      const finalDoc = await finalResponse.json() as { fields?: Record<string, any> };
      if (finalDoc.fields?.status?.stringValue !== "uploading" ||
          finalDoc.fields?.creatorId?.stringValue !== uid ||
          finalDoc.fields?.mediaBackend?.stringValue !== "r2" ||
          (finalDoc.fields?.originalStoragePath?.stringValue ??
            finalDoc.fields?.videoPath?.stringValue) !== key) {
        await env.MEDIA_BUCKET.delete(key);
        return json({ error: "Edit upload was cancelled." }, 409);
      }
      return json({ key, sizeBytes: size }, 201);
    }

    
    // Private service-to-service R2 bridge for the Kirari FFmpeg pipeline.
    // This route never accepts Firebase user tokens and is not exposed to app clients.
    if (url.pathname === "/_internal/kirari/sign" && request.method === "POST") {
      if (!await authenticateKirariService(request, {
        audience: env.KIRARI_R2_SERVICE_AUDIENCE,
        serviceAccountEmail: env.KIRARI_R2_SERVICE_ACCOUNT_EMAIL,
      })) {
        return json({ error: "Service authentication required." }, 401);
      }
      let payload: { key?: string; expires?: number };
      try { payload = await request.json() as { key?: string; expires?: number }; }
      catch { return json({ error: "Invalid signing request." }, 400); }
      const key = payload.key ?? "";
      const expires = Number(payload.expires);
      const now = Math.floor(Date.now() / 1000);
      if (!validKirariServiceKey(key) ||
          !Number.isSafeInteger(expires) || expires <= now || expires > now + 360) {
        return json({ error: "Invalid signing request." }, 400);
      }
      const signature = await hmac(env, `${key}\n${expires}`);
      return json({ url: `${url.origin}/kirari/asset?key=${encodeURIComponent(key)}&expires=${expires}&signature=${signature}` });
    }

    if (url.pathname.startsWith("/_internal/kirari/objects/")) {
      if (!await authenticateKirariService(request, {
        audience: env.KIRARI_R2_SERVICE_AUDIENCE,
        serviceAccountEmail: env.KIRARI_R2_SERVICE_ACCOUNT_EMAIL,
      })) {
        return json({ error: "Service authentication required." }, 401);
      }
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/_internal/kirari/objects/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      if (!validKirariServiceKey(key)) return json({ error: "Invalid Kirari object key." }, 400);


      if (request.method === "HEAD") {
        const object = await env.MEDIA_BUCKET.head(key);
        if (!object) return json({ error: "Not found." }, 404);
        return new Response(null, {
          headers: {
            ...CORS,
            "content-length": String(object.size),
            "content-type": object.httpMetadata?.contentType ?? "application/octet-stream",
          },
        });
      }
      if (request.method === "GET") {
        const object = await env.MEDIA_BUCKET.get(key);
        if (!object) return json({ error: "Not found." }, 404);
        const headers = new Headers(CORS);
        object.writeHttpMetadata(headers);
        headers.set("content-length", String(object.size));
        headers.set("cache-control", "private, no-store");
        return new Response(object.body, { headers });
      }
      if (request.method === "PUT") {
        const size = Number(request.headers.get("content-length"));
        const contentType = request.headers.get("content-type") ?? "application/octet-stream";
        if (!request.body || !Number.isSafeInteger(size) || size <= 0 ||
            size > 500 * 1024 * 1024 ||
            !["video/mp4", "image/jpeg", "audio/mpeg", "audio/mp4", "audio/aac", "audio/ogg"].includes(contentType)) {
          return json({ error: "Invalid Kirari upload." }, 400);
        }
        await env.MEDIA_BUCKET.put(key, request.body, {
          httpMetadata: { contentType, cacheControl: "private, no-store" },
          customMetadata: { pipeline: "kirari-ffmpeg-v1" },
        });
        return json({ key }, 201);
      }
      if (request.method === "DELETE") {
        await env.MEDIA_BUCKET.delete(key);
        return new Response(null, { status: 204, headers: CORS });
      }
      return json({ error: "Method not allowed." }, 405);
    }

    if (url.pathname === "/health" && request.method === "GET") {
      return json({ ok: true, service: "pubget-media", storage: "r2", bucket: "pubget-media" });
    }

    if (url.pathname === "/presign" && request.method === "GET") {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);

      const kind = url.searchParams.get("kind") as keyof typeof LIMITS | null;
      const contentType = url.searchParams.get("contentType") ?? "";
      const extension = (url.searchParams.get("ext") ?? "").toLowerCase();
      const size = Number(url.searchParams.get("sizeBytes"));
      if (!kind || !(kind in LIMITS) || !validUpload(kind, contentType, extension, size)) {
        return json({ error: "Unsupported media type or size." }, 400);
      }

      const scopeType = url.searchParams.get("scopeType") ?? "";
      const scopeId = url.searchParams.get("scopeId") ?? "";
      if ((scopeType || scopeId) &&
          (!scopeType || !scopeId ||
           !await authorizeConversation(request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid))) {
        return json({ error: "You are not allowed to upload to this conversation." }, 403);
      }
      const key = createKey(kind, uid, extension, scopeType || undefined, scopeId || undefined);
      const expires = Math.floor(Date.now() / 1000) + 900;
      const signature = await hmac(env, [key, uid, contentType, size, expires].join("\n"));
      const uploadUrl = `${url.origin}/upload/${encodeURIComponent(key)}?uid=${encodeURIComponent(uid)}&contentType=${encodeURIComponent(contentType)}&sizeBytes=${size}&expires=${expires}&signature=${signature}`;
      return json({ uploadUrl, key, headers: { "Content-Type": contentType } });
    }

    if (url.pathname.startsWith("/upload/") && request.method === "PUT") {
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/upload/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }

      const uid = url.searchParams.get("uid") ?? "";
      const contentType = url.searchParams.get("contentType") ?? "";
      const size = Number(url.searchParams.get("sizeBytes"));
      const expires = Number(url.searchParams.get("expires"));
      const supplied = url.searchParams.get("signature") ?? "";
      const parts = key.split("/");
      const now = Math.floor(Date.now() / 1000);

      if (!isSafeMediaKey(key) || (parts.length === 3 ? parts[1] !== uid : parts[2] !== uid)) return json({ error: "Invalid upload key." }, 403);
      const scoped = parts.length === 4;
      const scopeType = scoped ? parts[0] : "";
      const scopeId = scoped ? parts[1] : "";
      if (scoped) {
        // A scoped upload must still belong to the authenticated uploader.
        // The presigned URL is a short-lived capability, but membership can
        // change between presign and PUT, so re-check both identity and access.
        const authenticatedUid = await authenticate(request, env.FIREBASE_PROJECT_ID);
        if (!authenticatedUid || authenticatedUid !== uid) {
          return json({ error: "Upload identity does not match the signed request." }, 403);
        }
        if (!await authorizeConversation(
          request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid,
        )) {
          return json({ error: "Conversation access denied." }, 403);
        }
      }
      const kind = (scoped ? (parts[3].endsWith(".mp4") || parts[3].endsWith(".webm") || parts[3].endsWith(".mov") ? "reels" :
        parts[3].endsWith(".mp3") || parts[3].endsWith(".m4a") || parts[3].endsWith(".aac") || parts[3].endsWith(".ogg") ? "audio" : "image")
        : parts[0] === "images" ? "image" : parts[0]) as keyof typeof LIMITS;
      const extension = (scoped ? parts[3] : parts[2]).split(".").pop() ?? "";
      if (!(kind in LIMITS) || !validUpload(kind, contentType, extension, size) ||
          !Number.isSafeInteger(expires) || expires < now || expires > now + 930) {
        return json({ error: "Invalid or expired upload authorization." }, 403);
      }

      const expected = await hmac(env, [key, uid, contentType, size, expires].join("\n"));
      if (supplied.length !== expected.length) return json({ error: "Invalid upload signature." }, 403);
      let difference = 0;
      for (let index = 0; index < supplied.length; index++) {
        difference |= supplied.charCodeAt(index) ^ expected.charCodeAt(index);
      }
      if (difference || !request.body ||
          Number(request.headers.get("content-length")) !== size ||
          request.headers.get("content-type") !== contentType) {
        return json({ error: "Upload signature or size mismatch." }, 403);
      }

      if (!request.body) return json({ error: "Upload body is required." }, 400);
      const inspected = await inspectAndRestoreBody(request.body);
      if (!validFileSignature(kind, contentType, inspected.prefix)) {
        return json({ error: "The file contents do not match the declared media type." }, 415);
      }
      await env.MEDIA_BUCKET.put(key, inspected.stream, {
        httpMetadata: { contentType, cacheControl: "private, max-age=0, no-store" },
        customMetadata: { uploadedBy: uid, mediaKind: kind, ...(scoped ? { scopeType, scopeId } : {}) },
      });
      // A group can enter deletion while a presigned upload is streaming.
      // Re-check after the write and remove the object if access was revoked;
      // otherwise the deletion sweep could have already passed this key.
      if (scoped && !await authorizeConversation(
        request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid,
      )) {
        await env.MEDIA_BUCKET.delete(key);
        return json({ error: "Conversation access changed during upload." }, 409);
      }
      return json({ key }, 201);
    }

    if (url.pathname === "/upload" && request.method === "POST") {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);

      let form: FormData;
      try {
        form = await request.formData();
      } catch {
        return json({ error: "Invalid multipart upload." }, 400);
      }

      const file = form.get("file");
      const kind = form.get("kind") as keyof typeof LIMITS | null;
      const contentType = String(form.get("contentType") ?? "");
      const extension = String(form.get("ext") ?? "").toLowerCase();
      if (!(file instanceof File) || !kind || !(kind in LIMITS) ||
          !validUpload(kind, contentType, extension, file.size)) {
        return json({ error: "Unsupported media type or size." }, 400);
      }

      const prefix = new Uint8Array(await file.slice(0, 16).arrayBuffer());
      if (!validFileSignature(kind, contentType, prefix)) {
        return json({ error: "The file contents do not match the declared media type." }, 415);
      }

      const scopeType = String(form.get("scopeType") ?? "");
      const scopeId = String(form.get("scopeId") ?? "");
      if ((scopeType || scopeId) &&
          (!scopeType || !scopeId ||
           !await authorizeConversation(request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid))) {
        return json({ error: "You are not allowed to upload to this conversation." }, 403);
      }
      const key = createKey(kind, uid, extension, scopeType || undefined, scopeId || undefined);
      await env.MEDIA_BUCKET.put(key, file.stream(), {
        httpMetadata: { contentType, cacheControl: "private, max-age=0, no-store" },
        customMetadata: { uploadedBy: uid, mediaKind: kind, ...(scopeType ? { scopeType, scopeId } : {}) },
      });
      if (scopeType && !await authorizeConversation(
        request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid,
      )) {
        await env.MEDIA_BUCKET.delete(key);
        return json({ error: "Conversation access changed during upload." }, 409);
      }
      return json({ key }, 201);
    }

    if (url.pathname === "/resolve" && request.method === "GET") {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);
      const key = url.searchParams.get("key") ?? "";
      const parts = key.split("/");
      if (!isSafeMediaKey(key)) return json({ error: "Invalid object key." }, 400);
      const scoped = parts.length === 4;
      const object = await env.MEDIA_BUCKET.head(key);
      if (!object) return json({ error: "Media not found." }, 404);
      if (object.customMetadata?.migrationSource === "firebase-storage" &&
          (!object.customMetadata?.migrationSourceGeneration ||
           !await isVerifiedMigratedObject(
             key, env, object.customMetadata.migrationSourceGeneration, object.size,
           ))) {
        return json({ error: "Legacy media is not verified in R2 yet." }, 404);
      }
      if (scoped) {
        const scopeType = parts[0];
        const scopeId = parts[1];
        if (parts[2] !== object.customMetadata?.uploadedBy ||
            object.customMetadata?.scopeType !== scopeType ||
            object.customMetadata?.scopeId !== scopeId ||
            !await authorizeConversation(request, env.FIREBASE_PROJECT_ID, scopeType, scopeId, uid)) {
          return json({ error: "Forbidden." }, 403);
        }
        const mediaState = await getChatMediaResolveState(env, scopeType, scopeId, key);
        if (mediaState === "deleting") {
          return json({ error: "Media is being deleted." }, 410);
        }
        if (mediaState === "missing") {
          return json({ error: "Chat media registration not found." }, 404);
        }
        if (mediaState !== "ready") {
          return json({ error: "Chat media status is unavailable." }, 503);
        }
      } else if (parts[1] !== uid &&
          (object.customMetadata?.uploadedBy !== parts[1] ||
           !await authorizePublishedOwnerAsset(request, env.FIREBASE_PROJECT_ID, parts[1], key))) {
        return json({ error: "Forbidden." }, 403);
      }

      const expires = Math.floor(Date.now() / 1000) + 600;
      const signature = await hmac(env, [key, expires].join("\n"));
      const mediaUrl = `${url.origin}/media/${encodeURIComponent(key)}?expires=${expires}&signature=${signature}`;
      return json({ url: mediaUrl, expiresAt: expires });
    }

    if (url.pathname.startsWith("/media/") &&
        (request.method === "GET" || request.method === "HEAD")) {
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/media/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      if (!isSafeMediaKey(key)) return json({ error: "Not found." }, 404);

      const expires = Number(url.searchParams.get("expires"));
      const supplied = url.searchParams.get("signature") ?? "";
      const now = Math.floor(Date.now() / 1000);
      if (!Number.isSafeInteger(expires) || expires < now || expires > now + 630) {
        return json({ error: "Media URL expired." }, 403);
      }
      const expected = await hmac(env, [key, expires].join("\n"));
      if (supplied.length !== expected.length) return json({ error: "Invalid media signature." }, 403);
      let difference = 0;
      for (let index = 0; index < supplied.length; index++) {
        difference |= supplied.charCodeAt(index) ^ expected.charCodeAt(index);
      }
      if (difference) return json({ error: "Invalid media signature." }, 403);

      const rangeHeader = request.headers.get("range");
      if (rangeHeader) {
        const match = rangeHeader.match(/^bytes=(\d+)-(\d*)$/);
        if (!match) return json({ error: "Invalid byte range." }, 416);
        const offset = Number(match[1]);
        const requestedEnd = match[2] ? Number(match[2]) : undefined;
        const head = await env.MEDIA_BUCKET.head(key);
        if (!head || offset >= head.size ||
            (requestedEnd !== undefined && requestedEnd < offset)) {
          return json({ error: "Range not satisfiable." }, 416);
        }
        const end = requestedEnd === undefined ? head.size - 1 : Math.min(requestedEnd, head.size - 1);
        const object = await env.MEDIA_BUCKET.get(key, {
          range: { offset, length: end - offset + 1 },
        });
        if (!object) return json({ error: "Media not found." }, 404);
        const headers = new Headers(CORS);
        object.writeHttpMetadata(headers);
        headers.set("etag", object.httpEtag);
        headers.set("cache-control", "private, max-age=300");
        headers.set("accept-ranges", "bytes");
        headers.set("content-range", `bytes ${offset}-${offset + object.size - 1}/${head.size}`);
        headers.set("content-length", String(object.size));
        return new Response(request.method === "HEAD" ? null : object.body, { status: 206, headers });
      }

      const object = await env.MEDIA_BUCKET.get(key);
      if (!object) return json({ error: "Media not found." }, 404);
      const headers = new Headers(CORS);
      object.writeHttpMetadata(headers);
      headers.set("etag", object.httpEtag);
      headers.set("cache-control", "private, max-age=300");
      headers.set("accept-ranges", "bytes");
      headers.set("content-length", String(object.size));
      return new Response(request.method === "HEAD" ? null : object.body, { headers });
    }

    if (url.pathname.startsWith("/media/") && request.method === "DELETE") {
      const uid = await authenticate(request, env.FIREBASE_PROJECT_ID);
      if (!uid) return json({ error: "Authentication required." }, 401);
      let key: string;
      try {
        key = decodeURIComponent(url.pathname.slice("/media/".length));
      } catch {
        return json({ error: "Invalid object key." }, 400);
      }
      if (!isSafeMediaKey(key)) return json({ error: "Not found." }, 404);
      const parts = key.split("/");
      const object = await env.MEDIA_BUCKET.head(key);
      if (!object) return new Response(null, { status: 204, headers: CORS });
      const scoped = parts.length === 4;
      const ownerUid = scoped ? parts[2] : parts[1];
      if (ownerUid !== uid || object.customMetadata?.uploadedBy !== uid) {
        return json({ error: "Forbidden." }, 403);
      }
      if (scoped && !await authorizeConversation(
        request, env.FIREBASE_PROJECT_ID, parts[0], parts[1], uid,
      )) {
        return json({ error: "Conversation access denied." }, 403);
      }
      await env.MEDIA_BUCKET.delete(key);
      return new Response(null, { status: 204, headers: CORS });
    }

    return json({ error: "Not found." }, 404);
  },
};
