import fanWorksStorageModule from "../../functions/src/fanWorksStorage.js";

type FanWorksStorageContract = {
  buildMediaPath(input: { userId: string; workId: string; mediaId: string; mime: string; nonce: string }): string | null;
  maxBytesFor(mime: string): number;
  UPLOAD_SESSION_TTL_MS: number;
  READ_URL_TTL_MS: number;
  DOCUMENT_MIME: string;
};

const storage = fanWorksStorageModule as unknown as FanWorksStorageContract;
const DEFAULT_WORKER_URL = "https://pubget-media.pubget.workers.dev";

type FanWorksSignerDependencies = {
  bucket?: R2Bucket;
  signingSecret?: string;
  workerUrl?: string;
  now?: () => number;
};

function secretBytes(secret: string): Uint8Array {
  if (!/^[0-9a-f]{64}$/i.test(secret)) {
    throw new Error("MEDIA_SIGNING_SECRET must be a 32-byte hex value.");
  }
  return Uint8Array.from(secret.match(/.{2}/g) ?? [], (value) => Number.parseInt(value, 16));
}

async function sign(secret: string, message: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    "raw",
    secretBytes(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  const signature = await crypto.subtle.sign("HMAC", key, new TextEncoder().encode(message));
  return Array.from(new Uint8Array(signature), (value) => value.toString(16).padStart(2, "0")).join("");
}

function sessionStateKey(uploadId: string): string {
  return `_fanworks-sessions/${encodeURIComponent(uploadId)}.json`;
}

/** Worker-native replacement for the Firebase Functions R2 signer. */
export function createWorkerFanWorksSigner({
  bucket,
  signingSecret,
  workerUrl = DEFAULT_WORKER_URL,
  now = () => Date.now(),
}: FanWorksSignerDependencies) {
  const baseUrl = workerUrl.replace(/\/+$/, "");
  const requireStorage = () => {
    if (!bucket || !signingSecret) throw new Error("Fan Works R2 storage is unavailable.");
    return { bucket, signingSecret };
  };

  return Object.freeze({
    async metadata(path: string) {
      if (typeof path !== "string" || !path.startsWith("fan_works/") || path.includes("..")) return null;
      const { bucket: r2 } = requireStorage();
      const object = await r2.head(path);
      if (!object) return null;
      return {
        contentType: object.httpMetadata?.contentType ?? "",
        size: object.size,
      };
    },

    async signWriteUrl({ userId, workId, mediaId, mime, nonce }: {
      userId: string; workId: string; mediaId: string; mime: string; nonce: string;
    }) {
      const { bucket: r2, signingSecret: secret } = requireStorage();
      const path = storage.buildMediaPath({ userId, workId, mediaId, mime, nonce });
      if (!path || !/^image\/(jpeg|png|webp|gif)$/.test(mime)) {
        throw new Error("Invalid Fan Works image path.");
      }
      const size = storage.maxBytesFor(mime);
      const expires = Math.floor(now() / 1000) + Math.floor(storage.UPLOAD_SESSION_TTL_MS / 1000);
      const signature = await sign(secret, [path, mime, size, expires].join("\n"));
      const url = `${baseUrl}/fanworks/upload/${encodeURIComponent(path)}?contentType=${encodeURIComponent(mime)}&size=${size}&expires=${expires}&signature=${signature}`;
      return { url, path, mime, maxBytes: size, expiresAt: expires * 1000 };
    },

    async signResumableUpload({ userId, workId, mediaId, mime, nonce }: {
      userId: string; workId: string; mediaId: string; mime: string; nonce: string;
    }) {
      const { bucket: r2, signingSecret: secret } = requireStorage();
      const contentType = mime || storage.DOCUMENT_MIME;
      const path = storage.buildMediaPath({ userId, workId, mediaId, mime: contentType, nonce });
      if (!path || contentType !== storage.DOCUMENT_MIME) {
        throw new Error("Invalid Fan Works document path.");
      }
      const size = storage.maxBytesFor(contentType);
      const upload = await r2.createMultipartUpload(path, {
        httpMetadata: { contentType, cacheControl: "private, no-store" },
        customMetadata: { mediaKind: "fan-work-document", pipeline: "fanworks-r2-v1" },
      });
      await r2.put(sessionStateKey(upload.uploadId), "[]", {
        httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" },
      });
      const expires = Math.floor(now() / 1000) + Math.floor(storage.UPLOAD_SESSION_TTL_MS / 1000);
      const signature = await sign(secret, [path, upload.uploadId, size, expires].join("\n"));
      const sessionUri = `${baseUrl}/fanworks/session/${encodeURIComponent(path)}?uploadId=${encodeURIComponent(upload.uploadId)}&size=${size}&expires=${expires}&signature=${signature}`;
      return {
        sessionUri,
        path,
        mime: contentType,
        maxBytes: size,
        expiresAt: expires * 1000,
      };
    },

    async signReadUrl({ path, inline = true }: { path: string; inline?: boolean }) {
      const { signingSecret: secret } = requireStorage();
      if (typeof path !== "string" || !path.startsWith("fan_works/") || path.includes("..")) {
        throw new Error("Invalid Fan Works read path.");
      }
      const disposition = inline ? "inline" : "attachment";
      const expires = Math.floor(now() / 1000) + Math.floor(storage.READ_URL_TTL_MS / 1000);
      const signature = await sign(secret, [path, "read", expires, disposition].join("\n"));
      const url = `${baseUrl}/fanworks/read/${encodeURIComponent(path)}?expires=${expires}&disposition=${disposition}&signature=${signature}`;
      return { url, expiresAt: expires * 1000 };
    },
  });
}
