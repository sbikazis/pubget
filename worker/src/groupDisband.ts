/**
 * Group disband/rollback callable migrated from Firebase Functions.
 *
 * A durable top-level job record survives partial recursive deletion. The
 * staged cleanup removes R2 and legacy Firebase Storage media, notifications,
 * and the Firestore tree. Founder retries and the scheduled recovery worker
 * resume interrupted stages without replaying completed destructive work.
 */

const MAX_FAREWELL_LENGTH = 500;
const ROLLBACK_MAX_AGE_MS = 30 * 60 * 1000;
const CLEANUP_COLLECTION = "groupDisbandJobs";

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

function accountIsRestricted(value: Record<string, unknown> | null | undefined): boolean {
  if (!value || value.moderationState !== "restricted") return false;
  const expiry = value.restrictedUntil as any;
  const expiryMs = expiry && typeof expiry.toMillis === "function"
    ? expiry.toMillis()
    : expiry instanceof Date ? expiry.getTime()
      : typeof expiry === "number" ? expiry : NaN;
  return !Number.isFinite(expiryMs) || expiryMs > Date.now();
}

async function deleteR2Prefix(bucket: R2Bucket | undefined, prefix: string) {
  if (!bucket) throw new Error("R2 group media cleanup is not configured.");
  let cursor: string | undefined;
  do {
    const page = await bucket.list({ prefix, cursor, limit: 1000 });
    const keys = page.objects.map((object) => object.key);
    if (keys.length > 0) await bucket.delete(keys);
    cursor = page.listComplete ? undefined : page.cursor;
  } while (cursor);
}

export async function cleanupLinkedRecords(db: any, groupId: string, FieldValue: any) {
  // Single-group events belong to the deleted group and their full event tree
  // (participants, responses, comments, reactions and reports) is removed.
  const singleGroupEvents = await db.collection("events")
    .where("groupId", "==", groupId).get();
  for (const event of singleGroupEvents.docs) {
    await db.recursiveDelete(event.ref.path);
  }

  // Multi-group events survive for their remaining target groups. If the
  // deleted group was the final target, remove the event tree instead of
  // leaving an event whose only audience no longer exists.
  const multiGroupEvents = await db.collection("events")
    .where("groupIds", "array-contains", groupId).get();
  for (const event of multiGroupEvents.docs) {
    const data = event.data() || {};
    const remaining = Array.isArray(data.groupIds)
      ? data.groupIds.filter((id: unknown) => id !== groupId)
      : [];
    if (remaining.length === 0) {
      await db.recursiveDelete(event.ref.path);
    } else if (remaining.length === 1) {
      await event.ref.update({
        scope: "group",
        groupId: remaining[0],
        groupIds: [],
        updatedAt: FieldValue.serverTimestamp(),
      });
    } else {
      await event.ref.update({
        scope: "multiGroup",
        groupId: null,
        groupIds: remaining,
        updatedAt: FieldValue.serverTimestamp(),
      });
    }
  }

  // Live and completed game documents are group-scoped runtime state. The
  // separate game_history collection is intentionally retained as history.
  const games = await db.collection("games").where("groupId", "==", groupId).get();
  for (const game of games.docs) {
    await db.recursiveDelete(game.ref.path);
  }

  // Mafia games are stored outside the group subtree. Leaving them behind
  // would expose stale lobbies and game state after the owning group is gone.
  const mafiaGames = await db.collection("mafia_games")
    .where("groupId", "==", groupId).get();
  for (const game of mafiaGames.docs) {
    await db.recursiveDelete(game.ref.path);
  }

  // Group creation idempotency locks live under users/{uid}, outside the
  // group tree. Remove locks that point to this group so a later create retry
  // cannot resolve to a deleted group id.
  const creationLocks = await db.collectionGroup("groupCreateKeys")
    .where("groupId", "==", groupId).get();
  for (const lock of creationLocks.docs) {
    await db.recursiveDelete(lock.ref.path);
  }

  // Notifications created by notificationBuilder use targetId (not
  // groupId) for their group reference. Legacy notifications may still carry
  // groupId, so sweep both shapes and deduplicate by document path.
  const [byGroupId, byTargetId] = await Promise.all([
    db.collectionGroup("notifications").where("groupId", "==", groupId).get(),
    db.collectionGroup("notifications").where("targetId", "==", groupId).get(),
  ]);
  const groupTargetTypes = new Set([
    "group_message",
    "join_request",
    "request_accepted",
  ]);
  const staleNotifications = new Map<string, any>();
  for (const notification of byGroupId.docs) {
    if ((notification.data() || {}).type === "group_disbanded") continue;
    staleNotifications.set(notification.ref.path, notification);
  }
  for (const notification of byTargetId.docs) {
    const type = (notification.data() || {}).type;
    if (!groupTargetTypes.has(type)) continue;
    staleNotifications.set(notification.ref.path, notification);
  }
  for (const notification of staleNotifications.values()) {
    await db.recursiveDelete(notification.ref.path);
  }
}

