import type { Env } from "./index.ts";

type UploadPart = { partNumber: number; etag: string };
type Session = {
  version: 1;
  uid: string;
  operationId: string;
  key: string;
  kind: string;
  contentType: string;
  extension: string;
  sizeBytes: number;
  uploadId: string;
  parts: UploadPart[];
  status: "uploading" | "completed" | "aborted";
  createdAt: number;
  updatedAt: number;
};

const MAX_PART_BYTES = 16 * 1024 * 1024;
const MAX_PARTS = 10000;
const MAX_AGE_MS = 7 * 24 * 60 * 60 * 1000;

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "access-control-allow-origin": "*",
      "cache-control": "no-store",
    },
  });
}

function sessionKey(uid: string, operationId: string): string {
  return `_media-upload-sessions/${uid}/${operationId}.json`;
}

function validOperationId(value: string): boolean {
  return /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/i.test(value);
}

function validKind(value: string): value is "image" | "reels" | "audio" | "documents" {
  return ["image", "reels", "audio", "documents"].includes(value);
}

function extensionMatches(kind: Session["kind"], extension: string, contentType: string): boolean {
  const allowed: Record<string, Record<string, string>> = {
    image: { jpg: "image/jpeg", jpeg: "image/jpeg", png: "image/png", webp: "image/webp", gif: "image/gif" },
    reels: { mp4: "video/mp4", webm: "video/webm", mov: "video/quicktime" },
    audio: { mp3: "audio/mpeg", aac: "audio/aac", ogg: "audio/ogg", m4a: "audio/mp4" },
    documents: { pdf: "application/pdf" },
  };
  return allowed[kind]?.[extension] === contentType;
}


function safeMediaKey(key: string): boolean {
  const segments = key.split("/");
  if (segments.length === 3) {
    const [folder, uid, file] = segments;
    return ["images", "reels", "audio", "documents"].includes(folder) &&
      /^[A-Za-z0-9_-]{1,128}$/.test(uid) &&
      /^[A-Za-z0-9_-]{36}\.[a-z0-9]{2,5}$/.test(file);
  }
  if (segments.length !== 4) return false;
  const [scope, scopeId, uid, file] = segments;
  return ["groups", "privateChats"].includes(scope) &&
    /^[A-Za-z0-9_:-]{1,320}$/.test(scopeId) &&
    /^[A-Za-z0-9_-]{1,128}$/.test(uid) &&
    /^[A-Za-z0-9_-]{36}\.[a-z0-9]{2,5}$/.test(file);
}

function validSignature(kind: string, contentType: string, bytes: Uint8Array): boolean {
  const ascii = (start: number, length: number) =>
    String.fromCharCode(...bytes.slice(start, start + length));
  if (kind === "image") {
    if (contentType === "image/jpeg") return bytes.length >= 3 && bytes[0] === 255 && bytes[1] === 216 && bytes[2] === 255;
    if (contentType === "image/png") return bytes.length >= 8 && [0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a].every((value, index) => bytes[index] === value);
    if (contentType === "image/gif") return bytes.length >= 6 && ["GIF87a", "GIF89a"].includes(ascii(0, 6));
    if (contentType === "image/webp") return bytes.length >= 12 && ascii(0, 4) === "RIFF" && ascii(8, 4) === "WEBP";
    return false;
  }
  if (kind === "documents") return contentType === "application/pdf" && bytes.length >= 5 && ascii(0, 5) === "%PDF-";
  if (kind === "reels") {
    if (contentType === "video/webm") return bytes.length >= 4 && bytes[0] === 0x1a && bytes[1] === 0x45 && bytes[2] === 0xdf && bytes[3] === 0xa3;
    return bytes.length >= 12 && ascii(4, 4) === "ftyp";
  }
  if (contentType === "audio/mpeg") return bytes.length >= 2 && ((ascii(0, 3) === "ID3") || (bytes[0] === 255 && (bytes[1] & 0xe0) === 0xe0));
  if (contentType === "audio/aac") return bytes.length >= 2 && bytes[0] === 255 && (bytes[1] & 0xf6) === 0xf0;
  if (contentType === "audio/ogg") return bytes.length >= 4 && ascii(0, 4) === "OggS";
  if (contentType === "audio/mp4") return bytes.length >= 12 && ascii(4, 4) === "ftyp";
  return false;
}

