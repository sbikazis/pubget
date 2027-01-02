# Chat Games — Complete Architecture & Documentation Audit
Date: 2027-01-02
Repository: `sbikazis/pubget`
Audit branch: `feature/chat-games-complete-audit`
Authority: `docs/PUBGET_MASTER_SPEC.md` (locked)

## 1. Executive verdict

**Session 1 status: AUDIT COMPLETE WITH BLOCKING FINDINGS. Implementation must not start until the findings below are resolved in the planned single PR.**

The repository already contains a substantial Games system: three generic server-owned engines (Guess Character, Anime Chain, Emoji Anime Guess), a separate Mafia domain, Game Center UI, Firestore history, activity contracts, and a server-owned chat-card projection. Rebuilding these systems from scratch would be wasteful and would violate the Master Spec's "do not break what works" rule.

The audit found one confirmed security-boundary defect in the Firestore Mafia creation rule, plus documented/runtime contract mismatches and lifecycle, localization, pagination, and test-evidence gaps. Historical audit documents were not treated as current truth without checking current source.

## 2. Authority and conflict resolution

1. `docs/PUBGET_MASTER_SPEC.md` is locked and wins every conflict.
2. `docs/PRODUCT_ENGINES.md` is the current architecture description, but it contains a known contract mismatch (Anime Chain player range).
3. `docs/PHASE_06_COMPLETION_REPORT.md` is useful implementation evidence, but its verdict is explicitly **PASS WITH NOT VERIFIED**, not full acceptance.
4. `docs/CURRENT_STATE_MASTER.md` declares a September 2026 baseline and includes historical snapshots; use it for discovery only, not as proof of the current live state.
5. `docs/GAP_AUDIT.md` labels itself historical and is not a current acceptance source.

No locked Master Spec requirement is changed by this audit.

## 3. Current architecture verified in source

### Generic Games

- Domain: `functions/src/gamesDomain.js`.
- Engine registry: `functions/src/gameEngines/index.js`.
- Engines: `guessCharacter.js`, `animeChain.js`, `emojiAnimeGuess.js`.
- Canonical anime/character catalog: `functions/src/animeCatalogDomain.js` and `functions/src/gameEngines/helpers.js`.
- Root state: `games/{gameId}`; participants/actions/events/private/secret subcollections are used by the domain.
- Server callables: create, initialize, join, leave, start, submit action, end/cancel, catalog search.
- Server-owned state machine in code: `CREATED → WAITING → STARTING → IN_PROGRESS → COMPLETED | CANCELLED`.
- Generic Mafia creation is deliberately excluded from `createGame`.

### Mafia

- Separate domain: `functions/src/mafia/**`, collection `mafia_games/{gameId}`.
- Five closed roles; server role assignment and private role projections.
- Phase flow, night/vote resolution, win checks, rewards, history, leave/disconnect and scheduler modules are present.
- Creation callable enforces group membership, SAMURAI+ rank, and 7–15 players in server code.
- The Flutter Mafia client is under `lib/features/mafia/**`; the generic Games client is under `lib/features/games/**`.

### Chat integration

- Games/Mafia emit activity contracts rather than importing chat internals.
- `functions/src/chatCardWriter.js` maps activity events to system game cards.
- Worker projection exists at `worker/src/chatCardWorker.js`.
- Chat routes render the game card and route to the relevant game.
- The product architecture explicitly prohibits Games/Mafia from owning chat message construction.

### Runtime / scheduler path

- The current Worker bridge is `worker/src/callables.ts` and `worker/src/index.ts`.
- Worker-side game/Mafia scheduling is wired through `runGameSchedulers` and the scheduler modules.
- Firebase Functions source still contains legacy domain/scheduler modules; deployment/runtime ownership must be kept explicit so two schedulers do not race.

## 4. Master Spec traceability matrix

