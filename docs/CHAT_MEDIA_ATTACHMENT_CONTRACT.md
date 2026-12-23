# Chat Media & Attachment Lifecycle Contract

## Supported attachment types

| Message type | Accepted formats | Maximum size | Processing |
|---|---|---:|---|
| Image | JPEG, PNG, WebP, GIF | 10 MiB | Thumbnail and medium rendition for raster images |
| Video | MP4, WebM, MOV | 100 MiB | Thumbnail generation |
| Audio / voice | MP3, AAC, OGG, M4A | 10 MiB | Original object; voice duration is capped at 60 seconds |
| Document | PDF | 25 MiB | Original object; opened through the authorized download URL |

Office archives and arbitrary binary files are not accepted. The Worker checks the declared MIME type, extension, byte signature, and size; the client picker is not a security boundary.

## Upload and registration

1. The client requests a scoped upload capability from the Worker.
2. The Worker authorizes the authenticated group member or private-chat participant.
3. The Worker validates MIME, extension, size, and leading bytes before writing to the private R2 bucket.
4. The client registers the completed object through `registerChatMedia`.
5. The Worker verifies object metadata (uploader, scope, media kind), then writes server-owned media metadata.
6. The message callable accepts only a ready media record owned by the sender and belonging to the same conversation.

A failed registration asks the Worker to enqueue durable cleanup for the uploaded object. Direct deletion is only a fallback if that cleanup callable is unavailable.

## Read and download

Chat messages store R2 object keys, not public URLs. A viewer must obtain a short-lived Worker URL. The Worker verifies conversation access and confirms the requested key is the record's original, thumbnail, or medium path. R2 itself remains private.

## Derivative processing and deletion

- Original readiness is independent from image/video derivative readiness.
- Derivative processing claims and finalizes work transactionally only while the media record remains ready.
- Group and private-chat media triggers retry transient processing failures.
- Partial derivative outputs are deleted on failure.
- Cleanup jobs include deterministic derivative names even if Firestore has not recorded those paths yet.
- A deletion that wins a race prevents metadata resurrection; any late derivative outputs are removed.
- Group Storage rules reject uploads after `deletionPending` is set.

## Failure semantics

Upload and registration failures never create a chat message. A send retry reuses the stable message ID. Cleanup is idempotent and is stored in the `chatMediaCleanup` outbox for Worker retries. A media object is not exposed by the client until server registration and message authorization succeed.
