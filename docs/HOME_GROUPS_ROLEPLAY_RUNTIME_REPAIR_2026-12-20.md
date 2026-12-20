# Home, Groups, and Roleplay runtime recovery — 2026-12-20

Status: focused provider-level repair in progress.
Branch: `fix/home-groups-roleplay-runtime-recovery`.
Authority: `docs/PUBGET_MASTER_SPEC.md` (Home axis 05, Groups axis 07, Roleplay axis 11), `docs/PUBGET_1_0_SPEC.md`, and the live rebuild matrix.

## Confirmed findings

### Home
- `HomeProvider` trusted repository methods to always return typed `Result` values. An unexpected thrown exception in a section read or ranked-sections read could escape the provider and leave the section in a loading state.
- `load(userId)` changed the active user ID without resetting the previous account's section data, discovery feed, or ranked data. A singleton provider could therefore retain another account's discovery state during an account switch.
- Background discovery-feed prefetch is enrichment only; a thrown prefetch must not block the primary Home sections.

### Groups
- `GroupProvider.load` used `Future.wait` for group, membership, ban, and pending-request reads without an exception boundary. A thrown repository read could leave the group page loading.
- Concurrent group loads had no request-generation guard, so an older response could overwrite a newer group route.
- Joined-group stream errors completed the first-event wait but did not set an error state; synchronous stream setup failures or a stream closing before its first event could also leave the joined tab waiting.

### Roleplay
- `RoleplayProvider.load` and the catalog roster read had no thrown-exception boundary. A catalog exception could leave the character reserve tray loading.
- A late response from an older group route could replace the newer group's roster.
- A thrown reserve mutation could leave the provider in a refreshing state rather than returning a typed failure.

## Changes in this branch

- Home now resets account-scoped discovery state when the active user changes, ignores stale session responses, and maps thrown section/ranked reads to recoverable error states. Non-critical feed prefetch failures are contained.
- Group loading now clears stale group/membership state before a new route load, guards late responses, maps thrown reads and join/create/settings/promotion/disband/leave failures to typed error states, and reports joined-stream setup, error, and premature-close failures. Group-member roster, join-request, role, ban, history, invite, and moderation reads/actions now also contain thrown failures, reset group-scoped data on group changes, and use separate request generations so loading one council tab does not cancel another tab's read. Group member lists, join requests, roles, bans, history, invites, and moderation actions now contain thrown failures and ignore stale responses after group changes. The create wizard now contains draft/entitlement failures and ignores picker results after disposal. Reserved-character reads retain their failure result, and the join flow does not continue with an incomplete reservation list.
- Roleplay now guards context/catalog/reservation operations, invalidates stale group loads, and safely stops notifying after disposal.
- Added regression tests for thrown Home reads, Home account switching, thrown group loads, thrown roleplay context/catalog/reservation calls, and stale roleplay route responses.

## Verification and explicit limits

- CI is required to verify analyzer, focused tests, full tests, and web build after this branch is pushed in a pull request.
- No device run, screenshot-based visual acceptance, live Firebase/Worker deployment, or production-data test is claimed here.
- This is not a declaration that all Home, Groups, or Roleplay functionality is complete. Remaining work includes end-to-end route/button tracing, create/join/request/approval flows, group-scoped identity separation, reservation uniqueness/release behavior, Firestore/Worker security parity, empty/offline/retry UI acceptance, and connected Home section correctness.
- The repair does not modify the locked Master Spec or weaken Firebase rules.
