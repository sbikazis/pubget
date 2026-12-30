import { afterEach, beforeAll, beforeEach, describe, expect, it, vi } from "vitest";
import worker, { isSafeMediaKey, validFileSignature, type Env } from "./index.ts";

describe("document attachment validation", () => {
  it("accepts only PDF and plain-text signatures within the scoped key grammar", () => {
    const pdf = new TextEncoder().encode("%PDF-1.7");
    const invalid = new TextEncoder().encode("not a PDF");
    expect(validFileSignature("documents", "application/pdf", pdf)).toBe(true);
    expect(validFileSignature("documents", "application/pdf", invalid)).toBe(false);
    expect(isSafeMediaKey("groups/group-1/alice/notes.pdf")).toBe(true);
    expect(isSafeMediaKey("privateChats/chat-1/alice/notes.txt")).toBe(false);
    expect(isSafeMediaKey("groups/group-1/alice/payload.exe")).toBe(false);
  });
});

const ORIGIN = "https://pubget-media.pubget.workers.dev";
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const MP4 = new TextEncoder().encode("\u0000\u0000\u0000\u0018ftypisom0000");

function base64Url(value: Uint8Array | string): string {
  const bytes = typeof value === "string" ? new TextEncoder().encode(value) : value;
  let binary = "";
  for (const byte of bytes) binary += String.fromCharCode(byte);
  return btoa(binary).replace(/=/g, "").replace(/\+/g, "-").replace(/\//g, "_");
}

let serviceAccountPrivateKey = "";

function request(path: string, init: RequestInit = {}, token?: string): Request {
  return new Request(`${ORIGIN}${path}`, {
    ...init,
    headers: {
      ...(token ? { authorization: `Bearer ${token}` } : {}),
      ...(init.headers as Record<string, string> | undefined),
    },
  });
}

type StoredObject = {
  bytes: Uint8Array;
  contentType: string;
  customMetadata?: Record<string, string>;
};

function mockBucket() {
  const objects = new Map<string, StoredObject>();
  const puts: string[] = [];
  const deletes: string[] = [];
  const bucket = {
    async put(key: string, body: ReadableStream, options?: {
      httpMetadata?: { contentType?: string };
      customMetadata?: Record<string, string>;
    }) {
      const bytes = new Uint8Array(await new Response(body).arrayBuffer());
      objects.set(key, {
        bytes,
        contentType: options?.httpMetadata?.contentType ?? "application/octet-stream",
        customMetadata: options?.customMetadata,
      });
      puts.push(key);
    },
    async head(key: string) {
      const object = objects.get(key);
      return object
        ? { size: object.bytes.length, customMetadata: object.customMetadata, httpEtag: "test-etag" }
        : null;
    },
    async get(key: string, options?: { range?: { offset: number; length: number } }) {
      const object = objects.get(key);
      if (!object) return null;
      const range = options?.range;
      const bytes = range
        ? object.bytes.slice(range.offset, range.offset + range.length)
        : object.bytes;
      return {
        size: bytes.length,
        httpEtag: "test-etag",
        body: new ReadableStream<Uint8Array>({
          start(controller) {
            controller.enqueue(bytes);
            controller.close();
          },
        }),
        writeHttpMetadata(headers: Headers) {
          headers.set("content-type", object.contentType);
        },
      };
    },
    async delete(key: string) {
      objects.delete(key);
      deletes.push(key);
    },
  };
  return { bucket, objects, puts, deletes };
}

function makeEnv(bucket: ReturnType<typeof mockBucket>["bucket"]): Env {
  return {
    MEDIA_BUCKET: bucket,
    FIREBASE_PROJECT_ID: "pubget-aaf27",
    MEDIA_SIGNING_SECRET: "11".repeat(32),
    KIRARI_R2_SERVICE_ACCOUNT_EMAIL: "runner@developer.gserviceaccount.com",
    KIRARI_R2_SERVICE_AUDIENCE: ORIGIN,
    FIRESTORE_SERVICE_ACCOUNT_EMAIL: "runner@developer.gserviceaccount.com",
    FIRESTORE_SERVICE_ACCOUNT_PRIVATE_KEY: serviceAccountPrivateKey,
  } as unknown as Env;
}

/// A full in-process R2 lifecycle test: the only external effects are the
/// Firebase JWKS lookup and Firestore REST authorisation, both stubbed here.
/// This guards the signed-URL contract without needing Cloudflare credentials.
describe("shared R2 media route lifecycle", () => {
  let token: string;
  let bucket: ReturnType<typeof mockBucket>;
  let env: Env;
  let keyPair: CryptoKeyPair;
  let jwk: JsonWebKey & { kid?: string };

  // firebaseAuth caches JWKS for five minutes. One key for the whole suite
  // keeps subsequent tests from being rejected by the cached signing key.
  beforeAll(async () => {
    keyPair = await crypto.subtle.generateKey(
      { name: "RSASSA-PKCS1-v1_5", modulusLength: 2048, publicExponent: new Uint8Array([1, 0, 1]), hash: "SHA-256" },
      true,
      ["sign", "verify"],
    );
    jwk = await crypto.subtle.exportKey("jwk", keyPair.publicKey) as JsonWebKey & { kid?: string };
    jwk.kid = "route-test-key";
    const privateDer = new Uint8Array(await crypto.subtle.exportKey("pkcs8", keyPair.privateKey));
    let privateBinary = "";
    for (const byte of privateDer) privateBinary += String.fromCharCode(byte);
    serviceAccountPrivateKey = `${["-----BEGIN", "PRIVATE KEY-----"].join(" ")}\n${btoa(privateBinary)}\n${["-----END", "PRIVATE KEY-----"].join(" ")}`;
  });

  beforeEach(async () => {
    const now = Math.floor(Date.now() / 1000);
    const sign = async (uid: string) => {
      const header = base64Url(JSON.stringify({ alg: "RS256", kid: jwk.kid, typ: "JWT" }));
      const claims = base64Url(JSON.stringify({
        aud: "pubget-aaf27",
        iss: "https://securetoken.google.com/pubget-aaf27",
        sub: uid,
        exp: now + 3600,
        iat: now,
        auth_time: now - 30,
      }));
      const input = `${header}.${claims}`;
      const signature = new Uint8Array(await crypto.subtle.sign(
        "RSASSA-PKCS1-v1_5", keyPair.privateKey, new TextEncoder().encode(input),
      ));
      return `${input}.${base64Url(signature)}`;
    };
    token = await sign("test-user");
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), {
          status: 200,
          headers: { "content-type": "application/json", "cache-control": "public, max-age=300" },
        });
      }
      // A caller other than the object owner gets no published-asset proof.
      if (url.includes("firestore.googleapis.com")) return new Response("{}", { status: 404 });
      throw new Error(`Unexpected network call in R2 route test: ${url}`);
    });
    bucket = mockBucket();
    env = makeEnv(bucket.bucket);
  });

  afterEach(() => vi.unstubAllGlobals());

  it("refuses to issue an upload URL without Firebase authentication", async () => {
    const response = await worker.fetch(
      request("/presign?kind=image&contentType=image/png&ext=png&sizeBytes=8"),
      env,
    );
    expect(response.status).toBe(401);
    expect(bucket.puts).toEqual([]);
  });

  it("rechecks the authenticated participant on a scoped presigned PUT", async () => {
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url.endsWith("/documents/users/test-user")) {
        return new Response(JSON.stringify({ fields: { moderationState: { stringValue: "clear" } } }), { status: 200 });
      }
      if (url.includes("/documents/privateChats/chat-1")) {
        return new Response(JSON.stringify({ fields: {
          participantIds: { arrayValue: { values: [
            { stringValue: "test-user" },
            { stringValue: "other-user" },
          ] } },
        } }), { status: 200 });
      }
      throw new Error(`Unexpected network call in scoped upload test: ${url}`);
    });

    const presign = await worker.fetch(
      request(
        "/presign?kind=image&contentType=image/png&ext=png&sizeBytes=8&scopeType=privateChats&scopeId=chat-1",
        {},
        token,
      ),
      env,
    );
    expect(presign.status).toBe(200);
    const signed = await presign.json() as { uploadUrl: string; key: string };
    expect(signed.key).toMatch(/^privateChats\/chat-1\/test-user\//);
    const signedPath = new URL(signed.uploadUrl).pathname + new URL(signed.uploadUrl).search;
    const putInit = {
      method: "PUT",
      body: PNG,
      headers: { "content-type": "image/png", "content-length": "8" },
    };

    const missingIdentity = await worker.fetch(request(signedPath, putInit), env);
    expect(missingIdentity.status).toBe(403);
    expect(bucket.puts).toEqual([]);

    const uploaded = await worker.fetch(request(signedPath, putInit, token), env);
    expect(uploaded.status).toBe(201);
    expect(bucket.puts).toEqual([signed.key]);
  });

  it("denies scoped media presigning to an actively restricted account", async () => {
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url.endsWith("/documents/users/test-user")) {
        return new Response(JSON.stringify({ fields: {
          moderationState: { stringValue: "restricted" },
          restrictedUntil: { timestampValue: new Date(Date.now() + 60_000).toISOString() },
        } }), { status: 200 });
      }
      if (url.endsWith("/documents/privateChats/chat-1")) {
        return new Response(JSON.stringify({ fields: {
          participantIds: { arrayValue: { values: [
            { stringValue: "test-user" }, { stringValue: "other-user" },
          ] } },
        } }), { status: 200 });
      }
      throw new Error(`Unexpected restricted account request: ${url}`);
    });

    const response = await worker.fetch(
      request(
        "/presign?kind=image&contentType=image/png&ext=png&sizeBytes=8&scopeType=privateChats&scopeId=chat-1",
        {},
        token,
      ),
      env,
    );
    expect(response.status).toBe(403);
    expect(bucket.puts).toEqual([]);
  });

  it("removes a group upload if deletion begins while the bytes are streaming", async () => {
    let groupReads = 0;
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url.endsWith("/documents/users/test-user")) {
        return new Response(JSON.stringify({ fields: { moderationState: { stringValue: "clear" } } }), { status: 200 });
      }
      if (url.endsWith("/documents/groups/group-1")) {
        groupReads += 1;
        return new Response(JSON.stringify({ fields: {
          deletionPending: { booleanValue: groupReads >= 3 },
        } }), { status: 200 });
      }
      if (url.endsWith("/documents/groups/group-1/members/test-user")) {
        return new Response(JSON.stringify({ fields: { role: { stringValue: "ronin" } } }), { status: 200 });
      }
      if (url.endsWith("/documents/groups/group-1/bans/test-user")) {
        return new Response("missing", { status: 404 });
      }
      throw new Error(`Unexpected group upload request: ${url}`);
    });

    const presign = await worker.fetch(
      request(
        "/presign?kind=image&contentType=image/png&ext=png&sizeBytes=8&scopeType=groups&scopeId=group-1",
        {},
        token,
      ),
      env,
    );
    expect(presign.status).toBe(200);
    const signed = await presign.json() as { uploadUrl: string; key: string };
    const signedPath = new URL(signed.uploadUrl).pathname + new URL(signed.uploadUrl).search;
    const uploaded = await worker.fetch(request(signedPath, {
      method: "PUT",
      body: PNG,
      headers: { "content-type": "image/png", "content-length": "8" },
    }, token), env);

    expect(groupReads).toBe(3);
    expect(uploaded.status).toBe(409);
    expect(bucket.puts).toEqual([signed.key]);
    expect(bucket.deletes).toEqual([signed.key]);
    expect(await bucket.bucket.head(signed.key)).toBeNull();
  });

  it("does not resolve chat media unless its Firestore registration is ready", async () => {
    const key = "privateChats/chat-1/test-user/attachment.png";
    bucket.objects.set(key, {
      bytes: PNG,
      contentType: "image/png",
      customMetadata: {
        uploadedBy: "test-user",
        scopeType: "privateChats",
        scopeId: "chat-1",
      },
    });
    let mediaStatus = "ready";
    let metadataExists = true;
    let firestoreUnavailable = false;
    let queryBody: any;
    vi.stubGlobal("fetch", async (input: RequestInfo | URL, init?: RequestInit) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url === "https://oauth2.googleapis.com/token") {
        return new Response(JSON.stringify({
          access_token: "test-firestore-access-token",
          expires_in: 3600,
          token_type: "Bearer",
        }), { status: 200 });
      }
      if (url.endsWith("/documents/users/test-user")) {
        return new Response(JSON.stringify({ fields: { moderationState: { stringValue: "clear" } } }), { status: 200 });
      }
      if (url.endsWith("/documents/privateChats/chat-1")) {
        return new Response(JSON.stringify({ fields: {
          participantIds: { arrayValue: { values: [
            { stringValue: "test-user" },
            { stringValue: "other-user" },
          ] } },
        } }), { status: 200 });
      }
      if (url.endsWith("/documents/privateChats/chat-1:runQuery")) {
        queryBody = JSON.parse(String(init?.body ?? "{}"));
        if (firestoreUnavailable) return new Response("unavailable", { status: 503 });
        return new Response(JSON.stringify(metadataExists ? [{
          document: { fields: { status: { stringValue: mediaStatus } } },
        }] : [{}]), { status: 200 });
      }
      throw new Error(`Unexpected chat media resolve request: ${url}`);
    });

    const resolve = () => worker.fetch(
      request(`/resolve?key=${encodeURIComponent(key)}`, {}, token),
      env,
    );

    expect((await resolve()).status).toBe(200);
    expect(queryBody.structuredQuery.from).toEqual([{ collectionId: "media" }]);
    expect(queryBody.structuredQuery.where.compositeFilter).toMatchObject({
      op: "OR",
      filters: [
        { fieldFilter: { field: { fieldPath: "originalPath" }, op: "EQUAL", value: { stringValue: key } } },
        { fieldFilter: { field: { fieldPath: "thumbnailPath" }, op: "EQUAL", value: { stringValue: key } } },
        { fieldFilter: { field: { fieldPath: "mediumPath" }, op: "EQUAL", value: { stringValue: key } } },
      ],
    });

    const derivativeKey = "privateChats/chat-1/test-user/attachment_thumb.jpg";
    bucket.objects.set(derivativeKey, {
      bytes: PNG,
      contentType: "image/jpeg",
      customMetadata: {
        uploadedBy: "test-user",
        scopeType: "privateChats",
        scopeId: "chat-1",
      },
    });
    const derivativeResponse = await worker.fetch(
      request(`/resolve?key=${encodeURIComponent(derivativeKey)}`, {}, token),
      env,
    );
    expect(derivativeResponse.status).toBe(200);
    expect(queryBody.structuredQuery.where.compositeFilter.filters.map(
      (filter: any) => filter.fieldFilter.field.fieldPath,
    )).toEqual(["originalPath", "thumbnailPath", "mediumPath"]);

    mediaStatus = "deleting";
    expect((await resolve()).status).toBe(410);

    metadataExists = false;
    expect((await resolve()).status).toBe(404);

    metadataExists = true;
    firestoreUnavailable = true;
    expect((await resolve()).status).toBe(503);
  });

  it("presigns, uploads, resolves, seeks and deletes a private object", async () => {
    const presign = await worker.fetch(
      request("/presign?kind=image&contentType=image/png&ext=png&sizeBytes=8", {}, token),
      env,
    );
    expect(presign.status).toBe(200);
    const signed = await presign.json() as { uploadUrl: string; key: string };
    expect(signed.key).toMatch(/^images\/test-user\/[A-Za-z0-9_-]{36}\.png$/);
    expect(signed.uploadUrl).toContain("signature=");

    const uploaded = await worker.fetch(new Request(signed.uploadUrl, {
      method: "PUT",
      body: PNG,
      headers: { "content-type": "image/png", "content-length": "8" },
    }), env);
    expect(uploaded.status).toBe(201);
    expect(bucket.puts).toEqual([signed.key]);

    const resolved = await worker.fetch(
      request(`/resolve?key=${encodeURIComponent(signed.key)}`, {}, token), env,
    );
    expect(resolved.status).toBe(200);
    const link = await resolved.json() as { url: string; expiresAt: number };
    expect(link.url).toContain("/media/");
    expect(link.expiresAt).toBeGreaterThan(Math.floor(Date.now() / 1000));

    const tampered = new URL(link.url);
    tampered.searchParams.set("signature", "0".repeat(64));
    expect((await worker.fetch(request(tampered.href.slice(ORIGIN.length)), env)).status).toBe(403);

    const seek = await worker.fetch(request(link.url.slice(ORIGIN.length), {
      headers: { range: "bytes=0-3" },
    }), env);
    expect(seek.status).toBe(206);
    expect(seek.headers.get("content-range")).toBe("bytes 0-3/8");
    expect(new Uint8Array(await seek.arrayBuffer())).toEqual(PNG.slice(0, 4));

    // Playback URLs are bearer credentials: an unsigned link is rejected even
    // though no Firebase header is required on the media GET itself.
    expect((await worker.fetch(request(`/media/${encodeURIComponent(signed.key)}`), env)).status)
      .toBe(403);

    const deleted = await worker.fetch(
      request(`/media/${encodeURIComponent(signed.key)}`, { method: "DELETE" }, token), env,
    );
    expect(deleted.status).toBe(204);
    expect(bucket.deletes).toEqual([signed.key]);
    // Deletion is idempotent: a second call must not produce a second delete.
    expect((await worker.fetch(
      request(`/media/${encodeURIComponent(signed.key)}`, { method: "DELETE" }, token), env,
    )).status).toBe(204);
    expect(bucket.deletes).toEqual([signed.key]);
  });

  it("rejects bytes that do not match the declared media signature", async () => {
    const presign = await worker.fetch(
      request("/presign?kind=image&contentType=image/png&ext=png&sizeBytes=8", {}, token),
      env,
    );
    const signed = await presign.json() as { uploadUrl: string };
    const uploaded = await worker.fetch(new Request(signed.uploadUrl, {
      method: "PUT",
      body: new Uint8Array([1, 2, 3, 4, 5, 6, 7, 8]),
      headers: { "content-type": "image/png", "content-length": "8" },
    }), env);
    expect(uploaded.status).toBe(415);
    expect(bucket.puts).toEqual([]);
  });
  it("uploads Edits source bytes only for the owning R2 draft and checks MP4 contents", async () => {
    const editKey = "edits/test-user/edit-1.mp4";
    let fields: Record<string, { stringValue?: string }> = {
      creatorId: { stringValue: "test-user" },
      mediaBackend: { stringValue: "r2" },
      status: { stringValue: "uploading" },
      originalStoragePath: { stringValue: editKey },
    };
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url.includes("/documents/edits/edit-1")) {
        return new Response(JSON.stringify({ fields }), { status: 200 });
      }
      throw new Error(`Unexpected Edits route request: ${url}`);
    });
    const uploaded = await worker.fetch(request("/edits/upload/edit-1", {
      method: "PUT",
      headers: { "content-type": "video/mp4", "content-length": String(MP4.length) },
      body: MP4,
    }, token), env);
    expect(uploaded.status).toBe(201);
    expect(bucket.puts).toEqual([editKey]);

    fields = { ...fields, creatorId: { stringValue: "someone-else" } };
    const denied = await worker.fetch(request("/edits/upload/edit-1", {
      method: "PUT",
      headers: { "content-type": "video/mp4", "content-length": String(MP4.length) },
      body: MP4,
    }, token), env);
    expect(denied.status).toBe(403);
    expect(bucket.puts).toEqual([editKey]);
  });

  it("rejects invalid MP4 bytes and removes an upload if its draft is cancelled mid-write", async () => {
    const editKey = "edits/test-user/edit-2.mp4";
    let readCount = 0;
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url.includes("/documents/edits/edit-2")) {
        readCount++;
        const status = readCount >= 3 ? "deleting" : "uploading";
        return new Response(JSON.stringify({ fields: {
          creatorId: { stringValue: "test-user" },
          mediaBackend: { stringValue: "r2" },
          status: { stringValue: status },
          originalStoragePath: { stringValue: editKey },
        } }), { status: 200 });
      }
      throw new Error(`Unexpected Edits route request: ${url}`);
    });
    const invalid = await worker.fetch(request("/edits/upload/edit-2", {
      method: "PUT",
      headers: { "content-type": "video/mp4", "content-length": String(PNG.length) },
      body: PNG,
    }, token), env);
    expect(invalid.status).toBe(415);
    expect(bucket.puts).toEqual([]);

    readCount = 0;
    const cancelled = await worker.fetch(request("/edits/upload/edit-2", {
      method: "PUT",
      headers: { "content-type": "video/mp4", "content-length": String(MP4.length) },
      body: MP4,
    }, token), env);
    expect(cancelled.status).toBe(409);
    expect(bucket.puts).toEqual([editKey]);
    expect(bucket.deletes).toEqual([editKey]);
  });

  it("resolves only approved published R2 Edits and serves byte ranges", async () => {
    const editKey = "edits-processed/test-user/edit-3.mp4";
    const editBytes = MP4;
    bucket.objects.set(editKey, { bytes: editBytes, contentType: "video/mp4" });
    vi.stubGlobal("fetch", async (input: RequestInfo | URL) => {
      const url = String(input);
      if (url.startsWith("https://www.googleapis.com/service_accounts/")) {
        return new Response(JSON.stringify({ keys: [jwk] }), { status: 200 });
      }
      if (url.includes("/documents/edits/edit-3")) {
        return new Response(JSON.stringify({ fields: {
          creatorId: { stringValue: "test-user" },
          mediaBackend: { stringValue: "r2" },
          status: { stringValue: "published" },
          moderationStatus: { stringValue: "approved" },
          processedStoragePath: { stringValue: editKey },
        } }), { status: 200 });
      }
      throw new Error(`Unexpected Edits resolve request: ${url}`);
    });
    const resolved = await worker.fetch(request(
      `/edits/resolve?key=${encodeURIComponent(editKey)}`, {}, token,
    ), env);
    expect(resolved.status).toBe(200);
    const link = await resolved.json() as { url: string };
    const assetPath = new URL(link.url).pathname + new URL(link.url).search;
    const range = await worker.fetch(request(assetPath, {
      headers: { range: "bytes=0-3" },
    }), env);
    expect(range.status).toBe(206);
    expect(range.headers.get("content-range")).toBe(`bytes 0-3/${editBytes.length}`);
    expect(new Uint8Array(await range.arrayBuffer())).toEqual(editBytes.slice(0, 4));
  });

});
