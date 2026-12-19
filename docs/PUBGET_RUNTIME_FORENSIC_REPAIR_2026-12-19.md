# Pubget runtime forensic repair log — 2026-12-19

## Authority and method

The locked product authority remains `docs/PUBGET_MASTER_SPEC.md`; operating constraints remain `docs/PUBGET_OPERATING_PROMPT.md`. This addendum records defects re-confirmed against `main` at `5cf2f106374b10364af00ba1ce3ad90224eef731`, not historical claims inherited from older audits.

The older audits and phase reports are evidence snapshots, not current runtime guarantees. In particular, `docs/ANIME_HUB_FINAL_COMPLETION_REPORT.md` describes `anime_hub_page.dart` as dead code, but current `lib/app/pubget_app.dart` registers `/anime` to `AnimeHubPage`. That historical statement is no longer true.

## Confirmed runtime defects and repairs

### P0 — Anime Hub production dependency was not registered

- `/anime` is an active route to `AnimeHubPage`.
- `AnimeHubPage.build` calls `context.watch<AnimeHubCatalogProvider>()`; `_bootstrap` also calls `context.read<AnimeHubCatalogProvider>()`.
- The production `MultiProvider` registered `AnimeHubProvider` and `AnimeListProvider`, but did not register `AnimeHubCatalogProvider`.
- The existing widget tests manually supplied `AnimeHubCatalogProvider` in their private test harness, masking the production composition defect.
- Result: production navigation to Anime Hub throws a provider-not-found exception before the destination can render its loading/error/empty states.

Repair in this branch: register `AnimeHubCatalogProvider` with the app's `AnimeRepository` and `Analytics`.

### P1 — Primary anime provider could serialize a long outage

- `ResilientAnimeHttpClient` supports a circuit cooldown specifically to stop queued primary-provider requests from each waiting through a full connection timeout before fallback.
- Production Jikan wiring left `circuitCooldown` at its zero default, disabling that protection despite Jikan being the primary in a Jikan → AniList chain.
- A burst of hub/catalog requests during a Jikan outage could therefore create long loading delays.

Repair in this branch: set a 20-second circuit cooldown on the primary Jikan client. AniList remains the fallback; no provider precedence or cache contract is changed.

### P1 — Unexpected search exceptions could leave the screen permanently loading

- `SearchProvider._search` awaited the Home and Anime repositories without an exception boundary.
- An unexpected throw (as distinct from a returned `FailureResult`) skipped the code that clears `_inflight` and resolves the loading state.
- Subsequent retry of the same query could be ignored as a duplicate in-flight request.

Repair in this branch: map thrown repository exceptions through the shared Firebase failure mapper and continue through the existing typed success/failure state path. Added a regression test that throws once, verifies the error state, then verifies retry succeeds.

### P1 — Home section reads could remain in loading after unexpected throws

- Home section methods previously assumed every repository always returned a typed `Result`. A thrown exception bypassed the state transition and left that section in loading; the discovery prefetch was unawaited and could surface an unhandled asynchronous error.
- Repair: catch unexpected section/ranked-section exceptions, map them through the shared Firebase failure mapper, and transition the affected section to a visible error/offline state. Discovery prefetch exceptions are contained because that prefetch is enrichment, not the visible section source.
- Regression tests cover a thrown rising-groups query and a thrown discovery prefetch.

### P1 — Joined Groups could spin forever after a stream error

- `GroupProvider.openJoined` completed its first-event completer on stream error but did not update `joinedState`; the UI could remain in `loading` indefinitely.
- Repair: set a typed unavailable failure and `LoadingState.error`, notify listeners, and complete the initial wait.
- Regression test covers an exceptional stream.

### P1 — Group details treated failed authorization checks as negative answers

- `GroupProvider.load` previously treated failed `isBanned` and `hasPendingRequest` reads as `false`. A backend/rules failure could therefore render visitor actions as though the checks had succeeded.
- Repair: fail closed if either check fails; do not publish the group or membership state until required authorization reads succeed.
- Regression tests cover both failure paths.

### P1 — Roleplay character loads could overwrite a newer group

- `RoleplayProvider` is app-scoped and reused when navigating between groups. Its previous `load(groupId)` had no generation or group guard; a slower response for the previous group could overwrite the roster for the group currently open.
- Repeated reserve taps for the same character were not guarded at the provider boundary.
- Repair: bind each load to a group ID and generation, ignore stale completions, clear the old roster while switching groups, guard duplicate in-flight reservations, and avoid notifying after disposal.
- The catalog remains server-authoritative; this change does not alter character eligibility or reservation rules.

## Important findings not yet closed

1. Firestore list-query/rules compatibility findings in the 2026-09-28 validation remain historical leads, not presumed current truth. Re-check each collection against the current rules and actual query constraints before changing security rules. Do not weaken rules to make a screen appear to work.
2. Home, private-chat, Events, Fan Works, Social Graph and game-history need a current route → provider → repository → query → rules trace. Earlier audits report serious list-query issues, but they predate multiple backend and Worker changes.
3. Group roleplay now uses the server-backed catalog; the older four-character mock-roster finding is resolved. The picker and reservation flow still need current integration verification across Worker routing, group creation and group join.
4. Full-screen visual quality, RTL and light/dark behavior have not been proven by source-only review. A build passing is not visual acceptance.
5. Firebase Hosting deployment is separately blocked by the existing Hosting storage quota (HTTP 429). This is not an Android build failure and is not changed here.

## Verification policy

- Do not claim a user journey is fixed solely because source compiles.
- Run Flutter analyze/tests, Worker tests, Functions tests, rules tests and Android compile gate for each relevant change.
- Keep Firestore rules changes behind emulator tests; never widen access speculatively.
- Keep production deployment claims separate from source/CI success.
- Live multi-account/device testing is not a required hand-off for this code repair; use deterministic tests and CI wherever possible.

## Branch delivery

This repair is being validated in PR #246. Its CI result must be read from the actual workflow runs before merging or producing a replacement APK.
