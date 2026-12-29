import { describe, expect, it, vi } from "vitest";
import { cleanupLinkedRecords, createGroupDisband, runGroupDisbandRecoveryBatch } from "./groupDisband";

function harness() {
  const groupData: Record<string, unknown> = {
    founderId: "founder-1",
    name: "Anime Club",
    membersCount: 2,
    deletionPending: false,
  };
  const jobs = new Map<string, Record<string, unknown>>();
  const notifications: Record<string, unknown>[] = [];
  const unreadCounters = new Map<string, number>();
  const r2Deletes: string[] = [];
  const legacyDeletes: string[] = [];
  const legacyStorage = {
    deletePrefix: vi.fn(async (prefix: string) => { legacyDeletes.push(prefix); }),
  };
  let recursiveDeleteCalls = 0;
  let failRecursiveDelete = true;
  let failNotificationCheckpoint = false;

  const groupRef: any = {
    path: "groups/group-1",
    get: async () => ({ exists: !!Object.keys(groupData).length, data: () => groupData }),
    collection: (name: string) => ({
      get: async () => name === "members"
        ? { docs: [{ id: "founder-1" }, { id: "member-2" }] }
        : { docs: [] },
    }),
  };
  const jobRef: any = {
    get: async () => ({
      exists: jobs.has("group-1"),
      data: () => jobs.get("group-1"),
    }),
    set: async (value: Record<string, unknown>, options?: { merge?: boolean }) => {
      if (value.stage === "notifications_written" && failNotificationCheckpoint) {
        failNotificationCheckpoint = false;
        throw new Error("simulated lost stage checkpoint");
      }
      const previous = jobs.get("group-1") || {};
      jobs.set("group-1", options?.merge ? { ...previous, ...value } : value);
    },
  };
  const db: any = {
    collectionGroup: () => ({
      where: () => ({ get: async () => ({ docs: [] }) }),
    }),
    collection: (name: string) => ({
      where: (field: string, operator: string, value: unknown) => ({
        // Linked-record cleanup queries are unbounded here; recovery scans
        // below use limit(). Both query shapes must be represented.
        get: async () => ({ docs: [] }),
        limit: (count: number) => ({
          get: async () => {
            const docs = name === "groupDisbandJobs"
              ? Array.from(jobs.entries())
                .filter(([, data]) => field === "stage" && operator === "!=" && data.stage !== value)
                .slice(0, count)
                .map(([id, data]) => ({ id, data: () => data }))
              : name === "groups" && field === "deletionPending" && operator === "==" &&
                groupData.deletionPending === value
                ? [{ id: "group-1", data: () => ({ ...groupData }) }]
                : [];
            return { docs, size: docs.length };
          },
        }),
      }),
      doc: (id: string) => {
        if (name === "groups" && id === "group-1") return groupRef;
        if (name === "groupDisbandJobs" && id === "group-1") return jobRef;
        return {
          userId: id,
          collection: () => ({
            doc: (notificationId: string) => ({
              notificationId,
              create: async (value: Record<string, unknown>) => {
                if (notifications.some((item) => item.notificationId === notificationId)) {
                  const error = new Error("ALREADY_EXISTS") as Error & { code: number };
                  error.code = 6;
                  throw error;
                }
                notifications.push({ ...value, notificationId });
              },
              set: async (value: Record<string, unknown>) => { notifications.push(value); },
            }),
          }),
        };
      },
    }),
    runTransaction: async (callback: (transaction: any) => Promise<unknown>) =>
      callback({
        get: async (ref: any) => {
          if (ref === groupRef) {
            return { exists: !!Object.keys(groupData).length, data: () => ({ ...groupData }) };
          }
          if (ref?.notificationId) {
            const found = notifications.find((item) =>
              item.notificationId === ref.notificationId);
            return { exists: !!found, data: () => found };
          }
          return { exists: jobs.has("group-1"), data: () => jobs.get("group-1") };
        },
        create: (ref: any, value: Record<string, unknown>) => {
          notifications.push({ ...value, notificationId: ref.notificationId });
        },
        set: (ref: any, value: Record<string, unknown>) => {
          if (ref?.userId && typeof value.unreadNotificationsCount === "number") {
            unreadCounters.set(ref.userId,
              (unreadCounters.get(ref.userId) || 0) + value.unreadNotificationsCount);
          }
        },
        update: (_ref: any, value: Record<string, unknown>) => Object.assign(groupData, value),
      }),
    batch: () => {
      const writes: Array<() => Promise<void>> = [];
      return {
        create: (ref: any, value: Record<string, unknown>) => {
          writes.push(async () => {
            if (notifications.some((item) => item.notificationId === ref.notificationId)) {
              const error = new Error("ALREADY_EXISTS") as Error & { code: number };
              error.code = 6;
              throw error;
            }
            notifications.push({ ...value, notificationId: ref.notificationId });
          });
        },
        commit: async () => { for (const write of writes) await write(); },
      };
    },
    recursiveDelete: async () => {
      recursiveDeleteCalls += 1;
      if (failRecursiveDelete) {
        failRecursiveDelete = false;
        // Simulate Firestore removing the group root before the cleanup
        // response is lost. The durable job must still authorize the retry.
        Object.keys(groupData).forEach((key) => delete groupData[key]);
        throw new Error("simulated partial recursive-delete failure");
      }
      Object.keys(groupData).forEach((key) => delete groupData[key]);
    },
  };
  const FieldValue = {
    serverTimestamp: () => "server-time",
    delete: () => "delete-field",
    increment: (amount: number) => amount,
  };
  const bucket = {
    list: vi.fn(async () => ({
      objects: [{ key: "groups/group-1/cover.jpg" }],
      listComplete: true,
    })),
    delete: vi.fn(async (keys: string[]) => { r2Deletes.push(...keys); }),
  };

  return {
    db,
    FieldValue,
    bucket,
    jobs,
    notifications,
    unreadCounters,
    markDeletionPending(mode = "disband", createdAt?: Date) {
      groupData.deletionPending = true;
      groupData.deletionRequestedBy = "founder-1";
      groupData.deletionMode = mode;
      if (createdAt) groupData.createdAt = createdAt;
    },
    r2Deletes,
    legacyDeletes,
    legacyStorage,
    failNotificationCheckpoint() { failNotificationCheckpoint = true; },
    allowRecursiveDelete() { failRecursiveDelete = false; },
    get recursiveDeleteCalls() { return recursiveDeleteCalls; },
    service: createGroupDisband({
      db,
      FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      bucket: bucket as any,
      legacyStorage,
    }),
  };
}

