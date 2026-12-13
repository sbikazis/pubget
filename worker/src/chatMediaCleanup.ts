import type { R2Bucket } from "@cloudflare/workers-types";
import { createFirestoreGateway, FieldValue } from "./firestoreGateway";

export interface ChatMediaCleanupEnv {
  FIREBASE_PROJECT_ID: string;
  FIRESTORE_SERVICE_ACCOUNT_EMAIL: string;
  FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: string;
  MEDIA_BUCKET: R2Bucket;
}

type CleanupJob = {
  scopeType?: string;
  scopeId?: string;
  mediaId?: string;
  keys?: unknown[];
  attempts?: number;
};

function safeCleanupKeys(job: CleanupJob): string[] {
  if ((job.scopeType !== "groups" && job.scopeType !== "privateChats") ||
      typeof job.scopeId !== "string" || !job.scopeId ||
      typeof job.mediaId !== "string" || !job.mediaId ||
      !Array.isArray(job.keys)) return [];
  const prefix = `${job.scopeType}/${job.scopeId}/`;
  return [...new Set(job.keys.filter((key): key is string =>
    typeof key === "string" &&
    key.startsWith(prefix) &&
    key.length > prefix.length &&
    key.length <= 1024 &&
    !key.includes("..") &&
    !key.includes("//")
  ))];
}

export async function processChatMediaCleanupBatch({
  db,
  bucket,
  batchSize = 25,
}: {
  db: any;
  bucket: R2Bucket;
  batchSize?: number;
}) {
  const snapshot = await db.collection("chatMediaCleanup")
    .where("status", "==", "pending")
    .limit(batchSize)
    .get();
  let cleaned = 0;
  let retried = 0;

  for (const jobSnapshot of snapshot.docs) {
    const job = (jobSnapshot.data() ?? {}) as CleanupJob;
    try {
      if ((job.scopeType !== "groups" && job.scopeType !== "privateChats") ||
          typeof job.scopeId !== "string" || typeof job.mediaId !== "string") {
        throw new Error("CHAT_MEDIA_CLEANUP_INVALID_JOB");
      }

      // R2 delete is idempotent. If Firestore fails after this point, the
      // pending outbox item is retried and the same keys can safely be deleted.
      for (const key of safeCleanupKeys(job)) {
        await bucket.delete(key);
      }
      await db.collection(job.scopeType).doc(job.scopeId)
        .collection("media").doc(job.mediaId).delete();
      await jobSnapshot.ref.delete();
      cleaned += 1;
    } catch (error) {
      retried += 1;
      const attempts = Number.isSafeInteger(job.attempts) ? Number(job.attempts) + 1 : 1;
      try {
        await jobSnapshot.ref.update({
          attempts,
          lastAttemptAt: FieldValue.serverTimestamp(),
          lastError: String(error).slice(0, 240),
        });
      } catch (updateError) {
        // Leave the existing pending record untouched; the next cron tick
        // retries it. Logging preserves the diagnostic without losing work.
        console.error("Chat media cleanup retry state update failed", updateError);
      }
    }
  }

  return { scanned: snapshot.docs.length, cleaned, retried };
}

export async function runChatMediaCleanupBatch(env: ChatMediaCleanupEnv) {
  const db = await createFirestoreGateway(env);
  return processChatMediaCleanupBatch({ db, bucket: env.MEDIA_BUCKET, batchSize: 25 });
}
