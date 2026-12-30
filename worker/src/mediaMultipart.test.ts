import { describe, expect, it } from "vitest";
import { cleanupExpiredMediaUploadSessions, handleMediaMultipart } from "./mediaMultipart";
import type { Env } from "./index";

const ORIGIN = "https://media.example.test";
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a]);
const OP = "123e4567-e89b-42d3-a456-426614174000";

function request(path: string, init: RequestInit = {}) {
  return new Request(`${ORIGIN}${path}`, init);
}

function fakeEnv() {
  const objects = new Map<string, {
    body: Uint8Array | string;
    customMetadata?: Record<string, string>;
    contentType?: string;
  }>();
  const uploads = new Map<string, {
    key: string;
    metadata?: Record<string, string>;
    parts: Map<number, Uint8Array>;
  }>();
  let nextId = 0;
  const bucket = {
    async get(key: string) {
      const item = objects.get(key);
      if (!item) return null;
      return {
        async json<T>() {
          return JSON.parse(typeof item.body === "string" ? item.body : new TextDecoder().decode(item.body)) as T;
        },
      };
    },
    async put(key: string, body: string | ReadableStream, options?: {
      httpMetadata?: { contentType?: string };
      customMetadata?: Record<string, string>;
    }) {
      const bytes = typeof body === "string"
        ? body
        : new TextDecoder().decode(await new Response(body).arrayBuffer());
      objects.set(key, { body: bytes, customMetadata: options?.customMetadata, contentType: options?.httpMetadata?.contentType });
    },
    async head(key: string) {
      const item = objects.get(key);
      if (!item || typeof item.body === "string") return null;
      return { size: item.body.length, customMetadata: item.customMetadata };
    },
    async delete(key: string) {
      objects.delete(key);
    },
    async list({ prefix }: { prefix: string }) {
      return {
        objects: [...objects.keys()].filter((key) => key.startsWith(prefix)).map((key) => ({ key })),
        truncated: false,
      };
    },
    createMultipartUpload(key: string, options: { customMetadata?: Record<string, string> }) {
      const uploadId = `upload-${++nextId}`;
      uploads.set(uploadId, { key, metadata: options.customMetadata, parts: new Map() });
      return {
        uploadId,
        async uploadPart(partNumber: number, body: ReadableStream) {
          const bytes = new Uint8Array(await new Response(body).arrayBuffer());
          uploads.get(uploadId)!.parts.set(partNumber, bytes);
          return { etag: `etag-${partNumber}` };
        },
        async complete(parts: Array<{ partNumber: number }>) {
          const session = uploads.get(uploadId)!;
          const size = parts.reduce((total, part) => total + (session.parts.get(part.partNumber)?.length ?? 0), 0);
          const bytes = new Uint8Array(size);
          let offset = 0;
          for (const part of parts) {
            const chunk = session.parts.get(part.partNumber)!;
            bytes.set(chunk, offset);
            offset += chunk.length;
          }
          objects.set(key, { body: bytes, customMetadata: session.metadata, contentType: "image/png" });
          uploads.delete(uploadId);
          return { size, customMetadata: session.metadata };
        },
        async abort() { uploads.delete(uploadId); },
      };
    },
    resumeMultipartUpload(key: string, uploadId: string) {
      const session = uploads.get(uploadId);
      if (!session || session.key !== key) throw new Error("multipart session missing");
      return {
        uploadId,
        async uploadPart(partNumber: number, body: ReadableStream) {
          const bytes = new Uint8Array(await new Response(body).arrayBuffer());
          session.parts.set(partNumber, bytes);
          return { etag: `etag-${partNumber}` };
        },
        async complete(parts: Array<{ partNumber: number }>) {
          const size = parts.reduce((total, part) => total + (session.parts.get(part.partNumber)?.length ?? 0), 0);
          const bytes = new Uint8Array(size);
          let offset = 0;
          for (const part of parts) {
            const chunk = session.parts.get(part.partNumber)!;
            bytes.set(chunk, offset);
            offset += chunk.length;
          }
          objects.set(key, { body: bytes, customMetadata: session.metadata, contentType: "image/png" });
          uploads.delete(uploadId);
          return { size, customMetadata: session.metadata };
        },
        async abort() { uploads.delete(uploadId); },
      };
    },
  };
  return { env: { MEDIA_BUCKET: bucket } as unknown as Env, objects, uploads };
}

