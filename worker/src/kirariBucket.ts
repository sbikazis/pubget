type KirariBucketDependencies = {
  bucket?: R2Bucket;
  signingSecret?: string;
  workerUrl?: string;
  now?: () => number;
};

const DEFAULT_WORKER_URL = "https://pubget-media.pubget.workers.dev";

async function sign(secret: string, message: string): Promise<string> {
  if (!/^[0-9a-f]{64}$/i.test(secret)) {
    throw new Error("MEDIA_SIGNING_SECRET must be a 32-byte hex value.");
  }
  const bytes = Uint8Array.from(secret.match(/.{2}/g) ?? [], (value) => Number.parseInt(value, 16));
  const key = await crypto.subtle.importKey(
    "raw",
    bytes,
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message));
  return Array.from(new Uint8Array(signature), (value) => value.toString(16).padStart(2, "0")).join("");
}

/**
 * Minimal GCS-shaped adapter used by the existing Kirari domain. R2 object
 * metadata and deletion stay inside the Worker; signed preview URLs use the
 * same HMAC contract as the public /kirari/asset route.
 */
export function createWorkerKirariBucket({
  bucket,
  signingSecret,
  workerUrl = DEFAULT_WORKER_URL,
  now = () => Date.now(),
}: KirariBucketDependencies) {
  if (!bucket || !signingSecret) throw new Error("Kirari R2 storage is unavailable.");
  const baseUrl = workerUrl.replace(/\/+$/, "");

  return {
    name: "pubget-media",
    file(key: string) {
      const safeKey = String(key || "");
      return {
        async exists() {
          return [Boolean(await bucket.head(safeKey))];
        },
        async getMetadata() {
          const object = await bucket.head(safeKey);
          if (!object) throw new Error("Kirari media object was not found.");
          return [{
            size: object.size,
            contentType: object.httpMetadata?.contentType ?? "",
            metadata: object.customMetadata ?? {},
          }];
        },
        async delete() {
          await bucket.delete(safeKey);
        },
        async getSignedUrl(options: { action?: string; expires?: number | Date }) {
          if (options.action !== "read") throw new Error("Only Kirari read URLs are supported.");
          const expiryMs = options.expires instanceof Date
            ? options.expires.getTime()
            : typeof options.expires === "number" ? options.expires : now() + 5 * 60 * 1000;
          const expires = Math.floor(expiryMs / 1000);
          const signature = await sign(signingSecret, `${safeKey}\n${expires}`);
          return [`${baseUrl}/kirari/asset?key=${encodeURIComponent(safeKey)}&expires=${expires}&signature=${signature}`];
        },
        // R2 signed URLs expire quickly and are not persisted as object tokens.
        async setMetadata() {
          return;
        },
      };
    },
  };
}
