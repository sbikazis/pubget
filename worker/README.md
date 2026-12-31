# Pubget media Worker

This Worker stores media bytes in the private Cloudflare R2 bucket `pubget-media`.
The deployed Worker name is `pubget-media` and the default app endpoint is
`https://pubget-media.pubget.workers.dev`.

## Endpoints

- `GET /health`: deployment health check.
- `POST /media/multipart`: creates or reuses an authenticated, idempotent R2 multipart session.
- `GET /media/multipart/{operationId}`: reconciles session state and confirmed part ETags.
- `PUT /media/multipart/{operationId}/{partNumber}`: streams one 8 MiB part to R2.
- `POST /media/multipart/{operationId}/complete`: finalizes the object after every part is confirmed.
- `DELETE /media/multipart/{operationId}/abort`: cancels an unfinished upload.
- `POST /upload` and `GET /presign` remain available for legacy clients during migration.
- `GET /resolve?key=...`: returns a 10-minute signed playback URL.
- `GET|HEAD /media/{key}`: streams a signed URL, including byte-range requests
  for video playback.
- `DELETE /media/{key}`: owner-only deletion.

## Required secret

Set a cryptographically random 32-byte hexadecimal secret. Do not commit it,
add it to Flutter defines, or place it in source control:

```sh
openssl rand -hex 32 | npx wrangler secret put MEDIA_SIGNING_SECRET
```

The Worker needs the R2 bucket binding and
`FIREBASE_PROJECT_ID=pubget-aaf27`. Firebase Authentication remains the
identity provider; Firebase Storage is not the media-byte destination.

Kirari's private FFmpeg-to-R2 bridge uses Google service identity, not a
shared application secret. Firebase Functions Gen 2 requests a short-lived
Google-signed ID token from the Cloud Run metadata server with
`audience=https://pubget-media.pubget.workers.dev` and `format=full`.
The Worker validates the Google signature, issuer, exact audience, verified
service-account email, and token lifetime. The current source configuration
allows the project's default Gen 2 runtime account
`452313838148-compute@developer.gserviceaccount.com`. If a different runtime
service account is configured outside this source, update the allowlisted
email before deploying. No `KIRARI_R2_SERVICE_SECRET` is required by this
code path; `MEDIA_SIGNING_SECRET` remains required for signed media URLs.

## Deploy

```sh
npx wrangler deploy --config worker/wrangler.toml
```

## Security and rollout notes

- The bucket is private; do not enable public bucket access.
- Firebase ID tokens are verified against Google's Secure Token signing keys.
- The Worker enforces content-type, extension, size, owner, expiry, and
  leading-byte file-signature checks for multipart and streamed direct uploads.
- Generic R2 multipart sessions are stored as private R2 control objects, scoped
  to the authenticated UID and a client operation UUID. Part ETags are persisted
  after each accepted part; retries reconcile with the Worker before retransmitting.
  Abandoned session records and multipart handles are cleaned after seven days.
- Signed playback URLs are bearer URLs and expire after ten minutes. Avoid
  logging their query strings.
- Generic keys (`images/{uid}/{file}`, `reels/{uid}/{file}`,
  `audio/{uid}/{file}`) are owner-scoped. Other signed-in users can resolve
  image keys only when a public profile, published group, or published event
  explicitly references the key. Event callables maintain a `mediaKeys` index
  for nested poll-option images; drafts and deleted events are not exposed.
- Conversation keys use `groups/{groupId}/{uid}/{file}` or
  `privateChats/{chatId}/{uid}/{file}`. Upload and resolve requests re-check
  the caller's Firebase ID token against Firestore Security Rules: group root
  plus membership document for groups, and participant access for private
  chats. The object metadata must also match the requested scope.
- Signed playback URLs are bearer URLs and expire after ten minutes. Avoid
  logging their query strings.
- Chat metadata is registered in Firestore only after the Worker accepts the
  R2 upload. Group/private message callables still enforce sender ownership,
  ready status, media type, and the existing messaging policy.
- Group and private-chat uploads (images, video, and audio), profile
  avatar/cover uploads, group images, and event poll-option images use the
  authenticated R2 upload path. Conversation access is checked against
  Firestore membership/participant rules.
- Kirari source videos, custom cover sources, processed renditions, generated
  covers, and approved audio assets use the private R2 adapter. Unmarked
  legacy Kirari records retain the Firebase Storage read/finalize path.
- Edits/Reels source uploads, FFmpeg renditions, and thumbnails use the
  authenticated Edits routes and private R2 service bridge in the
  feat/r2-edits-mainline change. Legacy Edits continue to use Firebase
  Storage reads and the legacy object-finalize trigger until separately
  verified.
- Chat video attachments currently retain the original R2 object and a neutral
  poster; the legacy Firebase Storage group-media pipeline is not an R2
  thumbnail/transcode worker. Do not describe chat-video derivatives as
  migrated.
- Fan Works image/PDF uploads still use the Firebase/GCS signed-upload flow.
  PDF role/visibility checks and its upload/read lifecycle need a dedicated R2
  route before this path can move safely.
- Audio extracted by the legacy audioDomain path and legacy sticker/chat
  background services also require a separate live-call-site audit before
  moving or retiring them.
- Existing Firebase Storage objects are legacy data. Keep legacy readers and
  retention paths intact; do not delete or bulk-migrate source objects in this
  phase.


## Firebase Storage legacy backfill

The separately documented migration runner is implemented in
`src/storageMigration.ts`. It uses Firestore as its durable manifest and
cursor store; it does not require KV. The R2 bucket remains private.

Admin routes (Firebase ID token with verified email, `admin: true` custom
claim, and reauthentication within five minutes):

- `GET /_admin/storage-migration/status`
- `POST /_admin/storage-migration/inventory`
- `POST /_admin/storage-migration/copy`
- `POST /_admin/storage-migration/retry`
- `POST /_admin/storage-migration/reset-copy-cursor`

Set `FIREBASE_STORAGE_BUCKET` to the verified bucket name only after review.
The Worker service account needs bucket-scoped read-only GCS list/get
permissions. See [the backfill runbook](../docs/FIREBASE_STORAGE_R2_BACKFILL.md)
for IAM setup, dry-run, resume, verification, rollback, and manual gates.

The runner copies each GCS generation to the same key in R2, hashes the source
and R2 destination with streaming SHA-256, and marks the Firestore manifest
`verified` only after exact size/hash equality. It never deletes or modifies
Firebase Storage source objects. Existing R2 keys without the migration marker
are conflicts and are never overwritten. Firebase download-token metadata is
not copied into R2.