| Locked requirement | Current implementation evidence | Existing test/evidence | Audit status |
|---|---|---|---|
| §12.1 Create only from Group Chat; two creations/day; state machine; waiting timeout; no orphan; server rewards; resume after disconnect | `gamesDomain.js`, `GAME_ROUTES` in `worker/src/callables.ts`, `game_list_screen.dart`, game repository/provider | `functions/test/gamesDomain.test.js`, `gamesDomainRebirth.test.js`, Flutter game tests | **PARTIAL** — core is present; timeout/recovery and full multi-user behavior need stronger current end-to-end proof |
| §12.1 Game Center: four available games + Active/Waiting/Recent/History/Rules + details | `game_list_screen.dart`, `game_type_registry.dart`, `game_details_screen.dart` | `game_screens_test.dart`, `product_engines_screens_test.dart` | **PARTIAL** — tabs exist, but home Active/Waiting queries use lowercase values while server writes uppercase values (CG-09) |
| §12.1 Pipeline from group chat → announcement → lobby → game → result → reward → archive | `gamesDomain.js`, `chatCardWriter.js`, Game Center/room widgets, `game_history`, Economy domain | `gamesDomain.test.js`, `chatCardWriter.test.js`, economy tests | **PARTIAL** — best-effort card write/error handling and full end-to-end proof require closure |
| §12.2 Canonical catalog and real IDs only | `animeCatalogDomain.js`, `gameEngines/helpers.js`, catalog repository/provider/picker | `animeCatalogDomain.test.js`, engine tests, catalog/provider tests | **IMPLEMENTED**; result cap is 25 and no pagination (documented limitation) |
| §12.2 Guess Character exact 1v1, selection, yes/no question, guess, timers, draw/resign | `gameEngines/guessCharacter.js`, `game_play_panels.dart` | `guessCharacterRebirth.test.js`, engine and widget tests | **PARTIAL** — inspect all timeout/resume branches and prove them in integration tests |
| §12.3 Anime Chain exact 1v1, valid related unique anime, turns/timer | `gameEngines/animeChain.js`, `game_play_panels.dart` | `animeChainRebirth.test.js`, `gameEngines.test.js` | **PARTIAL** — core engine exists; no multi-user recovery proof identified |
| §12.4 Emoji Anime Guess 2–4, 3–4 emoji clue, turn fairness, score/round timeout | `gameEngines/emojiAnimeGuess.js`, `game_play_panels.dart` | `emojiAnimeGuessRebirth.test.js`, engine/widget tests | **PARTIAL** — core exists; fairness and disconnect/recovery need integrated proof |
| §12.5 Immutable archive with players/result/duration/reward | `game_history` writer and rules; `GameHistoryEntry` / Game Center history | `firestore.rules.test.js`, game-domain tests | **PARTIAL** — history query is a single bounded page with no pagination; rules emulator evidence is not verified in Phase 06 report |
| §13.2 Mafia creation Game Center only, SAMURAI+, 7–15, no late join | `mafiaDomain.js`, Mafia create UI, `MafiaLimits` | `mafiaDomain.test.js`, Mafia tests | **BLOCKED** — Firestore direct-create rule does not enforce the same rank/player bounds (Finding CG-01) |
| §13.3–13.4 closed roles and private player state | `roleAssigner.js`, Mafia private subcollection, `firestore.rules` | Mafia engine/rules tests | **PARTIAL** — source-level separation exists; full emulator proof required |
| §13.5–13.7 win conditions, phases, deterministic night/vote resolution | `phaseFlow.js`, `nightResolver.js`, `voteResolver.js`, `winConditionChecker.js`, `phaseScheduler.js` | `mafiaPhaseResolution.test.js`, `mafiaEngine.test.js` | **PARTIAL** — phase fallback behavior requires strict transition tests (CG-04) |
| §13.8 disconnect/rejoin and explicit leave semantics | Mafia disconnect handler / Worker disconnect modules and client screens | Unit tests exist; Phase 06 report says no Mafia disconnect E2E emulator case | **PARTIAL** — missing end-to-end disconnect/rejoin evidence |
| §13.9 anti-cheat and idempotent actions | `actionDomain.js`, rules, receipts, server-owned state | Mafia action/rules tests | **PARTIAL** — direct create bypass is a security boundary mismatch |
| §13.10–13.11 final rewards and immutable history | `rewardDistributor.js`, `historyWriter.js`, worker adapters | `mafiaHistory.test.js`, reward/phase tests | **PARTIAL** — require integrated exactly-once proof across retry/scheduler |
| §13.12 complete Arabic interactive UI and reconnect states | `lib/features/mafia/**`, `mafia_game_screen.dart`, localization files | Mafia screen/widget tests | **PARTIAL** — complete locale/RTL and lifecycle-state coverage needs audit and tests |
| §02/§01.4 all user-facing copy localized, Arabic default + English, true RTL | Game localization and chat card projection | Game localization/widget tests | **GAP** — generic lifecycle chat-card copy is hardcoded English (CG-05) |
| §01.5/§02 isolation and no fake data | Separate Games/Mafia domains and activity contract | Architecture tests in domain/chatCardWriter tests | **PASS at domain boundary**; verify all call paths stay on this contract |