describe("generic R2 multipart media upload", () => {
  it("persists a session, accepts a part, and completes idempotently", async () => {
    const { env, objects } = fakeEnv();
    const create = await handleMediaMultipart(request("/media/multipart", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        operationId: OP, kind: "image", contentType: "image/png",
        extension: "png", sizeBytes: PNG.length,
      }),
    }), env, "owner-1", async () => true);
    expect(create?.status).toBe(200 + 1);
    const session = await create!.json() as { uploadId: string; key: string };
    expect(session.key).toBe(`images/owner-1/${OP}.png`);

    const retryCreate = await handleMediaMultipart(request("/media/multipart", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        operationId: OP, kind: "image", contentType: "image/png",
        extension: "png", sizeBytes: PNG.length,
      }),
    }), env, "owner-1", async () => true);
    expect((await retryCreate!.json() as { uploadId: string }).uploadId).toBe(session.uploadId);

    const part = await handleMediaMultipart(request(`/media/multipart/${OP}/1`, {
      method: "PUT",
      headers: { "content-type": "image/png", "content-length": String(PNG.length) },
      body: PNG,
    }), env, "owner-1", async () => true);
    expect(part?.status).toBe(201);

    const complete = await handleMediaMultipart(request(`/media/multipart/${OP}/complete`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}",
    }), env, "owner-1", async () => true);
    expect(complete?.status).toBe(201);
    expect((await complete!.json() as { status: string }).status).toBe("completed");

    const retryComplete = await handleMediaMultipart(request(`/media/multipart/${OP}/complete`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: "{}",
    }), env, "owner-1", async () => true);
    expect(retryComplete?.status).toBe(200);
    expect(objects.has(session.key)).toBe(true);
  });

  it("aborts an unfinished multipart session and rejects later part writes", async () => {
    const { env } = fakeEnv();
    const create = await handleMediaMultipart(request("/media/multipart", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        operationId: OP, kind: "image", contentType: "image/png",
        extension: "png", sizeBytes: 8,
      }),
    }), env, "owner-1", async () => true);
    expect(create?.status).toBe(201);

    const aborted = await handleMediaMultipart(request(`/media/multipart/${OP}/abort`, {
      method: "DELETE",
    }), env, "owner-1", async () => true);
    expect(aborted?.status).toBe(204);

    const latePart = await handleMediaMultipart(request(`/media/multipart/${OP}/1`, {
      method: "PUT",
      headers: { "content-type": "image/png", "content-length": "8" },
      body: PNG,
    }), env, "owner-1", async () => true);
    expect(latePart?.status).toBe(410);
  });

  it("rejects an invalid file signature and unauthorized conversation scope", async () => {
    const { env } = fakeEnv();
    const invalid = await handleMediaMultipart(request("/media/multipart", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        operationId: OP, kind: "image", contentType: "image/png",
        extension: "png", sizeBytes: 4, scopeType: "groups", scopeId: "g1",
      }),
    }), env, "owner-1", async () => false);
    expect(invalid?.status).toBe(403);

    const create = await handleMediaMultipart(request("/media/multipart", {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({
        operationId: OP, kind: "image", contentType: "image/png",
        extension: "png", sizeBytes: 8,
      }),
    }), env, "owner-1", async () => true);
    const bad = await handleMediaMultipart(request(`/media/multipart/${OP}/1`, {
      method: "PUT",
      headers: { "content-type": "image/png", "content-length": "8" },
      body: new TextEncoder().encode("not-png!"),
    }), env, "owner-1", async () => true);
    expect(create?.status).toBe(201);
    expect(bad?.status).toBe(415);
  });

  it("removes completed session records after the retention window", async () => {
    const { env, objects } = fakeEnv();
    const key = "_media-upload-sessions/owner-1/123e4567-e89b-42d3-a456-426614174000.json";
    const now = Date.now();
    objects.set(key, {
      body: JSON.stringify({
        version: 1, uid: "owner-1", operationId: OP,
        key: "images/owner-1/123e4567-e89b-42d3-a456-426614174000.png",
        kind: "image", contentType: "image/png", extension: "png",
        sizeBytes: 8, uploadId: "upload-completed", parts: [],
        status: "completed", createdAt: now - 8 * 24 * 60 * 60 * 1000,
        updatedAt: now - 8 * 24 * 60 * 60 * 1000,
      }),
    });
    const result = await cleanupExpiredMediaUploadSessions(env, now);
    expect(result).toEqual({ inspected: 1, removed: 1, aborted: 0 });
    expect(objects.has(key)).toBe(false);
  });
});
