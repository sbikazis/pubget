# Kirari 1.0 — Operations and verification

## Product surfaces

- The Reels tab opens the independent Kirari feed and upload flow.
- Home includes a trending Kirari discovery rail.
- Creator profiles show published Kirari videos only when the profile's Works section is visible to the viewer.
- Canonical `/reel/:id` links resolve to the legacy Edits detail page when the ID belongs to Edits, otherwise to Kirari.
- Canonical `/audio/:id` pages include Kirari reuse attribution and videos using that track.
- Canonical `/hashtag/:tag` pages include Kirari videos.
- Feed and detail surfaces link to creator profiles, audio pages and shareable reel URLs.
- Public reels, comments, audio metadata, hashtag pages and the For You/Trending feeds are readable by guests. Interactions, Following, saved reels, uploads and analytics still require a Firebase account.

## Editor and processing

The Flutter editor stores trim start/end, speed (0.5×–2×), one of five color looks, optional text overlay (80 characters maximum), cover timestamp, caption, hashtags and an optional licensed audio track. The server revalidates editor settings and renders 360p, 540p and 720p vertical MP4 renditions with FFmpeg. It generates the cover frame server-side.

When a track is selected, the server mixes it with source audio (source at 25%, selected track at 85%) when the source contains audio; otherwise the selected track becomes the output audio. Speed changes are applied to both audio streams. The selected track's title, artist, license, attribution and source creator are copied into the published reel's `audioAttribution` field.

**Deployment caveat:** the full FFmpeg pipeline is registered in `functions/index.js`. The deployed Worker currently sets `sourceFallback: true` because the Firebase project has been on the Spark plan; that path publishes the original object as a single 540p rendition and refuses edits that require rendering. It is a deliberate degraded availability path, **not** proof that the locked 360/540/720 rendering contract is live. Production acceptance requires a runtime capable of running `kirariPipeline` (Blaze/Cloud Run or an equivalent Worker-side renderer) and a verified publish from that path.

## Curated audio catalog

Audio is admin-curated. Store each approved file at `kirari-audio/{audioId}/audio.mp3` (the Storage rule also accepts m4a, aac and ogg). The file must be audio MIME and no larger than 25 MB. Then call `publishKirariAudioTrack` with an authenticated Firebase user carrying the `admin: true` custom claim and the fields:
- `audioId`, `title`, `artist`, `license`, `attribution`, `audioPath`
- optional `creatorId`
- `allowReuse: true`
- `approved: true` only after confirming the license permits reuse and the attribution is accurate.

The callable verifies the object exists and its MIME/size. The public catalog returns only approved tracks with reuse enabled. Client writes to the catalog are denied. Storage writes are admin-only; reads are available only for approved, reusable tracks.

## Moderation and abuse controls

- Caption and comment text pass the existing text moderation filter. Sticker comments accept only the 12 keys in the original Pubget sticker catalog (`lib/features/groups/data/sticker_catalog.dart`); user-local sticker keys are rejected so a comment never renders as a broken asset on another device.
- A creator cannot create more than one active upload session; upload quota is 10 sessions per UTC day and source file size is capped at 500 MB.
- Upload idempotency keys are format-validated. Canceling an upload releases its active lock, idempotency key and quota slot.
- Duplicate storage-finalize processing is guarded by a ten-minute processing lease.
- Comments are rate-limited to one every two seconds per account.
- Interactions and counters are server-authoritative. Guests can watch but cannot earn playback credit or write counters; a playback session is bound to the authenticated viewer, heartbeat credit is capped by elapsed server time. A qualified view requires at least three seconds; completion is recorded at 95%.
- A user can mute creators or mark videos not interested. Blocked creators, muted creators and negative-feedback videos are excluded from For You.
- Three unique reports queue a reel or comment for review. Admin-only `getKirariModerationQueue` and `reviewKirariContent` support approve/reject decisions. Storage playback is gated on approved publication.
- An owner whose reel is in review, restricted or removed can submit one active appeal through `submitKirariAppeal` with a bounded reason and optional https evidence URL. `getKirariAppealStatus` is private to the owner; a resolved appeal cannot be reopened for seven days. `resolveKirariAppeal` requires `admin: true`, restores an approved reel to the canonical `published` state and records the review note. The canonical `/reel/:id` page sends optional identity only for its own read: owners see their real state, reason and appeal action, while guests and other users still receive `not-found`. Restricted/removed reels are metadata-only on that page because signed media deliberately refuses them.