async function readSession(env: Env, uid: string, operationId: string): Promise<Session | null> {
  const object = await env.MEDIA_BUCKET.get(sessionKey(uid, operationId));
  if (!object) return null;
  try {
    const value = await object.json<Session>();
    if (value.version !== 1 || value.uid !== uid || value.operationId !== operationId) return null;
    return value;
  } catch {
    return null;
  }
}

async function saveSession(env: Env, session: Session): Promise<void> {
  session.updatedAt = Date.now();
  await env.MEDIA_BUCKET.put(
    sessionKey(session.uid, session.operationId),
    JSON.stringify(session),
    { httpMetadata: { contentType: "application/json", cacheControl: "private, no-store" } },
  );
}


async function reconcileCompletedObject(env: Env, session: Session): Promise<boolean> {
  if (session.status === "completed") return true;
  const object = await env.MEDIA_BUCKET.head(session.key);
  if (!object || object.size !== session.sizeBytes ||
      object.customMetadata?.operationId !== session.operationId ||
      object.customMetadata?.uploadedBy !== session.uid) return false;
  session.status = "completed";
  await saveSession(env, session);
  return true;
}

export async function cleanupExpiredMediaUploadSessions(
  env: Env,
  now = Date.now(),
): Promise<{ inspected: number; removed: number; aborted: number }> {
  const listed = await env.MEDIA_BUCKET.list({ prefix: "_media-upload-sessions/", limit: 1000 });
  let inspected = 0;
  let removed = 0;
  let aborted = 0;
  for (const item of listed.objects) {
    inspected++;
    const object = await env.MEDIA_BUCKET.get(item.key);
    if (!object) continue;
    let session: Session;
    try { session = await object.json<Session>(); }
    catch { continue; }
    if (!Number.isFinite(session.updatedAt) || now - session.updatedAt <= MAX_AGE_MS) continue;
    if (session.status === "uploading") {
      try {
        await env.MEDIA_BUCKET.resumeMultipartUpload(session.key, session.uploadId).abort();
        aborted++;
      } catch {
        // R2 may already have expired the multipart upload.
      }
    }
    await env.MEDIA_BUCKET.delete(item.key);
    removed++;
  }
  return { inspected, removed, aborted };
}

function responseSession(session: Session, status = 200): Response {
  return json({
    operationId: session.operationId,
    key: session.key,
    uploadId: session.uploadId,
    status: session.status,
    sizeBytes: session.sizeBytes,
    parts: session.parts,
  }, status);
}

/**
 * Authenticated generic R2 multipart upload protocol.
 * The session record is stored in R2, so app restarts do not depend on a
 * Worker isolate's memory. Every operation is scoped to the authenticated UID.
 */
