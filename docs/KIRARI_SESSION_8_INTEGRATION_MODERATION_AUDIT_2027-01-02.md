# Kirari Session 8 — Full Integration, Notifications, Analytics & Moderation Audit

**Date:** 2027-01-02  
**Branch:** `audit/kirari-complete-system-rebuild`  
**PR:** #273 (draft; do not merge before final acceptance)

## Scope and method

Reviewed the current branch's Kirari domain and repository, Cloudflare Worker callable registry, Firebase Functions exports and notification triggers, app route parser/deep-link validator, Kirari analytics and moderation screens, and existing moderation domain. This is a source-level integration audit; production Firebase/FCM/R2 delivery and device-level navigation still require runtime credentials and end-to-end verification.

## Confirmed working foundations

- Kirari's public reads are explicitly allowlisted; write and private operations require Firebase identity. Reel visibility checks enforce published + approved state, block relationships, and creator works privacy.
- Anime and character identifiers/metadata are accepted by upload and stored on the reel; entity-scoped reel retrieval exists. Creator works retrieval exists and checks public profile works privacy.
- Canonical reel/audio/hashtag links and legacy reel highlight links are parsed and routed. Notification destinations are validated against notification type families.
- Notification builder uses deterministic IDs/receipts and transactionally updates unread counters. Kirari publish/comment/reply/like/comment-like triggers exist and check publication, mute/block state.
- Creator analytics are owner-only and computed from server-maintained counters. The response explicitly identifies unavailable metrics; the query discloses its 200-reel cap.
- Kirari appeal submit/status/resolve server callables exist; the reel details page exposes owner-only appeal submission.
- Kirari moderation queue and review callables exist for reels, comments and audio.

## Confirmed gaps requiring Session 8 changes

1. **Appeal operations are not integrated into the Kirari moderation queue UI.** The queue callable currently reads only pending `kirariModerationQueue` rows; appeals are stored separately in `kirariAppeals` and resolved through a separate callable. The existing moderation screen has no appeal list/review action, so an appeal can be submitted but cannot be completed through that screen.
2. **Moderation screen is not localized.** Titles, empty/error states, content labels, rights metadata labels, and approve/reject feedback are hard-coded English. It does not use KirariCopy or RTL-aware layout helpers.
3. **Moderation lifecycle coverage is incomplete.** Existing Kirari review handles pending reel/comment decisions and audio review, while generic moderation supports takedown/restore for other content types. The audit must verify a Kirari-specific restricted/takedown/deletion lifecycle and ensure appeals cannot restore content that was deleted or otherwise made ineligible.
4. **Kirari notification event coverage is partial.** Triggers exist for publish, comments/replies, reel likes and comment likes. There is no Kirari-specific trigger for appeal resolution or moderation/takedown outcomes, and mentions are not independently notified. Event eligibility and recipient filtering need explicit tests before adding any new notification.
5. **Integration verification is incomplete.** Source routes exist for reel/audio/hashtag/profile/group/private chat and anime/character destinations, but there is no single cross-system contract test proving all Kirari entry points (Anime Hub, Character, Creator Works, Home, Groups, Private Chats, inbox and FCM tap) resolve to the intended final page with access controls preserved.
6. **Analytics semantics need contract tests.** Counters are server-maintained, but the meaning of impressions, qualified views, completion/replay, watch time and engagement rates must be tested against playback/action transitions and deduplication. The current analytics response is intentionally bounded to the latest 200 published reels; the UI must continue to disclose that scope and never present unavailable metrics as zero.
7. **Guest/privacy behavior needs end-to-end tests.** Public feed/entity reads are intentionally guest-accessible, while owner analytics, appeals, moderation, write actions and private content must remain authenticated and correctly scoped.

## Session 8 implementation and acceptance plan

- Add appeals to the moderator review workflow with status, reason/evidence, decision, note, idempotency/concurrency protection, and clear empty/loading/error/retry states.
- Localize Kirari moderation UI in English and Arabic; verify RTL ordering, text direction, and long text handling.
- Complete Kirari restricted/takedown/restore/delete behavior with audit history, media access revocation, no accidental restoration after deletion, and tests for each state transition.
- Add only valid Kirari notification events; ensure deterministic event IDs, recipient eligibility, mute/block/privacy checks, no self-notifications, no duplicate unread increments, and validated deep-link destinations.
- Add route/entry-point contract tests spanning Anime, Character, Creator Works, Home, Groups, Private Chats, notification inbox and FCM.
- Add analytics contract tests for server-credited impressions, qualified views, watch seconds, completion, replay, early skip, negative feedback and engagement. Keep unsupported metrics explicitly unavailable.
- Add guest/auth/privacy tests across Flutter repositories, Worker callable allowlist, Firestore rules and moderation operations.

## Runtime evidence still required

- Real FCM delivery and tap behavior across foreground/background/terminated states.
- Real Firebase/Worker callable permissions with guest, owner, unrelated user and moderator identities.
- Real R2 signed-preview and takedown/deletion access revocation.
- Device-level Arabic RTL review and complete navigation from every listed entry point.

**No production behavior is claimed complete by this source audit alone.**
