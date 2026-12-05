export type ChatMediaScope = "groups" | "privateChats";

type ChatMediaRequest = {
  auth?: { uid?: string };
  data?: Record<string, unknown>;
};

type ChatMediaDependencies = {
  db: any;
  bucket?: Pick<R2Bucket, "head">;
  FieldValue: { serverTimestamp: () => unknown };
  HttpsError: new (code: string, message: string) => Error & { code?: string };
};

const MAX_BYTES: Record<string, number> = {
  image: 10 * 1024 * 1024,
  gif: 10 * 1024 * 1024,
  video: 100 * 1024 * 1024,
  audio: 10 * 1024 * 1024,
};

const ALLOWED_TYPES: Record<string, Set<string>> = {
  image: new Set(["image/jpeg", "image/png", "image/webp", "image/gif"]),
  gif: new Set(["image/gif"]),
  video: new Set(["video/mp4", "video/webm", "video/quicktime"]),
  audio: new Set(["audio/mpeg", "audio/aac", "audio/ogg", "audio/mp4"]),
};

const MEDIA_KIND: Record<string, string> = {
  image: "image",
  gif: "image",
  video: "reels",
  audio: "audio",
};

function fail(HttpsError: ChatMediaDependencies["HttpsError"], code: string, message: string): never {
  throw new HttpsError(code, message);
}

/**
 * Finalizes the Firestore metadata for a chat attachment after its bytes have
 * been uploaded to R2. Chat metadata is server-owned by Firestore rules, so
 * the client must never write this document directly.
 */
export function createChatMediaRegistrar({
  db,
  bucket,
  FieldValue,
  HttpsError,
}: ChatMediaDependencies) {
  return async function registerChatMedia(request: ChatMediaRequest) {
    const uid = request.auth?.uid;
    if (typeof uid !== "string" || !uid.trim()) {
      return fail(HttpsError, "unauthenticated", "Authentication is required.");
    }

    const data = request.data ?? {};
    const scopeType = data.scopeType;
    const scopeId = data.scopeId;
    const mediaId = data.mediaId;
    const key = data.key;
    const mediaType = data.mediaType;
    const storedMediaType = mediaType === "gif" ? "image" : mediaType;

    if ((scopeType !== "groups" && scopeType !== "privateChats") ||
        typeof scopeId !== "string" || !/^[A-Za-z0-9_:-]{1,320}$/.test(scopeId) ||
        typeof mediaId !== "string" || !/^[A-Za-z0-9_-]{1,128}$/.test(mediaId) ||
        typeof key !== "string" || typeof mediaType !== "string" ||
        !Object.hasOwn(ALLOWED_TYPES, mediaType)) {
      return fail(HttpsError, "invalid-argument", "Chat media details are invalid.");
    }

    if (!bucket) {
      return fail(HttpsError, "unavailable", "Chat media storage is unavailable.");
    }

    const parts = key.split("/");
    const filename = parts[3] ?? "";
    if (parts.length !== 4 || parts[0] !== scopeType ||
        parts[1] !== scopeId || parts[2] !== uid ||
        !/^[A-Za-z0-9_-]{1,80}\.(?:jpg|jpeg|png|webp|gif|mp4|webm|mov|mp3|aac|ogg|m4a)$/.test(filename)) {
      return fail(HttpsError, "permission-denied", "This media does not belong to this conversation.");
    }

    const object = await bucket.head(key);
    if (!object) {
      return fail(HttpsError, "failed-precondition", "The uploaded media could not be found.");
    }

    const contentType = object.httpMetadata?.contentType ?? "";
    const metadata = object.customMetadata ?? {};
    if (metadata.uploadedBy !== uid ||
        metadata.scopeType !== scopeType ||
        metadata.scopeId !== scopeId ||
        metadata.mediaKind !== MEDIA_KIND[mediaType]) {
      return fail(HttpsError, "permission-denied", "The uploaded media does not match this sender or conversation.");
    }
    if (!ALLOWED_TYPES[mediaType].has(contentType) ||
        !Number.isSafeInteger(object.size) || object.size <= 0 ||
        object.size > MAX_BYTES[mediaType]) {
      return fail(HttpsError, "failed-precondition", "The uploaded media type or size is invalid.");
    }

    const parent = db.collection(scopeType).doc(scopeId);
    const mediaRef = parent.collection("media").doc(mediaId);

    await db.runTransaction(async (transaction: any) => {
      const conversation = await transaction.get(parent);
      if (!conversation.exists) {
        fail(HttpsError, "not-found", "Conversation not found.");
      }

      if (scopeType === "groups") {
        const [member, ban] = await Promise.all([
          transaction.get(parent.collection("members").doc(uid)),
          transaction.get(parent.collection("bans").doc(uid)),
        ]);
        if (!member.exists || ban.exists ||
            conversation.data()?.deletionPending === true) {
          fail(HttpsError, "permission-denied", "You cannot send media to this group.");
        }
      } else {
        const chat = conversation.data() ?? {};
        const participants = Array.isArray(chat.participantIds)
          ? chat.participantIds
          : [chat.userA, chat.userB].filter((value: unknown) => typeof value === "string");
        if (!participants.includes(uid)) {
          fail(HttpsError, "permission-denied", "You are not a participant in this chat.");
        }
      }

      const existing = await transaction.get(mediaRef);
      if (existing.exists) {
        const saved = existing.data() ?? {};
        if (saved.uploaderId === uid && saved.originalPath === key &&
            saved.mediaType === storedMediaType && saved.status === "ready") {
          return;
        }
        fail(HttpsError, "already-exists", "This media ID is already in use.");
      }

      transaction.create(mediaRef, {
        mediaId,
        uploaderId: uid,
        mediaType: storedMediaType,
        originalPath: key,
        thumbnailPath: storedMediaType === "image" ? key : null,
        mediumPath: storedMediaType === "image" ? key : null,
        status: "ready",
        mediaBackend: "r2",
        contentType,
        sizeBytes: object.size,
        createdAt: FieldValue.serverTimestamp(),
      });
    });

    return {
      ok: true,
      mediaId,
      mediaType,
      mediaUrl: key,
      thumbnailUrl: storedMediaType === "image" ? key : null,
    };
  };
}