export async function handleMediaMultipart(
  request: Request,
  env: Env,
  uid: string,
  authorizeScope: (scopeType: string, scopeId: string) => Promise<boolean>,
): Promise<Response | null> {
  const url = new URL(request.url);
  if (!url.pathname.startsWith("/media/multipart")) return null;
  const parts = url.pathname.split("/").filter(Boolean);
  if (parts.length < 2 || parts.length > 4 || parts[0] !== "media" || parts[1] !== "multipart") {
    return json({ error: "Invalid upload route." }, 400);
  }

  if (parts.length === 2 && request.method === "POST") {
    let body: Record<string, unknown>;
    try { body = await request.json() as Record<string, unknown>; }
    catch { return json({ error: "Invalid upload session request." }, 400); }
    const operationId = String(body.operationId ?? "");
    const kind = String(body.kind ?? "");
    const contentType = String(body.contentType ?? "");
    const extension = String(body.extension ?? "").toLowerCase();
    const sizeBytes = Number(body.sizeBytes);
    const scopeType = body.scopeType == null ? "" : String(body.scopeType);
    const scopeId = body.scopeId == null ? "" : String(body.scopeId);
    const limits: Record<string, number> = {
      image: 10 * 1024 * 1024,
      reels: 100 * 1024 * 1024,
      audio: 50 * 1024 * 1024,
      documents: 25 * 1024 * 1024,
    };
    if (!validOperationId(operationId) || !validKind(kind) ||
        !extensionMatches(kind, extension, contentType) ||
        !Number.isSafeInteger(sizeBytes) || sizeBytes <= 0 || sizeBytes > (limits[kind] ?? 0) ||
        Boolean(scopeType) !== Boolean(scopeId) ||
        (scopeType && !["groups", "privateChats"].includes(scopeType))) {
      return json({ error: "Invalid media upload parameters." }, 400);
    }
    if (scopeType && !await authorizeScope(scopeType, scopeId)) {
      return json({ error: "Conversation access is not permitted." }, 403);
    }

    const existing = await readSession(env, uid, operationId);
    if (existing) {
      await reconcileCompletedObject(env, existing);
      if (existing.kind !== kind || existing.contentType !== contentType ||
          existing.extension !== extension || existing.sizeBytes !== sizeBytes) {
        return json({ error: "Upload operation ID is already bound to different media." }, 409);
      }
      if (Date.now() - existing.createdAt > MAX_AGE_MS && existing.status === "uploading") {
        try { await env.MEDIA_BUCKET.resumeMultipartUpload(existing.key, existing.uploadId).abort(); } catch { /* expired */ }
        existing.status = "aborted";
        await saveSession(env, existing);
      }
      return responseSession(existing);
    }

    const folder = kind === "image" ? "images" : kind;
    const key = scopeType
      ? `${scopeType}/${scopeId}/${uid}/${operationId}.${extension}`
      : `${folder}/${uid}/${operationId}.${extension}`;
    if (!safeMediaKey(key)) return json({ error: "Invalid media object key." }, 400);
    const upload = await env.MEDIA_BUCKET.createMultipartUpload(key, {
      httpMetadata: { contentType, cacheControl: "private, no-store" },
      customMetadata: {
        uploadedBy: uid,
        mediaKind: kind,
        operationId,
        declaredSizeBytes: String(sizeBytes),
        ...(scopeType ? { scopeType, scopeId } : {}),
      },
    });
    const session: Session = {
      version: 1, uid, operationId, key, kind, contentType, extension,
      sizeBytes, uploadId: upload.uploadId, parts: [], status: "uploading",
      createdAt: Date.now(), updatedAt: Date.now(),
    };
    try {
      await saveSession(env, session);
    } catch (error) {
      try { await upload.abort(); } catch { /* R2 will expire the orphaned handle. */ }
      throw error;
    }
    return responseSession(session, 201);
  }

  const operationId = parts[2] ?? "";
  if (!validOperationId(operationId)) return json({ error: "Invalid upload operation ID." }, 400);
  const session = await readSession(env, uid, operationId);
  if (!session) return json({ error: "Upload session not found." }, 404);
  await reconcileCompletedObject(env, session);
  if (session.status === "aborted") return json({ error: "Upload session was aborted." }, 410);

  const scopeParts = session.key.split("/");
  if (scopeParts.length === 4 &&
      ["groups", "privateChats"].includes(scopeParts[0]) &&
      !await authorizeScope(scopeParts[0], scopeParts[1])) {
    return json({ error: "Conversation access is not permitted." }, 403);
  }

  if (parts.length === 3 && request.method === "GET") return responseSession(session);

  if (parts.length === 4 && request.method === "PUT") {
    if (session.status !== "uploading") return json({ error: "Upload is already finalized." }, 409);
    const partNumber = Number(parts[3]);
    const contentLength = Number(request.headers.get("content-length"));
    if (!Number.isInteger(partNumber) || partNumber < 1 || partNumber > MAX_PARTS ||
        !request.body || !Number.isSafeInteger(contentLength) || contentLength <= 0 ||
        contentLength > MAX_PART_BYTES) {
      return json({ error: "Invalid multipart chunk." }, 400);
    }
    const expectedPartCount = Math.ceil(session.sizeBytes / (8 * 1024 * 1024));
    if (partNumber > expectedPartCount) return json({ error: "Part number exceeds declared file size." }, 400);
    const expectedLength = partNumber === expectedPartCount
      ? session.sizeBytes - (partNumber - 1) * 8 * 1024 * 1024
      : 8 * 1024 * 1024;
    if (contentLength !== expectedLength) return json({ error: "Multipart chunk size is inconsistent." }, 400);

    let stream = request.body;
    if (partNumber === 1) {
      const reader = stream.getReader();
      const chunks: Uint8Array[] = [];
      let length = 0;
      while (length < 16) {
        const next = await reader.read();
        if (next.done) break;
        chunks.push(next.value);
        length += next.value.length;
      }
      const prefix = new Uint8Array(Math.min(length, 16));
      let offset = 0;
      for (const chunk of chunks) {
        const take = Math.min(chunk.length, prefix.length - offset);
        if (take <= 0) break;
        prefix.set(chunk.subarray(0, take), offset);
        offset += take;
      }
      if (!validSignature(session.kind, session.contentType, prefix)) {
        await reader.cancel();
        return json({ error: "The uploaded file signature does not match its media type." }, 415);
      }
      stream = new ReadableStream<Uint8Array>({
        start(controller) { for (const chunk of chunks) controller.enqueue(chunk); },
        async pull(controller) {
          const next = await reader.read();
          if (next.done) controller.close();
          else controller.enqueue(next.value);
        },
        cancel(reason) { return reader.cancel(reason); },
      });
    }

    const upload = env.MEDIA_BUCKET.resumeMultipartUpload(session.key, session.uploadId);
    const part = await upload.uploadPart(partNumber, stream);
    const saved = session.parts.filter((item) => item.partNumber !== partNumber);
    saved.push({ partNumber, etag: part.etag });
    saved.sort((a, b) => a.partNumber - b.partNumber);
    session.parts = saved;
    await saveSession(env, session);
    return json({ partNumber, etag: part.etag }, 201);
  }

  if (parts.length === 4 && parts[3] === "complete" && request.method === "POST") {
    if (session.status === "completed") return json({ key: session.key, sizeBytes: session.sizeBytes, status: "completed" }, 200);
    const count = Math.ceil(session.sizeBytes / (8 * 1024 * 1024));
    if (session.parts.length !== count ||
        session.parts.some((part, index) => part.partNumber !== index + 1)) {
      return json({ error: "Upload is missing one or more confirmed parts." }, 409);
    }
    const upload = env.MEDIA_BUCKET.resumeMultipartUpload(session.key, session.uploadId);
    const object = await upload.complete(session.parts);
    if (object.size !== session.sizeBytes) {
      await env.MEDIA_BUCKET.delete(session.key);
      session.status = "aborted";
      await saveSession(env, session);
      return json({ error: "Completed object size does not match the declared size." }, 400);
    }
    session.status = "completed";
    await saveSession(env, session);
    return json({ key: session.key, sizeBytes: object.size, status: "completed" }, 201);
  }

  if (parts.length === 4 && parts[3] === "abort" && request.method === "DELETE") {
    if (session.status === "uploading") {
      await env.MEDIA_BUCKET.resumeMultipartUpload(session.key, session.uploadId).abort();
      session.status = "aborted";
      await saveSession(env, session);
    }
    return new Response(null, { status: 204, headers: { "access-control-allow-origin": "*" } });
  }
  return json({ error: "Unsupported media multipart operation." }, 405);
}