export function createGroupDisband({
  db,
  FieldValue,
  HttpsError,
  bucket,
  legacyStorage,
}: {
  db: any;
  FieldValue: any;
  HttpsError: HttpsErrorLike;
  bucket?: R2Bucket;
  legacyStorage?: { deletePrefix: (prefix: string) => Promise<void> };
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
    const jobRef = db.collection(CLEANUP_COLLECTION).doc(groupId);
    let groupData: Record<string, unknown>;
    let jobData: Record<string, unknown> | null;

    try {
      const result = await db.runTransaction(async (transaction: any) => {
        const [groupSnap, jobSnap, accountSnap] = await Promise.all([
          transaction.get(groupRef),
          transaction.get(jobRef),
          transaction.get(db.collection("users").doc(uid)),
        ]);
        const savedJob = jobSnap.exists ? jobSnap.data() || {} : null;

        if (!groupSnap.exists) {
          if (!savedJob) return null;
          if (savedJob.founderId !== uid || savedJob.mode !== mode) {
            throw new HttpsError("permission-denied", "Only the original founder may resume this cleanup.");
          }
          return { group: (savedJob.groupData || {}) as Record<string, unknown>, job: savedJob };
        }

        const current = groupSnap.data() || {};
        const founderId = current.founderId || current.ownerId;
        if (founderId !== uid) {
          throw new HttpsError("permission-denied", "Only the group founder may remove this group.");
        }
        // Once deletionPending is committed, retries must remain possible even
        // if the founder is later restricted; the durable cleanup job owns recovery.
        if (current.deletionPending !== true &&
            accountIsRestricted(accountSnap.exists ? accountSnap.data() || {} : null)) {
          throw new HttpsError("permission-denied", "This account is currently restricted.");
        }
        if (current.deletionPending === true &&
            (current.deletionRequestedBy !== uid || current.deletionMode !== mode)) {
          throw new HttpsError("failed-precondition", "Group deletion is already in progress.");
        }
        if (savedJob && (savedJob.founderId !== uid || savedJob.mode !== mode)) {
          throw new HttpsError("failed-precondition", "A different cleanup job already owns this group.");
        }
        if (!savedJob && mode === "rollback" && current.deletionPending !== true) {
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
        return { group: current, job: savedJob };
      });
      if (result === null) return { ok: true, alreadyDeleted: true };
      groupData = result.group;
      jobData = result.job;
    } catch (error) {
      if (error instanceof HttpsError) throw error;
      console.error("group_disband stage=mark_failed", { groupId, mode, uid, error });
      throw new HttpsError("internal", "Group cleanup could not be marked. Please retry.");
    }

    const founderId = (groupData.founderId || groupData.ownerId || uid) as string;
    const resumed = jobData !== null;
    try {
      if (!jobData) {
        const membersSnap = await groupRef.collection("members").get();
        const memberIds = membersSnap.docs
          .map((member: { id: string }) => member.id)
          .filter(validId);
        jobData = {
          groupId,
          founderId,
          mode,
          groupData: {
            founderId,
            ownerId: groupData.ownerId || null,
            name: displayText(groupData.name, "مجموعة"),
          },
          memberIds,
          stage: "snapshotted",
          createdAt: FieldValue.serverTimestamp(),
          updatedAt: FieldValue.serverTimestamp(),
          attempts: 0,
        };
        await jobRef.set(jobData);
        console.info("group_disband stage=snapshotted", { groupId, mode, memberCount: memberIds.length });
      }

      const memberIds = Array.isArray(jobData.memberIds)
        ? jobData.memberIds.filter(validId)
        : [];
      const stages = [
        "snapshotted",
        "r2_deleted",
        "legacy_storage_deleted",
        "linked_records_cleaned",
        "notifications_written",
        "complete",
      ];
      let stageIndex = stages.indexOf(String(jobData.stage || "snapshotted"));
      if (stageIndex < 0) stageIndex = 0;

      const saveStage = async (stage: string) => {
        await jobRef.set({
          stage,
          updatedAt: FieldValue.serverTimestamp(),
          lastError: FieldValue.delete ? FieldValue.delete() : null,
        }, { merge: true });
        console.info("group_disband stage=" + stage, { groupId, mode });
      };

      if (stageIndex < 1) {
        await deleteR2Prefix(bucket, `groups/${groupId}/`);
        await saveStage("r2_deleted");
        stageIndex = 1;
      }

      if (stageIndex < 2) {
        if (!legacyStorage) {
          throw new Error("Legacy Firebase Storage cleanup is not configured.");
        }
        await legacyStorage.deletePrefix(`groups/${groupId}/`);
        await saveStage("legacy_storage_deleted");
        stageIndex = 2;
      }

      if (stageIndex < 3) {
        await cleanupLinkedRecords(db, groupId, FieldValue);
        await saveStage("linked_records_cleaned");
        stageIndex = 3;
      }

      if (mode === "disband" && stageIndex < 4) {
        const groupName = displayText(groupData.name, "مجموعة");
        const farewell = typeof data.farewellMessage === "string"
          ? data.farewellMessage.trim()
          : "";
        const body = (farewell || `تم تفكيك مجموعة "${groupName}".`).slice(0, 1000);
        for (const memberId of memberIds) {
          if (memberId === founderId) continue;
          // Create each stable notification independently. This also repairs
          // partial notification sets left by the older bulk-writer path:
          // existing recipients are preserved while missing ones are added.
          const userRef = db.collection("users").doc(memberId);
          const notificationRef = userRef.collection("notifications")
            .doc(`group_disbanded_${groupId}`);
          // The deterministic notification ID and counter update share one
          // transaction, so resumed cleanup cannot double-increment unread.
          await db.runTransaction(async (transaction: any) => {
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
                body,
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
        await saveStage("notifications_written");
        stageIndex = 4;
      } else if (mode === "rollback" && stageIndex < 4) {
        await saveStage("notifications_written");
        stageIndex = 4;
      }

      if (stageIndex < 5) {
        await (db as { recursiveDelete: (ref: unknown) => Promise<void> })
          .recursiveDelete(groupRef.path);
        await saveStage("complete");
      }
      return { ok: true, alreadyDeleted: false, resumed };
    } catch (error) {
      console.error("group_disband cleanup_failed", { groupId, mode, uid, error });
      if (jobData) {
        try {
          await jobRef.set({
            attempts: FieldValue.increment ? FieldValue.increment(1) : 1,
            lastError: String(error).slice(0, 500),
            updatedAt: FieldValue.serverTimestamp(),
          }, { merge: true });
        } catch (jobError) {
          console.error("group_disband job_record_update_failed", { groupId, jobError });
        }
      }
      if (error instanceof HttpsError) throw error;
      throw new HttpsError("internal", "Group cleanup did not complete. Please retry.");
    }
  }

  return { disbandGroup };
}

export async function runGroupDisbandRecoveryBatch({
  db,
  FieldValue,
  HttpsError,
  bucket,
  legacyStorage,
  batchSize = 10,
}: {
  db: any;
  FieldValue: any;
  HttpsError: HttpsErrorLike;
  bucket?: R2Bucket;
  legacyStorage?: { deletePrefix: (prefix: string) => Promise<void> };
  batchSize?: number;
}) {
  const limit = Math.max(1, Math.min(25, batchSize));
  const pending = await db.collection(CLEANUP_COLLECTION)
    .where("stage", "!=", "complete")
    .limit(limit)
    .get();
  const pendingGroups = await db.collection("groups")
    .where("deletionPending", "==", true)
    .limit(limit)
    .get();
  const service = createGroupDisband({ db, FieldValue, HttpsError, bucket, legacyStorage });
  let resumed = 0;
  let failed = 0;
  const processed = new Set<string>();
  for (const job of pending.docs) {
    processed.add(job.id);
    const data = job.data() || {};
    if (!validId(job.id) || !validId(data.founderId) ||
        (data.mode !== "disband" && data.mode !== "rollback")) {
      failed += 1;
      console.error("group_disband recovery_invalid_job", { jobId: job.id });
      continue;
    }
    try {
      await service.disbandGroup({
        auth: { uid: data.founderId },
        data: { groupId: job.id, mode: data.mode },
      });
      resumed += 1;
    } catch (error) {
      failed += 1;
      console.error("group_disband recovery_attempt_failed", {
        groupId: job.id,
        error,
      });
    }
  }

  // Recover the narrow crash window after deletionPending is committed but
  // before the durable job snapshot is written. Such groups have no job row,
  // so scanning jobs alone would leave them blocked forever.
  for (const group of pendingGroups.docs) {
    if (processed.has(group.id)) continue;
    const job = await db.collection(CLEANUP_COLLECTION).doc(group.id).get();
    if (job.exists) continue;
    const data = group.data() || {};
    const founderId = data.deletionRequestedBy || data.founderId || data.ownerId;
    const mode = data.deletionMode;
    if (!validId(group.id) || !validId(founderId) ||
        (mode !== "disband" && mode !== "rollback")) {
      failed += 1;
      console.error("group_disband recovery_orphan_marker_invalid", { groupId: group.id });
      continue;
    }
    try {
      await service.disbandGroup({
        auth: { uid: founderId },
        data: { groupId: group.id, mode },
      });
      resumed += 1;
    } catch (error) {
      failed += 1;
      console.error("group_disband recovery_orphan_marker_failed", {
        groupId: group.id,
        error,
      });
    }
  }
  return {
    scanned: pending.docs.length + pendingGroups.docs.length,
    resumed,
    failed,
  };
}