## 5. Confirmed findings and risks

### CG-01 — Critical: direct Firestore Mafia create bypasses server creation policy

**Evidence**
- `firestore.rules` defines `mafiaGameCreate(gameId)` and permits `allow create: if mafiaGameCreate(gameId)`.
- That rule accepts `minPlayers >= 2` and `maxPlayers <= 50`.
- The authoritative `functions/src/mafia/mafiaDomain.js` callable enforces SAMURAI+ and clamps the lobby to 7–15.
- `docs/CURRENT_STATE_MASTER.md` explicitly says the constrained client-create rule exists but the Flutter repository does not use it.

**Impact**
A modified client can create a Mafia lobby directly through Firestore, avoiding the server callable's SAMURAI rank gate and the Master Spec's 7–15 player bounds. This is a confirmed policy bypass even if the official Flutter UI currently uses the callable.

**Required closure**
Remove the direct client-create path (deny client create; Admin SDK callable remains authoritative), or make the rule provably enforce every creation constraint without weakening other rules. Add positive/negative emulator tests proving below-SAMURAI and invalid player counts cannot create, and valid server callable creation still works. Do not merely hide the client path.

### CG-02 — Documentation mismatch: Anime Chain player range

- Master Spec §12.3: Anime Chain is 1v1.
- Live generic server registry in `gamesDomain.js`: 2–2.
- `docs/PRODUCT_ENGINES.md`: 2–8.
- Master Spec wins. Update the descriptive architecture documentation during implementation; do not change server behavior to 2–8.

### CG-03 — History and catalog pagination limitations

- Phase 06 report states catalog search is capped at 25 and not paginated.
- `FirebaseGameRepository.getHistory` reads a single `limit` page and sorts client-side; no cursor pagination exists.
- Global Master Spec §01.3/§25 requires pagination where appropriate and bounded queries.
- Determine a stable cursor/index design and implement it if needed; preserve deterministic newest-first history.

### CG-04 — Mafia phase fallback weakens strict state-machine behavior

- `functions/src/mafia/phaseFlow.js` returns `"NIGHT"` when `nextPhase(current)` receives an unknown phase.
- Master Spec §13.6 prohibits illegal phase jumps.
- Replace silent fallback with an explicit invalid-transition result/error at the appropriate boundary and test unknown/terminal states. Confirm scheduler retries remain safe.

### CG-05 — Game system chat-card copy is not fully localized

- `functions/src/chatCardWriter.js` emits English generic created/started/cancelled/completed messages.
- Master Spec §01.4 requires Arabic and English coverage across the entire app.
- Introduce locale-safe message payloads / localized rendering according to the existing system contract; do not store only a client-localized string if recipients use different locales.

### CG-06 — Chat-card delivery is best-effort and errors are swallowed in Mafia domain