describe("group disband linked records", () => {
  it("removes single-group events and games while retaining multi-group events for remaining groups", async () => {
    const deleted: string[] = [];
    const updates: Array<{ path: string; data: Record<string, unknown> }> = [];
    const single = {
      id: "single",
      ref: {
        path: "events/single",
      },
    };
    const multi = {
      id: "multi",
      ref: {
        path: "events/multi",
        update: async (data: Record<string, unknown>) => {
          updates.push({ path: "events/multi", data });
        },
      },
      data: () => ({ groupIds: ["group-1", "group-2"] }),
    };
    const finalTarget = {
      id: "final",
      ref: { path: "events/final" },
      data: () => ({ groupIds: ["group-1"] }),
    };
    const game = { id: "game", ref: { path: "games/game" } };
    const mafiaGame = { id: "mafia", ref: { path: "mafia_games/mafia" } };
    const staleNotification = {
      ref: { path: "users/bob/notifications/group-invite" },
      data: () => ({ type: "group_invite" }),
    };
    const creationLock = {
      ref: { path: "users/alice/groupCreateKeys/wizard-1" },
      data: () => ({ groupId: "group-1" }),
    };
    const disbandNotification = {
      ref: { path: "users/bob/notifications/group-disbanded" },
      data: () => ({ type: "group_disbanded", targetId: "group-1" }),
    };
    const targetIdNotification = {
      ref: { path: "users/alice/notifications/group-message" },
      data: () => ({ type: "group_message", targetId: "group-1" }),
    };
    const unrelatedTargetIdNotification = {
      ref: { path: "users/alice/notifications/friend-request" },
      data: () => ({ type: "friend_request", targetId: "group-1" }),
    };
    const db: any = {
      collectionGroup: (name: string) => ({
        where: (field: string) => ({
          get: async () => ({
            docs: name === "groupCreateKeys"
              ? [creationLock]
              : field === "targetId"
                ? [targetIdNotification, unrelatedTargetIdNotification, disbandNotification]
                : [staleNotification, disbandNotification],
          }),
        }),
      }),
      collection: (name: string) => ({
        where: (field: string, operator: string, value: unknown) => ({
          get: async () => ({
            docs: name === "events" && field === "groupId" && operator === "==" && value === "group-1"
              ? [single]
              : name === "events" && field === "groupIds" && operator === "array-contains" && value === "group-1"
                ? [multi, finalTarget]
                : name === "games" && field === "groupId" && operator === "==" && value === "group-1"
                  ? [game]
                  : name === "mafia_games" && field === "groupId" && operator === "==" && value === "group-1"
                    ? [mafiaGame]
                    : [],
          }),
        }),
      }),
      recursiveDelete: async (path: string) => { deleted.push(path); },
    };

    await cleanupLinkedRecords(db, "group-1", {
      serverTimestamp: () => "server-time",
    });

    expect(deleted).toEqual([
      "events/single",
      "events/final",
      "games/game",
      "mafia_games/mafia",
      "users/alice/groupCreateKeys/wizard-1",
      "users/bob/notifications/group-invite",
      "users/alice/notifications/group-message",
    ]);
    expect(updates).toEqual([{
      path: "events/multi",
      data: {
        scope: "group",
        groupId: "group-2",
        groupIds: [],
        updatedAt: "server-time",
      },
    }]);
  });
});

