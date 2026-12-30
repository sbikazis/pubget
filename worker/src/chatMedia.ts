import cleanupModule from "../../functions/src/chatMediaCleanup.js";

const { queueChatMediaCleanup } = cleanupModule as any;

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
  file: 25 * 1024 * 1024,
};

const ALLOWED_TYPES: Record<string, Set<string>> = {
  image: new Set(["image/jpeg", "image/png", "image/webp", "image/gif"]),
  gif: new Set(["image/gif"]),
  video: new Set(["video/mp4", "video/webm", "video/quicktime"]),
  audio: new Set(["audio/mpeg", "audio/aac", "audio/ogg", "audio/mp4"]),
  file: new Set(["application/pdf"]),
};

const MEDIA_KIND: Record<string, string> = {
  image: "image",
  gif: "image",
  video: "reels",
  audio: "audio",
  file: "documents",
};

function fail(HttpsError: ChatMediaDependencies["HttpsError"], code: string, message: string): never {
  throw new HttpsError(code, message);
}

function assertAccountActive(snapshot: any, HttpsError: ChatMediaDependencies["HttpsError"]): void {
  const data = snapshot?.exists ? snapshot.data() ?? {} : {};
  if (data.moderationState !== "restricted") return;
  const expiry = data.restrictedUntil;
  const expiryMs = expiry && typeof expiry.toMillis === "function"
    ? expiry.toMillis()
    : expiry instanceof Date ? expiry.getTime()
      : typeof expiry === "number" ? expiry : Number.NaN;
  if (!Number.isFinite(expiryMs) || expiryMs > Date.now()) {
    fail(HttpsError, "permission-denied", "This account is currently restricted.");
  }
}

function privateChatPairId(uid: string, otherUid: string): string {
  const [userA, userB] = [uid, otherUid].sort();
  return `${userA.length}:${userA}${userB.length}:${userB}`;
}