- `functions/src/mafia/mafiaDomain.js` catches chat-card projection errors and ignores them so lobby creation is not rolled back.
- The required lifecycle includes announcement and result cards. Without durable retry/outbox semantics, a transient failure can leave a created game without its chat announcement.
- Audit the generic Games path and Worker chat-card path too; close with an idempotent retryable projection/outbox or another durable mechanism. Do not make a chat failure roll back an already committed game transaction.


### CG-08 — Mafia repository contract still advertises obsolete 4–8 defaults

**Evidence**
- `lib/features/mafia/repositories/mafia_repository.dart` declares `create(... minPlayers = 4, maxPlayers = 8)`.
- `lib/features/mafia/repositories/unavailable_mafia_repository.dart` repeats those obsolete defaults.
- `MafiaProvider.create` and the Firebase implementation default to the Master Spec's 7–15, and the Game Type Registry also advertises 7–15.

**Impact**
The public repository abstraction and unavailable fallback disagree with the provider, concrete Firebase repository, server, and Master Spec. Current provider calls pass explicit 7–15 values, so this is a latent contract defect rather than proof that the live UI currently creates 4–8 lobbies.

**Required closure**
Align all interface and fallback defaults to `MafiaLimits`, and add a contract test that constructs/calls through the interface without explicit bounds.

### CG-09 — High: Game Center Active/Waiting home queries use obsolete lowercase status values

**Evidence**
- `functions/src/gamesDomain.js` writes the canonical uppercase status machine (`CREATED`, `WAITING`, `STARTING`, `IN_PROGRESS`, `COMPLETED`, `CANCELLED`).
- `lib/features/games/repositories/firebase_game_repository.dart` queries `status == 'active'` for Active and `status == 'waiting'` for Waiting.
- The same repository's group query correctly uses uppercase wire values.

**Impact**
The non-group Game Center Active/Waiting queries do not match documents written by the current server, so valid active/waiting games can be missing from the home Game Center. This is a confirmed client/server wire-contract mismatch.

**Required closure**
Query the canonical uppercase values and add repository/provider tests using server-shaped fixtures for both sections. Do not reintroduce lowercase server statuses.

### CG-07 — Runtime evidence gaps carried by Phase 06

The Phase 06 report records **PASS WITH NOT VERIFIED**:
- Firestore/Storage emulator rules tests could not boot because the environment had JDK 17 while firebase-tools required JDK 21.
- Final debug APK build was not rerun after the final client changes.
- Mafia disconnect resolver had unit coverage but no end-to-end emulator case.
These are not proof of current failures; they are unclosed evidence requirements that must be rerun against the current PR branch.

## 6. Test inventory found

### Functions
- `functions/test/gamesDomain.test.js`
- `functions/test/gamesDomainRebirth.test.js`
- `functions/test/gameEngines.test.js`
- `functions/test/guessCharacterRebirth.test.js`
- `functions/test/animeChainRebirth.test.js`
- `functions/test/emojiAnimeGuessRebirth.test.js`
- `functions/test/chatCardWriter.test.js`
- `functions/test/mafiaDomain.test.js`
- `functions/test/mafiaEngine.test.js`
- `functions/test/mafiaHistory.test.js`
- `functions/test/mafiaLeaveGame.test.js`
- `functions/test/mafiaPhaseResolution.test.js`
- `functions/test/firestore.rules.test.js`

### Flutter
- `test/game_engine_test.dart`
- `test/game_screens_test.dart`
- `test/game_providers_test.dart`
- `test/product_engines_screens_test.dart`
- Mafia model/provider/screen/widget tests under `test/**` (inventory to be consolidated in implementation audit).

### Worker
- `worker/src/gameSystemWorker.test.ts`
- Worker scheduler and chat-card integration coverage must be expanded to cover end-to-end retries, duplicate ticks, recovery and card projection.

## 7. Final implementation map (same branch / same PR)

The audit supports the following order. These are implementation work packages inside the one Chat Games PR, not separate PRs:

