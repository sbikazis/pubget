# Kirari — Session 7 Social Interactions, Comments, Audio & Hashtags Audit

Date: 2027-01-02
Branch: `audit/kirari-complete-system-rebuild`
PR: #273

## Audit findings

| Area | Source evidence | Status / defect |
|---|---|---|
| Reel likes/saves/shares | `kirariDomain.action` uses per-user action documents and transactions; Flutter toggles optimistically | Server counters are transactionally idempotent. UI does not serialize rapid taps, so out-of-order optimistic rollback can overwrite a newer state. Share action is not surfaced in the feed controls. |
| Respect | Feed calls the shared `giveRespect` social callable | Existing shared social path; Kirari has no dedicated counter projection. Verify its permission/rate-limit contract with social tests. |
| Block/mute/not interested | Feed action, `setCreatorMute`, social block graph and recommendation exclusion | Server feed filtering exists. Mute and Not Interested are distinct controls; block is inherited from social graph. Client mute failures are currently not surfaced consistently. |
| Comments/replies | `addComment`, `commentAction`, `getComments` | Comment creation uses a random document ID, so a retry after a lost response can duplicate a comment. Pinning does not enforce the declared maximum of three. Comment pagination uses a document cursor and pinned projection, but the Flutter client only exposes text/sticker creation and reloads after every action. |
| Mentions | Upload caption mentions resolve canonical public profiles | Comment creation has no mention payload or canonical resolution; mention support is incomplete for comments. |
| Stickers | Shared sticker catalog validated by server | Catalog validation exists; sticker sending is not covered by a retry-stable request identity. |
| Audio library/detail | Approved/reusable library query and audio-to-reel query exist | Audio page scans only the first 50 library tracks to find an ID and converts request failures into empty lists. No direct audio-by-ID callable. |
| Audio rights/reporting | Upload validates approved reusable track and records attribution | Attribution is displayed from track/reel metadata. No audio report route or durable audio-specific report record exists. |
| Hashtag page | Server computes related hashtag/anime/character context | Flutter drops context, does not paginate, and renders only the first Kirari page. Read failures are silently converted to empty content. |
| Reporting | Reel and comment report actions queue moderation after threshold | Audio reporting is absent. Comment/reel report paths are idempotent per user. |

## Implementation and acceptance targets

1. Add a direct, approved audio detail read; do not scan a bounded library to resolve a known ID.
2. Add durable, authenticated audio reporting with duplicate-report protection.
3. Add cursor-based hashtag pagination and expose server context to the page.
4. Add retry-stable comment creation and enforce the three-pinned-comment cap transactionally.
5. Preserve visible errors and retry actions instead of translating backend failures into empty states.
6. Add deterministic Functions/Worker/Flutter tests for the new contracts and run the full relevant CI matrix on the final PR head.

## Known boundaries

- Audio tracks remain reusable only when server state is approved and `allowReuse == true`; attribution/license fields remain server-owned.
- The shared Respect callable and global social block graph are reused rather than duplicated in Kirari.
- Production deployment/device behavior is not inferred from source tests or green CI.


## Implemented changes on PR #273

- Comment creation now requires a client-generated idempotency key and persists the request identity with the comment. Repeating the same request returns the original comment ID; a different payload receives a new key from the client.
- Comment mentions are selected through Pubget's public profile search and resolved again by the server before storage.
- Pin operations enforce the three-comment cap inside the transaction and exclude deleted comments from the pinned projection. Comment report-to-review retries are idempotent, and delete/approve transitions maintain the published comment counter.
- Comment pagination exposes the server cursor and hasMore flag; the Flutter sheet no longer estimates pagination from the number of rendered pinned + chronological comments.
- Reel Like/Save controls serialize inverse in-flight operations and roll back optimistic state on failure. Share uses the canonical Pubget URL and records only a successful share result; Block delegates to the shared social graph; mute and Not Interested remain separate controls.
- Audio detail uses a direct approved-track lookup. The Audio Library and the upload editor's audio picker page through approved reusable tracks, deduplicate page results, and preserve retry/error states.
- Audio reports are one-per-user and retry-safe even after the threshold moves the track into review; they suspend reuse, appear in the moderation queue, and can be approved/rejected by moderators. Approval restores reuse; rejection keeps it disabled.
- Hashtag pages page through Kirari reels, show related tags, and mark bounded context counts as approximate instead of presenting the scan window as an exact total.

## Remaining acceptance work

- Confirm exact-head CI for Flutter analyze/tests, Functions tests, Worker tests, Firestore/Storage rules and build workflows.
- Add/adjust UI tests for the new comment, audio and hashtag states if CI reveals gaps.
- Validate deployed callable/Worker behavior and deployed Firestore indexes separately; source CI does not prove deployment.
- Production media processing remains a separate known blocker documented in the architecture audit.
