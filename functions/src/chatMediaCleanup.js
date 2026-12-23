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
  const prefix = \`\${scopeType}/\${scopeId}/\`;
  const candidates = [
    media.originalPath,
    media.mediumPath,
    media.thumbnailPath,
  ];
  // A derivative processor can be writing when the message is deleted. Add
  // its deterministic output names even if Firestore has not recorded them
  // yet, so cleanup cannot finish before a late thumbnail/medium is removed.
  if (typeof media.originalPath === "string" &&
      media.originalPath.startsWith(prefix)) {
    const parts = media.originalPath.split("/");
    const file = parts[3] || "";
    if (parts.length === 4 &&
        /^[A-Za-z0-9_-]{1,128}$/.test(parts[2]) &&
        /^[A-Za-z0-9_-]{1,80}\\.(?:jpg|jpeg|png|webp|gif|mp4|webm|mov|mp3|aac|ogg|m4a)$/.test(file)) {
      const stem = file.replace(/\\.[^.]+$/, "");
      const base = \`\${parts[0]}/\${parts[1]}/\${parts[2]}/\${stem}\`;
      candidates.push(\`\${base}_thumb.jpg\`, \`\${base}_medium.jpg\`);
    }
  }
  const keys = [...new Set(candidates.filter((key) =>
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