describe("group disband cleanup recovery", () => {
  it("fails closed instead of deleting the group when R2 cleanup is unavailable", async () => {
    const fake = harness();
    const service = createGroupDisband({
      db: fake.db,
      FieldValue: fake.FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      legacyStorage: fake.legacyStorage,
    });

    await expect(service.disbandGroup({
      auth: { uid: "founder-1" },
      data: { groupId: "group-1", mode: "disband" },
    })).rejects.toThrow("Group cleanup did not complete. Please retry.");

    expect(fake.jobs.get("group-1")?.stage).toBe("snapshotted");
    expect(fake.recursiveDeleteCalls).toBe(0);
    expect(fake.notifications).toHaveLength(0);
  });

  it("scheduled recovery discovers a deletion marker created before its job snapshot", async () => {
    const fake = harness();
    fake.jobs.clear();
    // Simulate a process crash immediately after the group was blocked but
    // before groupDisbandJobs/{groupId} could be persisted.
    fake.markDeletionPending();

    const first = await runGroupDisbandRecoveryBatch({
      db: fake.db,
      FieldValue: fake.FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      bucket: fake.bucket as any,
      legacyStorage: fake.legacyStorage,
    });
    expect(first).toMatchObject({ scanned: 1, resumed: 0, failed: 1 });
    expect(fake.jobs.get("group-1")?.stage).toBe("notifications_written");

    const second = await runGroupDisbandRecoveryBatch({
      db: fake.db,
      FieldValue: fake.FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      bucket: fake.bucket as any,
      legacyStorage: fake.legacyStorage,
    });
    expect(second).toMatchObject({ scanned: 1, resumed: 1, failed: 0 });
    expect(fake.jobs.get("group-1")?.stage).toBe("complete");
  });

  it("resumes an old rollback after the deletion marker was already committed", async () => {
    const fake = harness();
    fake.markDeletionPending("rollback", new Date(Date.now() - 60 * 60 * 1000));
    fake.allowRecursiveDelete();

    const result = await runGroupDisbandRecoveryBatch({
      db: fake.db,
      FieldValue: fake.FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      bucket: fake.bucket as any,
      legacyStorage: fake.legacyStorage,
    });

    expect(result).toMatchObject({ scanned: 1, resumed: 1, failed: 0 });
    expect(fake.jobs.get("group-1")?.stage).toBe("complete");
    expect(fake.recursiveDeleteCalls).toBe(1);
  });

  it("scheduled recovery resumes a durable cleanup after the founder leaves", async () => {
    const fake = harness();
    fake.jobs.set("group-1", {
      groupId: "group-1",
      founderId: "founder-1",
      mode: "disband",
      groupData: { founderId: "founder-1", name: "Anime Club" },
      memberIds: ["founder-1", "member-2"],
      stage: "notifications_written",
      attempts: 0,
    });

    const first = await runGroupDisbandRecoveryBatch({
      db: fake.db,
      FieldValue: fake.FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      bucket: fake.bucket as any,
      legacyStorage: fake.legacyStorage,
    });
    expect(first).toMatchObject({ scanned: 1, resumed: 0, failed: 1 });

    const second = await runGroupDisbandRecoveryBatch({
      db: fake.db,
      FieldValue: fake.FieldValue,
      HttpsError: class extends Error {
        constructor(public code: string, message: string) { super(message); }
      },
      bucket: fake.bucket as any,
      legacyStorage: fake.legacyStorage,
    });
    expect(second).toMatchObject({ scanned: 1, resumed: 1, failed: 0 });
    expect(fake.jobs.get("group-1")?.stage).toBe("complete");
  });

  it("does not overwrite a notification when the batch commits but its stage checkpoint is lost", async () => {
    const fake = harness();
    const request = {
      auth: { uid: "founder-1" },
      data: { groupId: "group-1", mode: "disband" },
    };
    fake.failNotificationCheckpoint();

    await expect(fake.service.disbandGroup(request)).rejects.toThrow(
      "Group cleanup did not complete. Please retry.",
    );
    expect(fake.jobs.get("group-1")?.stage).toBe("linked_records_cleaned");
    expect(fake.notifications).toHaveLength(1);

    fake.notifications[0].readAt = "already-read";
    fake.allowRecursiveDelete();
    const resumed = await fake.service.disbandGroup(request);
    expect(resumed).toMatchObject({ ok: true, resumed: true });
    expect(fake.notifications).toHaveLength(1);
    expect(fake.notifications[0].readAt).toBe("already-read");
    expect(fake.jobs.get("group-1")?.stage).toBe("complete");
  });

  it("resumes from the persisted stage without repeating completed R2 and notification work", async () => {
    const fake = harness();
    const request = {
      auth: { uid: "founder-1" },
      data: { groupId: "group-1", mode: "disband" },
    };

    await expect(fake.service.disbandGroup(request)).rejects.toThrow(
      "Group cleanup did not complete. Please retry.",
    );
    expect(fake.jobs.get("group-1")?.stage).toBe("notifications_written");
    expect(fake.jobs.get("group-1")?.attempts).toBe(1);
    expect(fake.r2Deletes).toEqual(["groups/group-1/cover.jpg"]);
    expect(fake.legacyDeletes).toEqual(["groups/group-1/"]);
    expect(fake.notifications).toHaveLength(1);
    expect(fake.notifications[0]).toMatchObject({
      type: "group_disbanded",
      targetId: "group-1",
      destination: "/groups",
      readAt: null,
    });
    expect(fake.unreadCounters.get("member-2")).toBe(1);

    const resumed = await fake.service.disbandGroup(request);
    expect(resumed).toMatchObject({ ok: true, alreadyDeleted: false, resumed: true });
    expect(fake.r2Deletes).toEqual(["groups/group-1/cover.jpg"]);
    expect(fake.legacyDeletes).toEqual(["groups/group-1/"]);
    expect(fake.notifications).toHaveLength(1);
    expect(fake.unreadCounters.get("member-2")).toBe(1);
    expect(fake.recursiveDeleteCalls).toBe(2);
    expect(fake.jobs.get("group-1")?.stage).toBe("complete");
  });
});