1. **Security and contract alignment:** close CG-01; align schema, rules, server, Flutter, and docs.
2. **Generic lifecycle + game engines:** close state transitions, deadlines, idempotency, turn correctness, recovery and terminal settlement for all three games.
3. **Mafia lifecycle:** strict phases, private roles, disconnect/rejoin, leave, scheduler races, resolution, rewards and history.
4. **Chat activity projection:** durable/idempotent create/start/phase/result/cancel cards and failure recovery.
5. **Game Center + room UI:** all sections, states, localized copy, Arabic/English/RTL, history/archive and pagination.
6. **Cross-domain correctness:** economy ledger, achievements, notifications, group membership/ban/disband and permission changes.
7. **Full acceptance:** Flutter analyze/tests/build, Functions check/tests, Firestore Rules emulator, Worker tests/build, multi-user E2E and regression.

## 8. Session 1 closure criteria

- [x] Master Spec read for §§01–02, 12–13, 19–20, 21, 23–27 as relevant to Games.
- [x] Product architecture, current-state, Phase 06 report and historical gap audit inspected.
- [x] Generic Games, Mafia, chat-card, Worker callable/scheduler, Rules, indexes and client surfaces identified.
- [x] Existing test suites identified.
- [x] Confirmed policy bypass and documented contract mismatches recorded.
- [x] Implementation order and acceptance evidence defined.
- [ ] Runtime test commands rerun — intentionally reserved for implementation/final acceptance; this is an architecture audit, not a code-change session.
- [ ] No open scope remains: confirm every test file and every callable/scheduler export during implementation inventory before coding.

**Final session verdict: AUDIT COMPLETE, but Chat Games is not yet implementation-ready for acceptance until CG-01 through CG-07 are closed and the remaining inventory checkbox is resolved.**


## 8. Session 2 — Game Core & Lifecycle Completion (implementation log)

**Status: IN PROGRESS — not accepted or closed.**

Changes committed on the same audit branch:

- Fixed both waiting-expiry paths (join-time expiry and scheduler expiry) so the group pointer is read/cleared before the game document is written in the Firestore transaction. This avoids Firestore's read-after-write transaction failure and preserves atomic cleanup.
- Made startGame recover an interrupted STARTING state. A retry now rechecks creator/game-manager authority and promotes the game to IN_PROGRESS; concurrent starts are guarded by the transaction and only the successful promoter emits the started notification.
- Incremented stateVersion for draft initialization and participant join/leave transitions. Duplicate joins/leaves remain no-ops and do not increment the version.
- Added end-to-end request-ID propagation from the Flutter game draft (stable UUID retained across retries) to the callable; server idempotency records now bind the ID to a request fingerprint and reject conflicting replays. Idempotency keys are validated before being used as Firestore document IDs.
- Manual cancellation now clears a matching group active-game pointer and replaces the waiting card with a cancelled card; unannounced CREATED drafts do not publish a cancellation card.
- Enforced stale-version checks centrally for every action, including resign; resignation now advances stateVersion, locks the terminal game, persists its result in the idempotency receipt, and replays the same result. Unknown/unavailable engines now fail closed instead of accepting a no-op action.
- Scoped action receipts by authenticated player to prevent two players using the same clientActionId from colliding; the Flutter action key is deterministic and Firestore-path safe.
- Recorded the explicit CREATED → WAITING initialization event. Cancellation now clears both deadlines, locks the game, clears a matching group pointer, and replaces the waiting card; unannounced drafts do not create a cancellation card.
- Added regression tests for expired join cleanup, interrupted/concurrent start recovery, recovery authorization, stale action rejection (including resign), stateVersion changes, create retry idempotency, conflicting request-ID reuse, cross-player action-key isolation, and cancellation cleanup/card replacement.

**Validation:** GitHub Actions was triggered for the implementation commits. No test is recorded as passed until the latest commit's workflow jobs finish successfully. Session 2 remains open; remaining work includes final callable/idempotency review, completion/reward recovery review, broader transaction/concurrency tests, and fixing every failure found by CI before moving to Session 3.


