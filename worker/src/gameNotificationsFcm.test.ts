import { describe, expect, test, vi } from "vitest";
import { createWorkerMessaging } from "./fcmMessaging";

const env = {
  FIREBASE_PROJECT_ID: "pubget-aaf27",
  FIRESTORE_SERVICE_ACCOUNT_EMAIL: "worker@pubget-aaf27.iam.gserviceaccount.com",
  FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: "private-key",
};

describe("Worker FCM messaging", () => {
  test("sends each token through FCM v1 with Admin-shaped results", async () => {
    const calls: Array<{ url: string; init: RequestInit }> = [];
    const fetcher = vi.fn(async (url: string, init: RequestInit) => {
      calls.push({ url, init });
      return { ok: true, status: 200, json: async () => ({}) } as Response;
    });
    const messaging = createWorkerMessaging(env, {
      fetcher: fetcher as unknown as typeof fetch,
      getAccessToken: async () => "access-token",
    });

    const result = await messaging.sendEachForMulticast({
      tokens: ["token-a", "token-b"],
      notification: { title: "Mafia", body: "Night started." },
      data: { type: "mafia_night", destination: "/mafia?gameId=g1" },
    });

    expect(result).toMatchObject({ successCount: 2, failureCount: 0 });
    expect(calls).toHaveLength(2);
    expect(calls[0].url).toContain("/v1/projects/pubget-aaf27/messages:send");
    expect(calls[0].init.headers).toMatchObject({
      Authorization: "Bearer access-token",
    });
    const body = JSON.parse(String(calls[0].init.body));
    expect(body.message).toMatchObject({
      token: "token-a",
      notification: { title: "Mafia", body: "Night started." },
      data: { type: "mafia_night", destination: "/mafia?gameId=g1" },
    });
  });

  test("maps an unregistered token so stale FCM docs are removed", async () => {
    const fetcher = vi.fn(async () => ({
      ok: false,
      status: 404,
      json: async () => ({
        error: { status: "NOT_FOUND", message: "registration-token-not-registered" },
      }),
    })) as unknown as typeof fetch;
    const messaging = createWorkerMessaging(env, {
      fetcher,
      getAccessToken: async () => "access-token",
    });

    const result = await messaging.sendEachForMulticast({ tokens: ["stale"] });

    expect(result.successCount).toBe(0);
    expect(result.failureCount).toBe(1);
    expect(result.responses[0].error?.code).toBe(
      "messaging/registration-token-not-registered",
    );
  });

  test("skips FCM entirely when no device token is available", async () => {
    const fetcher = vi.fn(async () => ({ ok: true } as Response));
    const messaging = createWorkerMessaging(env, {
      fetcher: fetcher as unknown as typeof fetch,
      getAccessToken: async () => "access-token",
    });

    const result = await messaging.sendEachForMulticast({ tokens: [] });

    expect(result).toEqual({ successCount: 0, failureCount: 0, responses: [] });
    expect(fetcher).not.toHaveBeenCalled();
  });
});
