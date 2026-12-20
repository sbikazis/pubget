# Home, Groups, and Roleplay runtime recovery — 2026-12-20

Status: implementation complete for this focused runtime-recovery slice; verification pending.
Branch: `fix/home-groups-roleplay-runtime-recovery`.
Pull request: #253 (draft).
Authority: `docs/PUBGET_MASTER_SPEC.md` axes 05, 07, 11, 14, 17, 18, and 24; current live source takes precedence over older audit snapshots where they conflict.

## Confirmed defects

### Home and connected feeds
- `HomeProvider` allowed thrown repository exceptions to escape ranked/section reads and did not clear account-scoped discovery data when `userId` changed.
- Home Events and Fan Works call independent providers. Their thrown read failures could leave loading states unresolved; Home could show an empty state instead of a retryable error.
- The Kirari rail displayed a global Trending feed instead of the authenticated `forYou` feed required for the second pinned Home surface. Its error state had no retry.
- The public recent-events query included `ARCHIVED` alongside `ENDED`, while Firestore visibility intentionally hides archived events from non-creators. One archived record could make the whole list query fail.

### Groups and group members
- `GroupProvider.load` used an unguarded `Future.wait`; thrown reads could leave group details loading. Several group actions and joined-group stream setup also lacked complete exception boundaries.
- Concurrent group loads/actions could apply stale responses after navigating to another group.
- The app-scoped `GroupMembersProvider` had unguarded member/request/role/ban/history reads and moderation actions. A single request epoch also risked invalidating a different council tab's request.
- Group-scoped member data was not reset when the shared provider switched to a different group.
- Reserved-character read failures were flattened to an empty list, so the join sheet could present reserved characters as available until the server rejected them.
- Anime/character catalog reads could throw through the character picker and leave it without a recoverable error state.
- The create wizard's unawaited draft/entitlement hydration could throw; picker results could call `setState` after the wizard was disposed.

### Roleplay
- Context/catalog/reservation exceptions could leave the roleplay tray loading or refreshing.
- A late response from an older group route could replace the current group's roster.

## Changes in this branch

- Home resets account-scoped state on account changes, uses request generations to ignore stale responses, and maps thrown section/ranked reads to recoverable error states. Background feed prefetch is contained.
- Home Events and Fan Works now contain thrown reads, preserve visible content after failed pagination, and show retryable error/offline states instead of false empty success.
- The second pinned Kirari Home rail now requests authenticated `forYou`; the full-feed action is labelled accurately, and failed loads can be retried.
- The previously unrendered Home anime placeholder is now a real current-season anime rail. It loads only the `thisSeason` Anime Hub catalog on demand (not every catalog, genres, studios, and season index), has retry/empty/offline states, and opens the selected anime details.
- The public recent-events query now requests only `ENDED`. Firestore rules tests cover the Home event and Fan Work list filters and the archived-event denial case. No Firestore rules were weakened or changed.
- Group details, join/create/settings/promotion/disband/leave, and joined-group streams now contain thrown failures and ignore stale route responses.
- Group member/request/role/ban/history reads and invite/moderation actions now return typed failures, clear group-scoped state on group changes, and use independent request generations per resource.
- Group Catalog catches thrown anime/character reads and pagination errors while retaining existing rows. The join sheet refuses to continue if reserved characters could not be loaded.
- The create wizard contains draft/entitlement failures and ignores picker results after disposal. Group details/member/roleplay screens guard deferred initial loads after disposal.
- Roleplay context/catalog/reservation/release operations now return recoverable failures, invalidate stale group loads, and avoid notifications after disposal. Members can explicitly release their current character; after reserve/release the group membership is refreshed so the local identity matches the server.
- Group chat message identity is now server-derived as two distinct values: the roleplay character name/avatar and the original public account name/avatar from `public_profiles`. The original account name is rendered below the character name, and the existing avatar tap still opens that account's profile. Forwarded group messages preserve both identities.
- Join-request rejection now retains a decision record (`status: rejected`, `decidedAt`, `decidedBy`) instead of deleting the request immediately. The existing document-update notification trigger now sends the applicant a localized rejection notification; acceptance also records `decidedBy`. The request-created notification trigger now watches document writes and emits only on transitions into `pending`, so a user who reapplies after rejection notifies the group again without duplicate notices for ordinary pending-document edits.
- Regression tests were added for Home account switching and thrown reads; current-season-only Anime Hub loading; Events/Fan Works feed failures; group load/join/stream failures; member roster/request/action failures; catalog read/retry/pagination failures; wizard entitlement failure; roleplay context/catalog/reservation/release/stale-load failures; dual roleplay/account chat identity including forwards; and accepted/rejected join-decision notifications.

## Cross-domain gaps found but not changed in this PR

- **Home §5.3:** the personalized Kirari rail is now aligned, but the complete Home inventory is still not present as dedicated sections (including the current-season anime surface and some discovery/content categories). Do not treat this PR as full Home feature completion.
- **Roleplay §11 / Profile §18:** new group chat messages now carry the original public account identity separately from the roleplay identity. Historical messages remain character-only unless they already contain account fields; no backfill is attempted because the original public profile may have changed since the message was sent.
- **Groups §7 / Roleplay §11:** the code enforces one active reservation per character at join/approval time. The spec also mentions a founder-controlled duplicate-character policy, but there is no corresponding setting or server policy in the current model. Pending join requests do not lock characters; if two applicants request the same character, the first accepted request wins and the later approval returns a conflict. This policy needs an explicit product decision before adding pending holds or duplicate mode.
- **Database §24:** the locked spec describes a top-level `group_members` collection, while live Functions, client repositories, and Firestore rules use `groups/{groupId}/members`. This is a schema-level divergence. No destructive migration or rules rewrite is included; it needs an explicit migration plan and production-data inventory.
- Historical audit/state documents contain claims that conflict with current source (for example, Home display-order consumers and roleplay catalog implementation). Those snapshots were not used as proof of current behavior.

## Verification and limits

- PR #253 is still draft. At the latest checked commit, GitHub Actions had created the CI, Flutter analyze/test, Android build, rules-test, and Kirari CI runs, but they were queued and had not started. No green result is claimed.
- No device run, screenshot-based visual acceptance, live Firebase/Worker deployment, production-data test, or release APK is claimed.
- Do not merge until CI, full tests, Android build, and web build pass. The user is not being asked to perform manual tests at this stage.