function legacyPairMatches(data: any, uid: string, otherUid: string): boolean {
  const [userA, userB] = [uid, otherUid].sort();
  return data?.userA === userA && data?.userB === userB;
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
    const fileName = data.fileName;
    const storedMediaType = mediaType === "gif" ? "image" : mediaType;

    if ((scopeType !== "groups" && scopeType !== "privateChats") ||
        typeof scopeId !== "string" || !/^[A-Za-z0-9_:-]{1,320}$/.test(scopeId) ||
        typeof mediaId !== "string" || !/^[A-Za-z0-9_-]{1,128}$/.test(mediaId) ||
        typeof key !== "string" || typeof mediaType !== "string" ||
        !Object.hasOwn(ALLOWED_TYPES, mediaType) ||
        (mediaType === "file" && (typeof fileName !== "string" ||
          !fileName.trim() || fileName.length > 128 || /[\\/]/.test(fileName) ||
          !/\.pdf$/i.test(fileName)))) {
      return fail(HttpsError, "invalid-argument", "Chat media details are invalid.");
    }

    if (!bucket) {
      return fail(HttpsError, "unavailable", "Chat media storage is unavailable.");
    }

    const parts = key.split("/");
    const filename = parts[3] ?? "";
    if (parts.length !== 4 || parts[0] !== scopeType ||
        parts[1] !== scopeId || parts[2] !== uid ||
        !/^[A-Za-z0-9_-]{1,80}\.(?:jpg|jpeg|png|webp|gif|mp4|webm|mov|mp3|aac|ogg|m4a|pdf)$/.test(filename)) {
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
      const account = await transaction.get(db.collection("users").doc(uid));
      if (!account.exists) {
        fail(HttpsError, "not-found", "Sender profile no longer exists.");
      }
      assertAccountActive(account, HttpsError);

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

        // Match sendPrivateMessage: media registration must not create ready
        // attachments after a block or a recipient's friends-only policy change.
        const otherUid = participants.find((participant: unknown) =>
          typeof participant === "string" && participant !== uid);
        if (typeof otherUid !== "string" || !otherUid.trim()) {
          fail(HttpsError, "failed-precondition", "Chat participants are invalid.");
        }
        const canonicalId = privateChatPairId(uid, otherUid);
        const legacyId = [uid, otherUid].sort().join("_");
        const [relationship, legacyRelationship, sender, recipient] = await Promise.all([
          transaction.get(db.collection("friendships").doc(canonicalId)),
          transaction.get(db.collection("friendships").doc(legacyId)),
          transaction.get(db.collection("users").doc(uid)),
          transaction.get(db.collection("users").doc(otherUid)),
        ]);
        if (!sender.exists || !recipient.exists) {
          fail(HttpsError, "not-found", "One of the chat profiles no longer exists.");
        }
        const activeRelationship = relationship.exists
          ? relationship
          : legacyRelationship.exists && legacyPairMatches(
            legacyRelationship.data(), uid, otherUid,
          )
            ? legacyRelationship
            : null;
        const relationshipStatus = activeRelationship?.data()?.status ?? null;
        if (relationshipStatus === "blocked") {
          fail(HttpsError, "permission-denied", "Messaging is unavailable for a blocked relationship.");
        }
        const recipientPolicy = recipient.data()?.whoCanMessageMe;
        if (recipientPolicy === "friends" && relationshipStatus !== "accepted") {
          fail(HttpsError, "permission-denied", "This user only accepts messages from Friends.");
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
        fileName: mediaType === "file" ? fileName.trim() : null,
        status: "ready",
        // Original bytes are immediately readable; image/video derivatives
        // are a separate retryable stage and must not gate the original.
        derivativeStatus: storedMediaType === "audio" || mediaType === "file" ? "ready" : "pending",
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


/**
 * Discards a ready attachment only while it is still unreferenced by a
 * committed chat message. The message/media reads and cleanup outbox write
 * share one transaction, preventing a send/discard race from deleting a
 * message's attachment.
 */
export function createChatMediaDiscarder({ db, bucket, FieldValue, HttpsError }: ChatMediaDependencies) {
  return async function discardChatMedia(request: ChatMediaRequest) {
    const uid = request.auth?.uid;
    if (typeof uid !== "string" || !uid.trim()) {
      return fail(HttpsError, "unauthenticated", "Authentication is required.");
    }
    const data = request.data ?? {};
    const scopeType = data.scopeType;
    const scopeId = data.scopeId;
    const mediaId = data.mediaId;
    if ((scopeType !== "groups" && scopeType !== "privateChats") ||
        typeof scopeId !== "string" || !/^[A-Za-z0-9_:-]{1,320}$/.test(scopeId) ||
        typeof mediaId !== "string" || !/^[A-Za-z0-9_-]{1,128}$/.test(mediaId)) {
      return fail(HttpsError, "invalid-argument", "Chat media details are invalid.");
    }

    const parent = db.collection(scopeType).doc(scopeId);
    const messagesQuery = parent.collection("messages").where("mediaId", "==", mediaId);
    const mediaRef = parent.collection("media").doc(mediaId);
    const existingMedia = await mediaRef.get();
    if (!existingMedia.exists) {
      // Registration may fail after the R2 PUT but before Firestore metadata
      // exists. Queue a durable cleanup by the uploader-owned object key so
      // a transient registration failure cannot strand an unreferenced blob.
      const key = data.key;
      if (typeof key !== "string" || !bucket) {
        return { ok: true, mediaId, queued: false };
      }
      const parts = key.split("/");
      const filename = parts[3] ?? "";
      if (parts.length !== 4 || parts[0] !== scopeType ||
          parts[1] !== scopeId || parts[2] !== uid ||
          !/^[A-Za-z0-9_-]{1,80}\.(?:jpg|jpeg|png|webp|gif|mp4|webm|mov|mp3|aac|ogg|m4a|pdf)$/.test(filename)) {
        return fail(HttpsError, "permission-denied", "This media does not belong to you.");
      }
      const object = await bucket.head(key);
      if (!object) return { ok: true, mediaId, queued: false };
      const metadata = object.customMetadata ?? {};
      if (metadata.uploadedBy !== uid || metadata.scopeType !== scopeType ||
          metadata.scopeId !== scopeId) {
        return fail(HttpsError, "permission-denied", "This media does not belong to you.");
      }
      const keys = [key];
      if (/\.(?:jpg|jpeg|png|webp|gif|mp4|webm|mov)$/i.test(filename)) {
        const stem = filename.replace(/\.[^.]+$/, "");
        keys.push(`${parts[0]}/${parts[1]}/${parts[2]}/${stem}_thumb.jpg`);
        if (/\.(?:jpg|jpeg|png|webp|gif)$/i.test(filename)) {
          keys.push(`${parts[0]}/${parts[1]}/${parts[2]}/${stem}_medium.jpg`);
        }
      }
      const jobId = `orphan_${scopeType}_${encodeURIComponent(scopeId)}_${mediaId}`;
      await db.collection("chatMediaCleanup").doc(jobId).set({
        scopeType,
        scopeId,
        mediaId,
        keys: [...new Set(keys)],
        status: "pending",
        attempts: 0,
        requestedAt: FieldValue.serverTimestamp(),
      }, { merge: true });
      return { ok: true, mediaId, queued: true };
    }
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
        if (!member.exists || ban.exists || conversation.data()?.deletionPending === true) {
          fail(HttpsError, "permission-denied", "You cannot discard media in this group.");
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

      // Message document IDs are independent from media IDs. Query the
      // persisted mediaId field so every committed reference is detected.
      // Firestore transaction queries participate in the transaction's
      // serializable read set, preventing a concurrent send from racing discard.
      const [messages, mediaSnapshot] = await Promise.all([
        transaction.get(messagesQuery),
        transaction.get(mediaRef),
      ]);
      if (!messages.empty) {
        fail(HttpsError, "failed-precondition", "This attachment is already referenced by a chat message.");
      }
      if (!mediaSnapshot.exists) return;
      const media = mediaSnapshot.data() ?? {};
      if (media.uploaderId !== uid) {
        fail(HttpsError, "permission-denied", "You can only discard media you uploaded.");
      }
      if (media.status === "deleting") return;
      if (media.status !== "ready") {
        fail(HttpsError, "failed-precondition", "This attachment is not ready to be discarded.");
      }
      queueChatMediaCleanup({
        transaction, db, FieldValue, scopeType, scopeId, mediaId, media,
      });
    });
    return { ok: true, mediaId };
  };
}
