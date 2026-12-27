# Network connectivity and failure handling

## Responsibility

The shared `NetworkService` is a lightweight reachability hint. It does not
replace Firebase's own connection handling or a feature repository's handling
of request failures.

The dependency direction remains:

```text
Widget → Provider/Controller → Repository/Service → Firebase or HTTP API
                   ↑
             NetworkService
```

## Platform probes

- Android, iOS, desktop: try two independent HTTPS 204 connectivity-check
  endpoints. A single DNS lookup for `example.com` is not sufficient evidence
  of internet access; DNS failure for one unrelated hostname must not mark the
  entire device offline.
- Web: use `navigator.onLine` as a link-state hint. Browsers do not provide a
  portable, unrestricted cross-origin internet probe. A feature's actual
  Firebase/API request remains authoritative.
- Unsupported platforms: remain optimistic rather than disabling all
  network-backed actions because no probe implementation exists.

The native probe accepts only HTTP 204. Redirects and captive-portal HTML
responses are not treated as a successful internet check. Each endpoint has a
bounded timeout, and failure of one endpoint falls through to the other.

## State and lifecycle

- Before the first probe completes, `status` is `unknown`, `isChecking` is true,
  and `isOffline` is false. Startup must never be presented as a confirmed outage.
- `online` requires a successful reachability probe or a successful real service
  request. `offline` requires an explicit platform link-down signal. A failed
  probe, timeout, DNS problem, captive portal, or unavailable probe endpoint is
  `unknown`, not `offline`.
- `canAttemptNetworkRequest` is true while the state is unresolved or
  unverified, and false only after an explicit platform link-down signal.
  This avoids blocking real requests during startup or while a probe endpoint
  is inconclusive; repositories must still handle the destination's result.
- `refresh()` coalesces concurrent calls into one probe. A timeout bounds
  probes; a failed probe cannot independently declare the device offline.
- A late initial-link lookup cannot overwrite a newer OS connectivity event.
- A successful destination request can call `noteSuccessfulRequest()` and
  supersede a stale `unknown` verdict.
- `dispose()` cancels polling and prevents late probe completions from
  publishing state.

## Error classification

A network probe only describes general reachability. It cannot prove that
Firebase, Cloud Functions, Firestore, Storage, or a third-party API is healthy.
Repositories must map destination-specific failures into the shared failure
taxonomy, and screens must distinguish confirmed offline, unverified connectivity, timeout,
permission, validation, rate-limit, and server-unavailable cases. A transport
failure is shown as offline only when the platform has explicitly confirmed
that no network link is present; missing network context is not proof of
outage. Do not show “check your connection”
for a permission error or a backend outage.

## Verification

Run:

```sh
flutter analyze --no-pub --no-fatal-infos
flutter test test/network_service_test.dart
flutter test --exclude-tags golden
```

Real-device checks are still required for Wi-Fi/mobile-data switching,
captive portals, airplane mode, DNS restrictions, and browser offline mode.

## Retry, timeout and recovery contract

- Worker read requests (core reads, identity lookups and group requests) have a
  20-second per-request timeout. Timeout is a service/request failure, not proof
  that the device is offline.
- Media operations retain operation-specific budgets: presign/resolve/delete
  requests are short; proxied and direct object uploads have longer limits
  because payload transfer time depends on file size and connection quality.
- `runWithRetry` defaults to **no automatic retry**. Callers must explicitly
  set `retrySafe: true` only for reads or operations protected by a stable
  idempotency key/server-side deduplication contract.
- Retryable failures are limited to transport, timeout, unavailable, rate-limit
  and transaction-conflict failures. Permission, validation and not-found
  failures are never retried.
- Total attempts are clamped to five, with bounded exponential backoff and
  jitter. There is no unbounded retry loop.
- A timeout does not cancel the underlying request. Therefore non-idempotent
  writes and uploads are not automatically replayed after an ambiguous timeout.
  The caller must reconcile the operation using its stable operation/object ID
  before offering a retry.
- R2 upload currently does not replay a timed-out upload. This avoids duplicate
  writes, but automatic resume across process restarts requires a persisted
  upload session/idempotency contract and is not claimed by this change.

## App-wide integration audit

The shared Firebase mapper and service-failure taxonomy are now applied to the
active Home discovery, Authentication profile/username, Anime Hub social,
Groups/Roleplay catalog and repositories, Mafia, Events, Social, Private Chat,
Fan Works and Notifications paths.

Integration rules:
- Firebase `unavailable` is `UnavailableError`, not `NetworkError`.
- Firebase `deadline-exceeded` is `TimeoutError`.
- HTTP/Worker 429 and Firebase `resource-exhausted` are `RateLimitedError`.
- HTTP/Worker 5xx are `UnavailableError`.
- 401/403 remain authentication/permission failures.
- Only transport-level failures such as `network-request-failed` / socket
  failures may become `NetworkError`.
- Missing/unavailable repository adapters must not fabricate an offline error.
- Stream adapter exceptions pass through the shared mapper rather than being
  converted from their raw string to `NetworkError`.

Regression coverage added for Home discovery outage/timeout classification and
Private Chat stream errors. The existing core failure-mapping and Worker status
tests remain part of CI. The audit is scoped to active `lib/` feature paths;
`lib_legacy/` is retained compatibility code and must not be treated as proof
that every legacy screen is migrated. Remaining release acceptance includes
full CI, runtime route smoke tests and device-level offline/reconnect scenarios.

### Upload-specific integration findings

- The generic `MediaUploadService` previously replayed an upload after transient
  failures even though each R2 provider call mints a fresh object key/session.
  A lost response after a successful write could therefore create an orphan
  duplicate. It now performs one write per attempt; ambiguous failures surface
  for reconciliation instead of automatic replay.
- Fan Works keeps its persisted resumable-session/chunk acknowledgement flow;
  retrying a chunk is tied to the same server-issued session.
- Kirari keeps its persisted R2 multipart upload ID, part ETags and fingerprint,
  so recovery resumes the same multipart object instead of creating a second
  object.
- These are distinct upload contracts; a generic retry loop must not wrap them.