## CI failure repair — 2027-01-02

- Inspected the failing Functions test logs from both CI and Kirari CI. All three failing jobs reported the same deterministic regression: `cancelGame` referenced an undefined `gameId` while building the cancellation chat-card event (`ReferenceError` in `functions/src/gamesDomain.js`).
- Fixed cancellation card publication to derive the normalized game ID from the already-validated request payload after `mutateStatus` succeeds.
- No test was weakened or skipped. The fix is committed as `d2da568fc969b54bf12959da32b8ed872a74941f`; fresh CI runs on this commit are required before declaring the failure resolved.
## Session 3 — Game Engines & Gameplay Logic (implementation log)

**Status: IN PROGRESS — not accepted or closed.**

### Contract review
- Re-read the locked Master Spec §§12.1–12.5 and traced the server engines, canonical catalog resolver, callable action pipeline, and existing per-engine tests.
- Confirmed the three server engines are independent and that submitted Anime/Character values are resolved before Firestore transactions. The client-provided score is not used as an authoritative score input.
- Confirmed Anime Chain's 1v1 guard, canonical-ID validation, duplicate prevention, server relation validation, turn ownership, and timeout loss path.
- Confirmed Guess Character's private secret storage, 1v1 guard, yes/no answer validation, wrong-guess turn switch, global deadline, and timeout handling.
- Confirmed Emoji Anime Guess's 2–4 player guard, private target storage, 3–4 emoji clue generation, per-player guess eligibility, first-correct scoring, no-correct round advancement, and server timeout progression.

### Defect found and fixed
- **Round configuration mismatch:** `emojiAnimeGuess` declared `defaultRounds: 1`, but the shared normalizer hardcoded a minimum of 3. This silently converted the one-round default into three turns per player, so a default two-player game ran six turns rather than two.
- Added per-game `minRounds`/`maxRounds` support to the server normalizer and configured Emoji Anime Guess to accept 1–3 turns per player while preserving the existing 3–10 bounds for other game types.
- Added normalizer boundary tests and a game-start integration test proving default `totalTurns === playerCount` and explicit `roundCount: 3` produces three turns per player.

### Validation status
- Code and regression tests are committed on this same branch. CI must complete on the latest PR head before this change can be called validated.
- Remaining Session 3 work: complete the action/turn/timeout edge-case matrix for all three engines, verify catalog outage and ID rejection behavior, inspect Flutter/server rule parity and match-creation constraints, and close every test failure. No Session 3 acceptance is claimed yet.
### Client/server configuration alignment
- The Flutter registry previously sent a shared `roundCount: 5` and `timerSeconds: 20` for all games, overriding server-specific defaults. The Flutter capability metadata now declares and sends the same defaults as the server: Guess Character (no displayed multi-round count; 20-second phase timer), Anime Chain (8-link target; 25-second turn timer), and Emoji Anime Guess (one turn per player by default; 25-second round timer).
- Added Flutter registry assertions for all three defaults and server assertions for the Guess Character single-match contract.
- Added per-engine timer bounds to server normalization (Anime Chain 12–60 seconds; Emoji Anime Guess 12–45 seconds) so a lobby cannot persist timer settings that its engine silently clamps differently.
- Closed an Emoji Anime Guess roster authorization gap: the engine now requires the actor to appear in the server-owned `playerOrder` before accepting a guess, preventing an authenticated group member with a stray participant record from scoring or prematurely advancing a round. Added an integration regression test.
### CI regression repair — Guess Character create UI
- The first full Flutter CI run after the engine configuration alignment failed in the existing `product_engines_screens_test.dart` check: the create sheet no longer rendered its Rules section because it incorrectly treated `usesRounds` as a prerequisite for all scoring-game settings.
- Updated the create sheet to show Rules for every scoring game, while only showing the rounds selector for games whose engine actually uses rounds. Configuration edits now preserve the registered `usesRounds` capability instead of forcing it to true.
- Updated the regression test to explicitly assert that Guess Character's Rules section remains visible. This addresses the observed failure without disabling or weakening tests.

