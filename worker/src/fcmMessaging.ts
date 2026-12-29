import { getGoogleAccessToken } from "./firebaseAuth";

/**
 * Firebase-Admin-shaped messaging adapter for the Worker. A successful response
 * means FCM accepted the request; it is not a device-delivery receipt. `notificationBuilder`
 * only needs `sendEachForMulticast`, so the rest of the notification contract
 * stays unchanged while pushes travel through FCM HTTP v1.
 */
export interface FcmMessagingEnv {
  FIREBASE_PROJECT_ID: string;
  FIRESTORE_SERVICE_ACCOUNT_EMAIL: string;
  FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: string;
}

type Dependencies = {
  fetcher?: typeof fetch;
  getAccessToken?: (scopes: string[]) => Promise<string>;
};

type MulticastMessage = {
  tokens: string[];
  notification?: { title?: string; body?: string };
  data?: Record<string, string>;
};

type SendResult = {
  success: boolean;
  error?: { code: string; message?: string };
};

const FCM_SCOPE = "https://www.googleapis.com/auth/firebase.messaging";
const DATASTORE_SCOPE = "https://www.googleapis.com/auth/datastore";

export function createWorkerMessaging(
  env: FcmMessagingEnv,
  dependencies: Dependencies = {},
) {
  const fetcher = dependencies.fetcher ?? fetch;

  async function accessToken(): Promise<string> {
    if (dependencies.getAccessToken) {
      return dependencies.getAccessToken([DATASTORE_SCOPE, FCM_SCOPE]);
    }
    if (!env.FIRESTORE_SERVICE_ACCOUNT_EMAIL ||
        !env.FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY) {
      throw new Error("FCM service account is not configured.");
    }
    return getGoogleAccessToken(
      env.FIRESTORE_SERVICE_ACCOUNT_EMAIL,
      env.FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY.replace(/\\n/g, "\n"),
      [DATASTORE_SCOPE, FCM_SCOPE],
      fetcher,
    );
  }

  function errorCode(status: number, detail: string): string {
    if (status === 404 || /unregistered/i.test(detail)) {
      return "messaging/registration-token-not-registered";
    }
    if (status === 400 && /invalid.*token|token.*invalid/i.test(detail)) {
      return "messaging/invalid-registration-token";
    }
    return `messaging/server-${status}`;
  }

  return {
    async sendEachForMulticast(message: MulticastMessage): Promise<{
      successCount: number;
      failureCount: number;
      responses: SendResult[];
    }> {
      const tokens = Array.isArray(message.tokens)
        ? message.tokens.filter(
            (token) => typeof token === "string" &&
              token.length > 0 && token.length <= 4096,
          )
        : [];
      if (tokens.length === 0) {
        return { successCount: 0, failureCount: 0, responses: [] };
      }
      if (!env.FIREBASE_PROJECT_ID) {
        throw new Error("FCM project is not configured.");
      }

      const token = await accessToken();
      const url = `https://fcm.googleapis.com/v1/projects/${
        encodeURIComponent(env.FIREBASE_PROJECT_ID)
      }/messages:send`;
      const data: Record<string, string> = {};
      for (const [key, value] of Object.entries(message.data ?? {})) {
        if (typeof value === "string" && value.length > 0) data[key] = value;
      }

      const responses: SendResult[] = [];
      for (const deviceToken of tokens) {
        let result: SendResult = { success: false };
        // Retry only explicit transient HTTP responses. Network exceptions are
        // ambiguous (FCM may have accepted the request), so do not replay them
        // and risk displaying a duplicate notification.
        for (let attempt = 0; attempt < 3; attempt++) {
          try {
            const response = await fetcher(url, {
              method: "POST",
              headers: {
                Authorization: `Bearer ${token}`,
                "content-type": "application/json",
              },
              body: JSON.stringify({
                message: {
                  token: deviceToken,
                  notification: {
                    title: message.notification?.title || "Pubget",
                    body: message.notification?.body || "لديك إشعار جديد",
                  },
                  data,
                },
              }),
            });
            if (response.ok) {
              result = { success: true };
              break;
            }
            let detail = "";
            try {
              const body = await response.json() as {
                error?: { message?: string; status?: string };
              };
              detail = body?.error?.message ?? "";
            } catch {
              detail = `FCM HTTP ${response.status}`;
            }
            result = {
              success: false,
              error: {
                code: errorCode(response.status, detail),
                message: detail || `FCM HTTP ${response.status}`,
              },
            };
            if (![429, 503, 504].includes(response.status) || attempt === 2) {
              break;
            }
            await new Promise((resolve) => setTimeout(resolve, 200 * (2 ** attempt)));
          } catch (error) {
            result = {
              success: false,
              error: {
                code: "messaging/internal-error",
                message: error instanceof Error ? error.message : String(error),
              },
            };
            break;
          }
        }
        responses.push(result);
      }

      return {
        successCount: responses.filter((item) => item.success).length,
        failureCount: responses.filter((item) => !item.success).length,
        responses,
      };
    },
  };
}
