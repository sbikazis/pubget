# Events Step 1 — Architecture Audit & Foundation Repair

Date: 2027-01-02  
Scope: Pubget Events only. Master Spec is authoritative; no edits to the locked specification or `lib_legacy`.

## Architecture map

| Capability | Flutter entry | Provider / repository | Backend |
|---|---|---|---|
| Draft create/update | `EventBuilderPage` | `EventBuilderProvider` → `FirebaseEventRepository.saveDraft` | Worker `/callables/saveEventDraft` → `EVENT_ROUTES` → `events.saveEventDraft` → `events` |
| Preview/publish | Builder preview/publish | Firebase repository | Worker callables → Events domain; Functions exports remain parallel compatibility entry points |
| Lifecycle | Event details / provider | Repository lifecycle methods | `cancelEvent`, `endEvent`, `archiveEvent`, scheduled `processEventLifecycle` |
| Participation | Event details | Repository join/leave/submit | `joinEvent`, `leaveEvent`, `submitEventResponse` |
| Read/discovery | Event list/details | Provider → repository | Firestore reads constrained by Rules; group discovery uses `getGroupEvents` callable |
| Comments/reactions/report/analytics | Event details | Provider → repository | Worker callables and Functions exports |
| Crosspost | Crosspost sheet | Repository | `crosspostEvent` callable |
| Media | Event builder uploader | `FirebaseEventImageUploader` | Pubget media Worker; Firestore stores metadata/keys, not media bytes |
| Deep links | App router | Event detail route | Canonical path `/event/{id}` |

## Findings

1. **Poll contract contradicted the locked specification.** Master Spec §14.7 says Poll option images are optional, but Flutter validation and the server rejected every option without an image. Fixed both validators and changed backend regression tests to prove text-only Poll options can be saved.
2. **Type coverage is not yet complete in the creation UI.** The server/model registry know the 12 canonical types, but `EventTypeRegistry.creatableTypes` and the builder expose only Poll and Theory. This is a functional scope gap for Step 3, not a missing callable route; it must be addressed before the full Events PR is accepted.
3. **Client/server type inventories align at 12 canonical types.** Legacy aliases `multipleChoice` and `versus` are compatibility aliases and must not become extra persisted types.
4. **Callable routing is present for the lifecycle and interaction methods inspected.** Flutter repository paths correspond to Worker `EVENT_ROUTES`; Worker creates the Events domain and exposes the route map. Firebase Functions exports the same domain methods as compatibility endpoints.
5. **Firestore writes are server-owned.** Root Events and subcollection client writes are denied. Reads are gated by creator/global/group/multi-group visibility; responses remain private until event end except to their owner.
6. **Multi-group visibility has an explicit 10-group cap in Rules.** Server validation and group membership checks must continue to enforce the same cap.
7. **Indexes exist for Events query families.** Their field combinations still require emulator/runtime verification against every actual repository query; index presence alone is not proof of successful production queries.
8. **No direct Events-to-Game-Engine dependency was found in the Events domain header or Worker wiring.** The domain imports group permission helpers and the shared catalog for catalog-backed comparison validation, not a game engine.
9. **The repository contains a dedicated event media uploader and canonical `/event/{id}` deep-link contract.** Full end-to-end media grants, route auth-return behavior and social integration are retained for subsequent integration acceptance tests.

## Foundation changes in this step

- Aligned Poll image validation with Master Spec §14.7 in Flutter and Functions.
- Added/updated backend regression coverage for image-optional Poll options.
- Kept server-side validation authoritative; supplied image references still pass the existing media-reference validation.
- Added this audit map and findings so later steps can implement against one verified contract.

## Remaining gates before Step 1 can be declared closed

- Run the Events Functions test file and full Functions syntax/unit suite in CI.
- Run Flutter Events model/provider/widget tests and `flutter analyze`.
- Verify Worker TypeScript build/tests and all 18 Event route handlers against domain methods.
- Verify every Events composite query against Firestore indexes in emulator or CI.
- Verify app-router route registration and deep-link auth restoration; inspect Event integration call sites in Home, Groups, Chat and Notifications.
- Close all failures found by those runs in this same PR. No later Events step may begin until this gate is green.

## Explicit non-goals

No Master Spec edits, no `lib_legacy` edits, no fake data, no CI bypass, no new Event types, no changes to unrelated systems.
