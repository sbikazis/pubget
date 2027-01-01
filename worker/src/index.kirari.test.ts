import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import worker, { cleanupExpiredKirariMultipartSessions, type Env } from "./index.ts";

const ORIGIN = "https://pubget-media.pubget.workers.dev";
const SOURCE_KEY = "kirari/test-user/reel-1/source.mp4";
const COVER_KEY = "kirari/test-user/reel-1/cover-source.jpg";
const MP4 = new Uint8Array([0, 0, 0, 8, 0x66, 0x74, 0x79, 0x70, 0x69, 0x73, 0x6f, 0x6d]);
const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 16, 0x4a, 0x46, 0x49, 0x46]);

function base64Url(value: Uint8Array | string): string {
  const bytes = typeof value === "string" ? new TextEncoder().encode(value) : value;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

function base64(value: Uint8Array): string {
  let binary = "";
  for (const byte of value) binary += String.fromCharCode(byte);
  return btoa(binary);
}

async function privateKeyBody(pair: CryptoKeyPair): Promise<string> {
  // The auth helper accepts a PKCS#8 PEM and strips its header/footer before
  // decoding. Passing only the base64 body keeps test fixtures free of any
  // private-key marker while still exercising the real signing path.
  const exported = new Uint8Array(await crypto.subtle.exportKey("pkcs8", pair.privateKey));
  return base64(exported);
}

function mockBucket() {
  const objects = new Map<string, { bytes: Uint8Array; contentType: string }>();
  const puts: string[] = [];
  const aborts: string[] = [];
  const uploads = new Map<string, {
    key: string;
    uploadId: string;
    options: { customMetadata?: Record<string, string> };
    parts: Map<number, Uint8Array>;
  }>();
  let uploadCounter = 0;

  function handleFor(uploadId: string) {
    const upload = uploads.get(uploadId);
    if (!upload) throw new Error(`Unknown mock multipart upload: ${uploadId}`);
    return {
      uploadId,
      async uploadPart(number: number, body: ReadableStream) {
        upload.parts.set(number, new Uint8Array(await new Response(body).arrayBuffer()));
        return { etag: `etag-${number}` };
      },
      async complete(completed: Array<{ partNumber: number }>) {
        const size = completed.reduce((sum, part) => sum + (upload.parts.get(part.partNumber)?.length ?? 0), 0);
        const bytes = new Uint8Array(size);
        let offset = 0;
        for (const part of completed) {
          const chunk = upload.parts.get(part.partNumber) ?? new Uint8Array();
          bytes.set(chunk, offset);
          offset += chunk.length;
        }
        objects.set(upload.key, { bytes, contentType: "video/mp4" });
        uploads.delete(uploadId);
        return { size, customMetadata: upload.options.customMetadata };
      },
      async abort() {
        uploads.delete(uploadId);
        aborts.push(uploadId);
      },
    };
  }

  const bucket = {
    async head(key: string) {
      const object = objects.get(key);
      return object
        ? { size: object.bytes.length, httpMetadata: { contentType: object.contentType } }
        : null;
    },
    async get(key: string) {
      const object = objects.get(key);
      if (!object) return null;
      return {
        size: object.bytes.length,
        body: new ReadableStream<Uint8Array>({
          start(controller) { controller.enqueue(object.bytes); controller.close(); },
        }),
        async text() { return new TextDecoder().decode(object.bytes); },
        async json() { return JSON.parse(new TextDecoder().decode(object.bytes)); },
        writeHttpMetadata() {},
      };
    },
    async put(key: string, body: ReadableStream | string, options?: { httpMetadata?: { contentType?: string } }) {
      puts.push(key);
      objects.set(key, {
        bytes: new Uint8Array(await new Response(body).arrayBuffer()),
        contentType: options?.httpMetadata?.contentType ?? "application/octet-stream",
      });
    },
    async delete(key: string) { objects.delete(key); },
    async list({ prefix }: { prefix: string }) {
      return { objects: [...objects.keys()].filter((key) => key.startsWith(prefix)).map((key) => ({ key })) };
    },
    createMultipartUpload(key: string, options: { customMetadata?: Record<string, string> }) {
      uploadCounter++;
      const uploadId = `upload-${uploadCounter}`;
      uploads.set(uploadId, { key, uploadId, options, parts: new Map() });
      return handleFor(uploadId);
    },
    resumeMultipartUpload(_key: string, uploadId: string) {
      return handleFor(uploadId);
    },
  };
  return {
    bucket, objects, puts, aborts,
    expire(uploadId: string) { uploads.delete(uploadId); },
    get uploadCount() { return uploadCounter; },
  };
}

describe("Kirari R2 multipart routes", () => {
  let token: string;
  let keyPair: CryptoKeyPair;
  let serviceKey: string;
  let jwk: JsonWebKey & { kid?: string };
  let bucket: ReturnType<typeof mockBucket>;
  let env: Env;
  let reelFields: Record<string, any>;

  beforeAll(async () => {
    keyPair = await crypto.subtle.generateKey(
      { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
      true,
      ["sign", "verify"],
    );
    jwk = await crypto.subtle.exportKey("jwk", keyPair.publicKey) as JsonWebKey & { kid?: string };
    jwk.kid = "kirari-route-key";
    serviceKey = await privateKeyBody(keyPair);
  });

  beforeEach(async () => {
    reelFields = {
      creatorId: { stringValue: "test-user" },
      status: { stringValue: "uploading" },
      originalStoragePath: { stringValue: SOURCE_KEY },
    };
    const now = Math.floor(Date.now() / 1000);
    const header = base64Url(JSON.stringify({ alg: "RS256", kid: jwk.kid, typ: "JWT" }));
    const claims = base64Url(JSON.stringify({
      aud: "pubget-aaf27",
      iss: "https://securetoken.google.com/pubget-aaf27",
      sub: "test-user",
      exp: now + 3600,
      iat: now,
      auth_time: now - 30,
    }));
    const input = `${header}.${claims}`;
    const signature = new Uint8Array(await crypto.subtle.sign(
      "RSASSA-PKCS1-v1_5", keyPair.privateKey, new TextEncoder().encode(input),
    ));
    token = `${input}.${base64Url(signature)}`;
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url === "https://oauth2.googleapis.com/token") {
        return new Response(JSON.stringify({
          access_token: "service-token", expires_in: 3600, token_type: "Bearer",
        }), { status: 200, headers: { "content-type": "application/json" } });
      }
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), {
          status: 200,
          headers: { "content-type": "application/json", "cache-control": "public, max-age=300" },
        });
      }
      if (url.includes("/documents/kirari/reel-1")) {
        return new Response(JSON.stringify({ fields: reelFields }), {
          status: 200,
          headers: { "content-type": "application/json" },
        });
      }
      throw new Error(`Unexpected network call in Kirari route test: ${url}`);
    });
    bucket = mockBucket();
    env = {
      MEDIA_BUCKET: bucket.bucket,
      FIREBASE_PROJECT_ID: "pubget-aaf27",
      MEDIA_SIGNING_SECRET: "22".repeat(32),
      KIRARI_R2_SERVICE_ACCOUNT_EMAIL: "runner@developer.gserviceaccount.com",
      KIRARI_R2_SERVICE_AUDIENCE: ORIGIN,
      FIRESTORE_SERVICE_ACCOUNT_EMAIL: "runner@developer.gserviceaccount.com",
      FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: serviceKey,
    } as unknown as Env;
  });

  afterEach(() => vi.unstubAllGlobals());

  const request = (path: string, init: RequestInit = {}) => new Request(`${ORIGIN}${path}`, {
    ...init,
    headers: {
      authorization: `Bearer ${token}`,
      ...(init.headers as Record<string, string> | undefined),
    },
  });

  it("creates, completes and reports a multipart source", async () => {
    const missing = await worker.fetch(request("/kirari/multipart/reel-1", { method: "HEAD" }), env);
    expect(missing.status).toBe(404);

    const create = await worker.fetch(request("/kirari/multipart/reel-1", {
      method: "POST",
      headers: { "content-type": "application/json", "x-kirari-size": String(MP4.length) },
      body: "{}",
    }), env);
    expect(create.status).toBe(201);
    const session = await create.json() as { uploadId: string; key: string };
    expect(session.key).toBe(SOURCE_KEY);

    const part = await worker.fetch(request(`/kirari/multipart/reel-1/${session.uploadId}/1`, {
      method: "PUT",
      headers: { "content-type": "video/mp4", "content-length": String(MP4.length) },
      body: MP4,
    }), env);
    expect(part.status).toBe(201);
    expect((await part.json() as { etag: string }).etag).toBe("etag-1");

    const complete = await worker.fetch(request(`/kirari/multipart/reel-1/${session.uploadId}/complete`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ parts: [{ partNumber: 1, etag: "etag-1" }] }),
    }), env);
    expect(complete.status).toBe(201);
    expect((await complete.json() as { sizeBytes: number }).sizeBytes).toBe(MP4.length);

    const present = await worker.fetch(request("/kirari/multipart/reel-1", { method: "HEAD" }), env);
    expect(present.status).toBe(200);
    expect(present.headers.get("content-length")).toBe(String(MP4.length));
  });

  it("reuses a multipart session when session creation is retried after a lost response", async () => {
    const createRequest = () => request("/kirari/multipart/reel-1", {
      method: "POST",
      headers: { "content-type": "application/json", "x-kirari-size": String(MP4.length) },
      body: "{}",
    });
    const first = await worker.fetch(createRequest(), env);
    const firstSession = await first.json() as { uploadId: string };
    const second = await worker.fetch(createRequest(), env);
    const secondSession = await second.json() as { uploadId: string; resumed?: boolean };
    expect(firstSession.uploadId).toBe(secondSession.uploadId);
    expect(secondSession.resumed).toBe(true);
    expect(bucket.uploadCount).toBe(1);
  });

  it("replaces an expired multipart session without leaving its old handle active", async () => {
    const create = (path = "/kirari/multipart/reel-1") => request(path, {
      method: "POST",
      headers: { "content-type": "application/json", "x-kirari-size": String(MP4.length) },
      body: "{}",
    });
    const first = await worker.fetch(create(), env);
    const firstSession = await first.json() as { uploadId: string };
    const restarted = await worker.fetch(create("/kirari/multipart/reel-1?restart=1"), env);
    const nextSession = await restarted.json() as { uploadId: string };
    expect(nextSession.uploadId).not.toBe(firstSession.uploadId);
    expect(bucket.aborts).toContain(firstSession.uploadId);
    expect(bucket.uploadCount).toBe(2);
  });

  it("cleans expired Kirari session records and aborts their multipart handles", async () => {
    const create = await worker.fetch(request("/kirari/multipart/reel-1", {
      method: "POST",
      headers: { "content-type": "application/json", "x-kirari-size": String(MP4.length) },
      body: "{}",
    }), env);
    const session = await create.json() as { uploadId: string };
    const result = await cleanupExpiredKirariMultipartSessions(
      env,
      Date.now() + 8 * 24 * 60 * 60 * 1000,
    );
    expect(result.removed).toBe(1);
    expect(result.aborted).toBe(1);
    expect(bucket.aborts).toContain(session.uploadId);
    expect(bucket.objects.has('_kirari-multipart-sessions/test-user/reel-1.json')).toBe(false);
  });

  it("returns an explicit expired-session response so clients can safely restart", async () => {
    const create = await worker.fetch(request("/kirari/multipart/reel-1", {
      method: "POST",
      headers: { "content-type": "application/json", "x-kirari-size": String(MP4.length) },
      body: "{}",
    }), env);
    const session = await create.json() as { uploadId: string };
    bucket.expire(session.uploadId);

    const part = await worker.fetch(request(`/kirari/multipart/reel-1/${session.uploadId}/1`, {
      method: "PUT",
      headers: { "content-type": "video/mp4", "content-length": String(MP4.length) },
      body: MP4,
    }), env);
    expect(part.status).toBe(410);
  });

  it("stores a custom cover under the pipeline's expected key", async () => {
    const response = await worker.fetch(request("/kirari/multipart/reel-1/cover", {
      method: "PUT",
      headers: { "content-type": "image/jpeg", "content-length": String(JPEG.length) },
      body: JPEG,
    }), env);
    expect(response.status).toBe(201);
    expect((await response.json() as { key: string }).key).toBe(COVER_KEY);
    expect(bucket.puts).toContain(COVER_KEY);
  });

  it("rejects a cover whose bytes are not a JPEG", async () => {
    const response = await worker.fetch(request("/kirari/multipart/reel-1/cover", {
      method: "PUT",
      headers: { "content-type": "image/jpeg", "content-length": String(MP4.length) },
      body: MP4,
    }), env);
    expect(response.status).toBe(415);
    expect(bucket.puts).toEqual([]);
  });

  it("resolves a source fallback only after the reel is approved", async () => {
    bucket.objects.set(SOURCE_KEY, { bytes: MP4, contentType: "video/mp4" });
    reelFields = {
      creatorId: { stringValue: "test-user" },
      status: { stringValue: "published" },
      moderationStatus: { stringValue: "review_pending" },
      renditions: { mapValue: { fields: {
        "540": { mapValue: { fields: { path: { stringValue: SOURCE_KEY } } } },
      } } },
    };

    const pending = await worker.fetch(
      request(`/kirari/resolve?key=${encodeURIComponent(SOURCE_KEY)}`),
      env,
    );
    expect(pending.status).toBe(403);

    reelFields.moderationStatus = { stringValue: "approved" };
    const resolved = await worker.fetch(
      request(`/kirari/resolve?key=${encodeURIComponent(SOURCE_KEY)}`),
      env,
    );
    expect(resolved.status).toBe(200);
    const payload = await resolved.json() as { url: string };
    expect(payload.url).toContain("/kirari/asset?");

    const playback = await worker.fetch(new Request(payload.url), env);
    expect(playback.status).toBe(200);
    expect(new Uint8Array(await playback.arrayBuffer())).toEqual(MP4);
  });

  it("resolves published media for guests without a Firebase token", async () => {
    bucket.objects.set(SOURCE_KEY, { bytes: MP4, contentType: "video/mp4" });
    reelFields = {
      creatorId: { stringValue: "test-user" },
      status: { stringValue: "published" },
      moderationStatus: { stringValue: "approved" },
      renditions: { mapValue: { fields: {
        "540": { mapValue: { fields: { path: { stringValue: SOURCE_KEY } } } },
      } } },
    };

    const resolved = await worker.fetch(
      new Request(`${ORIGIN}/kirari/resolve?key=${encodeURIComponent(SOURCE_KEY)}`),
      env,
    );
    expect(resolved.status).toBe(200);
    const payload = await resolved.json() as { url: string };
    expect(payload.url).toContain("/kirari/asset?");
  });
});
