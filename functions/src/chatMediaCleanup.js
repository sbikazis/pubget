"use strict";

/**
 * Queue R2 cleanup in the same Firestore transaction that tombstones a chat
 * message. The scheduled Worker retries this durable outbox until every
 * object and its metadata document have been removed.
 */
function queueChatMediaCleanup({
  transaction,
  db,
  FieldValue,
  scopeType,
  scopeId,
  mediaId,
  media,
}) {
  if (!media || !mediaId) return false;
  if (scopeType !== "groups" && scopeType !== "privateChats") {
    throw new Error("CHAT_MEDIA_CLEANUP_INVALID_SCOPE");
  }
  const prefix = `${scopeType}/${scopeId}/`;
  const keys = [...new Set([
    media.originalPath,
    media.mediumPath,
    media.thumbnailPath,
  ].filter((key) =>
    typeof key === "string" &&
    key.length > prefix.length &&
    key.length <= 1024 &&
    key.startsWith(prefix) &&
    !key.includes("..") &&
    !key.includes("//")
  ))];

  const jobId = `${scopeType}_${encodeURIComponent(scopeId)}_${mediaId}`;
  const mediaRef = db.collection(scopeType).doc(scopeId)
    .collection("media").doc(mediaId);
  transaction.update(mediaRef, {
    status: "deleting",
    deletionRequestedAt: FieldValue.serverTimestamp(),
  });
  transaction.set(db.collection("chatMediaCleanup").doc(jobId), {
    scopeType,
    scopeId,
    mediaId,
    keys,
    status: "pending",
    attempts: 0,
    requestedAt: FieldValue.serverTimestamp(),
  }, { merge: true });
  return true;
}

module.exports = { queueChatMediaCleanup };
