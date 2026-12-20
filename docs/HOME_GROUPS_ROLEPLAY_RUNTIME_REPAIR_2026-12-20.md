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
- The public recent-events query now requests only `ENDED`. Firestore rules tests cover the Home event and Fan Work list filters and the archived-event denial case. No Firestore rules were weakened or changed.
- Group details, join/create/settings/promotion/disband/leave, and joined-group streams now contain thrown failures and ignore stale route responses.
- Group member/request/role/ban/history reads and invite/moderation actions now return typed failures, clear group-scoped state on group changes, and use independent request generations per resource.
- Group Catalog catches thrown anime/character reads and pagination errors while retaining existing rows. The join sheet refuses to continue if reserved characters could not be loaded.
- The create wizard contains draft/entitlement failures and ignores picker results after disposal. Group details/member/roleplay screens guard deferred initial loads after disposal.
- Roleplay context/catalog/reservation operations now return recoverable failures, invalidate stale group loads, and avoid notifications after disposal.
- Regression tests were added for Home account switching and thrown reads; Events/Fan Works feed failures; group load/join/stream failures; member roster/request/action failures; catalog read/retry/pagination failures; wizard entitlement failure; and roleplay context/catalog/reservation/stale-load failures.

## Cross-domain gaps found but not changed in this PR

- **Home §5.3:** the personalized Kirari rail is now aligned, but the complete Home inventory is still not present as dedicated sections (including the current-season anime surface and some discovery/content categories). Do not treat this PR as full Home feature completion.
- **Roleplay §11 / Profile §18:** group member lists show character identity and secondary account identity, and chat avatars link to the sender profile. The message header itself still stores/renders the character name/avatar without an inline original account identity. A privacy-safe message payload and chat UI change remain.
- **Database §24:** the locked spec describes a top-level `group_members` collection, while live Functions, client repositories, and Firestore rules use `groups/{groupId}/members`. This is a schema-level divergence. No destructive migration or rules rewrite is included; it needs an explicit migration plan and production-data inventory.
- Historical audit/state documents contain claims that conflict with current source (for example, Home display-order consumers and roleplay catalog implementation). Those snapshots were not used as proof of current behavior.

## Verification and limits

- PR #253 is still draft. At the latest checked commit, GitHub Actions had created the CI, Flutter analyze/test, Android build, rules-test, and Kirari CI runs, but they were queued and had not started. No green result is claimed.
- No device run, screenshot-based visual acceptance, live Firebase/Worker deployment, production-data test, or release APK is claimed.
- Do not merge until CI, full tests, Android build, and web build pass. The user is not being asked to perform manual tests at this stage.