**Moderation limitation:** automated moderation is still text-based with a manual admin queue. There is no automated visual/audio classification yet; the appeal path is server-side and does not by itself provide a polished creator UI.

## Playback and upload recovery

The app now registers an app-scoped `KirariUploadManager` and a global status bar. The editor persists its durable source path and complete metadata before enqueueing; the manager serializes jobs, persists the idempotency key/session identity, tracks Uploading → Processing → Preparing → Published/Failed, and reconciles processing jobs when the app resumes. Leaving the editor route no longer owns the upload operation. Multipart part retries use bounded exponential backoff for transport failures, 408/425/429 and 5xx responses; retrying a part reuses its part number and source byte range.


- Feed playback measures a small HTTP byte-range sample, chooses 360p/540p/720p using measured throughput, and caches the estimate for five minutes. The chosen source must be a published rendition; the Worker signs short-lived URLs without exposing the R2 bucket.
- At most one next-video controller is prefetched; it is disposed when the active item changes.
- Source bytes are uploaded to R2 through authenticated Worker multipart endpoints. The client persists the upload ID, confirmed part numbers/ETags, local source fingerprint, reel ID, idempotency key and editor settings. After process death it resumes from the first unconfirmed part.
- Worker multipart-session creation is idempotent per owner/reel and declared size; a lost create response returns the same upload ID. Expired sessions are explicitly replaced, and stale session records are removed by the scheduled Worker cleanup.
- A `HEAD /kirari/multipart/:reelId` check detects an already-completed object so a crash between transfer completion and callable finalization does not duplicate the media transfer.
- A changed/missing source file or an expired multipart upload cannot safely continue; the client aborts and starts a fresh session for the same reel ID and object path. This is foreground-resumable recovery, not an OS-managed background transfer while the app is terminated.

## Server-managed moderation and audio operations

The `/admin/kirari-moderation` route provides the review screen. Queue previews use five-minute signed URLs returned only to an admin caller. `publishKirariAudioTrack`, `getKirariModerationQueue`, `reviewKirariContent` and `resolveKirariAppeal` require the Firebase Auth custom claim `admin: true`. Grant that claim only to trusted operators. The functions do not grant admin privileges themselves.

The Functions deploy workflow uses Node 22 and `firebase-tools@15.38.1` because Firebase decommissioned the Node 20 runtime. On failure it publishes split, sanitized CLI annotations (`Key lines`, `Final log`, `Tail`) because raw job logs require repository sign-in and workflow annotations are capped near 4,096 characters. When the CLI reports `BILLING_DISABLED`, the job emits a public warning and exits successfully: Firebase Functions 2nd gen cannot deploy without a billing-enabled project, so CI stays green while the Worker-backed Kirari routes continue serving. This skip is documented in `docs/KIRARI_CONTRACT_AUDIT.md` and is not production deployment evidence.

## CI scope and known repository baseline

The Kirari workflow requires the Kirari-scoped Flutter analysis and integration test, Functions checks/unit tests, and Kirari Firestore/Storage emulator tests to pass. The repository-wide Android debug build is intentionally not run in this workflow: the base branch already has compile errors in legacy chat/groups files outside Kirari, and building the whole application can hang without providing a meaningful Kirari signal. This does not mean the Android build passed. Resolve those unrelated baseline errors in their separately scoped workstream and run a full Android build before claiming a clean full-application build.

## Verification commands

From the repository root:

```bash
cd functions
npm ci
npm run check
npm test
```

With Java available and Firebase emulators running for Firestore + Storage:

```bash
cd functions
npm run test:rules
npm run test:storage-rules
```

From the Flutter repository root:

```bash
flutter pub get
flutter analyze
flutter test
flutter build apk --debug
```

Do not mark Kirari production-ready until all commands pass in CI and the deployed Firebase project has the matching Firestore indexes and Storage/Firestore rules. The PR workflow is intended to run the same checks without deploying production services.