## Session 4 — Multiplayer, Matchmaking & Recovery (in progress)

### Verified scheduler/recovery path
- The Cloudflare Worker's minute-level scheduled handler calls runGameSchedulers.
- runGameSchedulers invokes the generic Games domain's processExpiredGames before Mafia disconnect/phase processing.
- Generic waiting rooms are queried by WAITING + waitingDeadlineAt; expired rooms are transactionally cancelled, their group active-game pointer is cleared, and the existing announcement is replaced with a cancellation card.
- Active games are queried by IN_PROGRESS + deadlineAt; the owning engine's onTimeout settles expired turns/rounds, with reward settlement guarded against duplicate distribution.
- Client game and participant state are Firestore snapshot streams; after connectivity returns, the repository re-subscribes to the authoritative documents rather than rebuilding state from local guesses.

### Session 4 defect found and fixed
- Re-entry capacity bypass: joinGame previously exempted a participant with leftAt from the max-player check. A departed player could rejoin a full lobby, exceeding its configured capacity.
- Duplicate turn-order entry: Rejoining appended the same UID to playerOrder again.
- Fixed both in functions/src/gamesDomain.js: all joins now obey the same capacity bound, and playerOrder is deduplicated while the participant count is incremented only for a valid re-entry.
- Added regression tests for simultaneous competing joins and re-entry into a full lobby.

### Existing coverage confirmed
- Concurrent duplicate join requests for the same UID are idempotent.
- Concurrent start requests promote only once.
- Interrupted STARTING state can be promoted after an authorization recheck.
- Expired waiting rooms clear group pointers and replace stale lobby cards.
- Expired active-game deadlines invoke the game engine timeout path; a second scheduler pass does not distribute rewards twice.

### Remaining Session 4 acceptance work
- Verify latest branch CI for the new concurrency/re-entry tests.
- Extend explicit tests for full-room rejection, rejoin after terminal state, and scheduler retry behavior where the current fake Firestore can model transaction contention.
- Confirm no generic-game session can be revived after COMPLETED/CANCELLED; retain server terminal-state rejection.
- Keep PR #274 open until the full Session 4 acceptance matrix and later sessions are complete.

## Session 5 — Chat Integration & Game Activities (in progress)

### Lifecycle-card defect found and fixed
- The previous card projection used different message IDs for created, started, and completed events. The cancellation path alone reused the created-card ID.
- This left the original lobby card in chat after a game started or completed, preserving a stale Join affordance.
- Updated functions/src/chatCardWriter.js so all generic game lifecycle events (created, started, completed, cancelled) use one deterministic message ID per game: card-game-{gameId}-lifecycle.
- Mafia phase activity messages retain distinct IDs so phase updates do not overwrite the lifecycle card.
- Added regression assertions proving started, cancelled, and completed projections reuse the created lobby-card ID.

- Added an integration-style writer test that sends created → started → completed activities and asserts the group contains exactly one lifecycle message whose final state is completed and whose mediaId remains the exact gameId.
- writeAdminChatCard uses deterministic document set(), so the lifecycle projection updates the existing message rather than appending duplicates.

### Existing integration path confirmed
- Game domains emit activity contracts through chatCardWriter; the Worker imports that shared projection and the shared admin-owned chat writer.
- The Game domain does not write Chat message internals directly. groupChat.writeAdminChatCard is the sole privileged projection writer and assigns the system sender.
- Game links route through PubgetLinks.gamePath and /game/{gameId}; the game details screen reloads the authoritative game document and its group context.
- Game creation is restricted by the server to group_chat creationSource and requires group membership; management checks creator or manageGames permission.

