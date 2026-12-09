/**
 * Group disband/rollback callable migrated from Firebase Functions.
 *
 * The founder marker is committed in a transaction, then R2 objects and the
 * Firestore document tree are removed. A retry by the same founder and mode
 * resumes an interrupted cleanup; legacy Firebase Storage objects are outside
 * this billing-free Worker's reach because that API requires an Admin SDK.
 */

const MAX_FAREWELL_LENGTH = 500;
const ROLLBACK_MAX_AGE_MS = 30 * 60 * 1000;

type HttpsErrorLike = new (code: string, message: string) => Error;

function validId(value: unknown): value is string {
  return typeof value === "string" && value.length > 0 && value.length <= 128;
}

function callableString(value: unknown, maxLength: number): value is string {
  return typeof value === "string" && value.trim().length > 0 &&
    value.trim().length <= maxLength;
}

function displayText(value: unknown, fallback: string, limit = 80): string {
  return typeof value === "string" && value.trim()
    ? value.trim().slice(0, limit)
    : fallback;
}

function createdAtMillis(value: unknown): number {
  if (value && typeof (value as { toDate?: unknown }).toDate === "function") {
    return (value as { toDate: () => Date }).toDate().getTime();
  }
  if (value instanceof Date) return value.getTime();
  return NaN;
}

async function deleteR2Prefix(bucket: R2Bucket | undefined, prefix: string) {
  if (!bucket) return;
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix, cursor, limit: 1000 });
    const keys = page.objects.map((object) => object.key);
    if (keys.length > 0) await bucket.delete(keys);
    cursor = page.listComplete ? undefined : page.cursor;
  } while (cursor);
}

export function createGroupDisband({
  db,
  FieldValue,
  HttpsError,
  bucket,
}: {
  db: any;
  FieldValue: any;
  HttpsError: HttpsErrorLike;
  bucket?: R2Bucket;
}) {
  async function disbandGroup(request: {
    auth?: { uid?: string };
    data?: Record<string, unknown>;
  }) {
    if (!request.auth?.uid) {
      throw new HttpsError("unauthenticated", "Authentication is required.");
    }
    const data = request.data ?? {};
    if (!callableString(data.groupId, 128)) {
      throw new HttpsError(
        "invalid-argument",
        "groupId must be a non-empty string of at most 128 characters.",
      );
    }
    if (data.mode !== "disband" && data.mode !== "rollback") {
      throw new HttpsError("invalid-argument", "mode must be disband or rollback.");
    }
    if (data.farewellMessage !== undefined &&
        (typeof data.farewellMessage !== "string" ||
         data.farewellMessage.trim().length > MAX_FAREWELL_LENGTH)) {
      throw new HttpsError(
        "invalid-argument",
        "farewellMessage must be at most 500 characters.",
      );
    }

    const groupId = (data.groupId as string).trim();
    const mode = data.mode;
    const uid = request.auth.uid;
    const groupRef = db.collection("groups").doc(groupId);
    let groupData: Record<string, unknown>;

    try {
      const result = await db.runTransaction(async (transaction: any) => {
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
      if (result === null) return { ok: true, alreadyDeleted: true };
      groupData = result;
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      throw new HttpsError("internal", "Group cleanup could not be marked. Please retry.");
    }

    try {
      const membersSnap = await groupRef.collection("members").get();
      const memberIds = membersSnap.docs
        .map((member: { id: string }) => member.id)
        .filter(validId);
      const founderId = groupData.founderId || groupData.ownerId;

      await deleteR2Prefix(bucket, `groups/${groupId}/`);

      if (mode === "disband") {
        const groupName = displayText(groupData.name, "مجموعة");
        const farewell = typeof data.farewellMessage === "string"
          ? data.farewellMessage.trim()
          : "";
        const body = (farewell || `تم تفكيك مجموعة "${groupName}".`).slice(0, 1000);
        const batch = db.batch();
        for (const memberId of memberIds) {
          if (memberId === founderId) continue;
          // A stable ID keeps retries safe if notification writing succeeded
          // before a later recursive delete failure.
          batch.set(
            db.collection("users").doc(memberId).collection("notifications")
              .doc(`group_disbanded_${groupId}`),
            {
              title: "تم تفكيك المجموعة",
              body,
              type: "group_disbanded",
              refId: groupId,
              senderId: founderId,
              commentId: null,
              createdAt: FieldValue.serverTimestamp(),
              isRead: false,
            },
          );
        }
        await batch.commit();
      }

      await (db as { recursiveDelete: (ref: unknown) => Promise<void> })
        .recursiveDelete(groupRef);
      return { ok: true, alreadyDeleted: false };
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      throw new HttpsError("internal", "Group cleanup did not complete. Please retry.");
    }
  }

  return { disbandGroup };
}