### Remaining Session 5 acceptance work
- Verify every create/start/complete/cancel event emits the lifecycle projection with the correct groupId and gameId.
- Verify retries and repeated event delivery overwrite the same card without duplicate messages.
- Verify terminal cards expose no Join action in the actual chat widget and that card taps resolve the same gameId.
- Verify group chat entry point and role-based create/manage permissions against the Master Spec.
- Run chat-card, game-domain, Worker and Flutter route/widget tests and inspect latest CI results.

## Session 6 — Mafia Integration & Game Separation (in progress)

### Master Spec checks and fixes
- Re-read locked Master Spec §12 and §13. Generic Games remains limited to Guess Character, Anime Chain, and Emoji Anime Guess; Mafia remains a separate domain and collection.
- Verified that GameTypeRegistry.all lists Mafia as the fourth Game Center game with genericCreate: false, and GameCreatePage branches Mafia to MafiaProvider.create (the dedicated createMafiaGame callable) before navigating to /mafia/{gameId}. The generic server registry excludes Mafia entirely; no shared Games engine or collection is used.
- Firestore mafiaGameCreate rules allowed direct client creation with legacy bounds (2–50), bypassing the server's SAMURAI+ and 7–15 policy. Removed that client create path; mafia_games creation is now callable/server-only. Added a rules regression test using a valid-looking legacy 2–50 lobby payload.
- Unknown Mafia phases previously fell back to NIGHT. Both Functions and Worker phase flow now return no transition for unknown phases, and both schedulers fail explicitly rather than silently restarting a corrupted game at night.
- Night actions now reject players whose canUseAbility is false and reject expired phase deadlines. Votes and discussion end-turn actions also reject expired server deadlines. Functions and Worker action handlers were kept in parity.
- Disconnect expiry is terminal for that player's reconnect window: inactive players are not repeatedly rewritten, and a heartbeat after inactiveAt is rejected. Functions and Worker paths were updated together.
- Vote tie/skip transitions now re-check phase, day, vote round and the resolved-round marker inside the transaction, so overlapping schedulers cannot advance a revote twice. Added concurrent tie-resolution coverage.
- MafiaStarted now replaces the original waiting/Join card instead of creating a separate phase card that left the Join affordance behind. Added a regression test.
- Vote eliminations now emit Mafia chat activity. Lobby expiry, invalid starting rosters and a host leaving during STARTING now project a cancellation card. Existing night elimination, phase, win, reward and history paths were reviewed.
- Added pending finalization recovery: once GAME_OVER is committed, finalizationState=pending is recoverable by the scheduled path; history/reward writes are idempotent and the state moves to complete only after they finish. Added a composite Firestore index and recovery test. Mirrored recovery in the Cloudflare Worker scheduler and win adapter.

### Current acceptance status
- Static review confirms Mafia is excluded from functions/src/gamesDomain.js generic GAME_TYPES and has its own mafia_games collection, callables, role assignment and phase engine.
- Added coverage for unknown phase rejection, action deadline evaluation, concurrent revote transition, pending finalization recovery, server-only Mafia creation and Mafia Game Center visibility.
- Latest changes have triggered CI, Worker validation and Flutter validation. Their results are not yet available; do not mark Session 6 closed until the latest commit's checks finish and failures are fixed.
- Group-scoped Game Center Active/Waiting now includes the separate mafia_games collection through MafiaRepository; a dedicated composite index supports the query. Recent/History aggregation for mafia_history remains to verify.
- CG-08 is addressed: MafiaRepository and UnavailableMafiaRepository now default to the locked 7–15 bounds.
- CG-09 is addressed for generic Games: Active/Waiting queries now use canonical uppercase STARTING/IN_PROGRESS and CREATED/WAITING statuses, matching server writes.
- Still to verify before closure: end-to-end disconnect/reconnect against both Worker and Functions adapters; role privacy after elimination and after final reveal; all role-specific actions and the complete phase sequence against the locked spec; reward/history recovery after injected failures; and Recent/History aggregation for the separate mafia_history collection.
- Session 5's durable chat-projection retry/outbox finding (CG-06) remains open; this session does not silently close that earlier acceptance item.
