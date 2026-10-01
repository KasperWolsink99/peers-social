# Android application completion plan

Assessment date: 2026-10-01. This records a static comparison of the Android and
iOS implementations and the shared Python suite. Builds and tests were not run
for this assessment; implemented features are not a claim of passing tests.
Update this document as milestones are completed.

Milestone 1 implementation is now present: local content models/signing, SQLite
repositories, observable application actions, HTTP adapters and local-suite runner
selection. Milestone 2 implementation is also present: signed graph/visibility,
reconciliation, protocol-9 encoding/authentication/exchanges, observable peer state
and SQLite sync metadata. Build/device validation is still pending; no builds or
tests were run as part of implementation. Milestone 3 implementation is now present; multi-device execution and Android/iOS
interoperability validation are pending. Milestone 4 remains open.

## Goal and boundaries

Complete the native Kotlin application layer to mirror the iOS production
application behavior and pass the entire shared Python suite on Android,
including two- and three-app scenarios. Keep shared assertions platform-independent.

The Python suite exercises application behavior through a Debug HTTP adapter and
socket relay. Passing it does not establish UI parity or real Google Nearby
behavior. Those remain additional requirements for full iOS app parity.

Use the current schema and data formats. This app is not deployed: do not add
database migrations, legacy-data compatibility, or migration tests.

## Existing Android foundation

- Profile creation, defaults, Unicode whitespace trimming and duplicate rejection.
- Ed25519 identity, public-key-derived profile IDs, and version-2 canonical signed
  profile and profile-photo payloads.
- SQLite profile persistence, current-profile pointer and profile-photo files.
- Production private-key encryption through Android Keystore; isolated file keys
  in Debug test mode.
- Serialized application actions and observable profile startup state, including
  startup retry and persisted identity checks.
- Debug loopback HTTP server with `/health` and `/profile` endpoints.
- Android launcher with isolated namespaces, adb HTTP forwarding, process restart
  and log capture.

At the original assessment, the API and repositories supported profiles/photos
only. They now also support posts, comments, likes and deletion tombstones.
They also store remote profiles, signed connections and last-successful-sync dates.
Cross-platform signature interoperability still needs verification.

## Application scope and remaining work

Posts/feed, comments/likes and local deletion are implemented in milestone 1,
pending validation. Their peer propagation and replay/tampering coverage
can now use the Android socket transport and multi-device test support from milestone 3;
execution remains pending.
Sync foundations are implemented, pending validation. Scheduling hooks and graph/
introducer queries were implemented with the engine; their shared-suite verification
and broader production parity remain milestone 4.

| Area | Required behavior | Shared-suite coverage |
| --- | --- | --- |
| Posts and feed | Signed post model, image hashing/files, repositories, creation using the current identity, description trimming, persisted feed reload, ordering and duplicate prevention. | `test_posts.py`; post validation in `test_http_contract.py` |
| Comments and likes | Signed models and repositories, trimmed nonempty comments, like toggling with increasing sequence numbers, counts and current-user state. | Interaction setup and assertions in `test_deletions.py` |
| Deletion | Signed post/comment tombstones; author-only deletion; transactional cleanup of related interactions; unused image cleanup; retained tombstones that suppress stale content. Validate signatures before removal or suppression. | Local deletion, ownership, replay, ordering, tampering and propagation in `test_deletions.py` |
| Connections and visibility | Signed bilateral connections, remote profile storage, graph reachability, visibility filtering, connection counts and profile revision updates. | Approval and exchange in `test_peer_sync.py`; broader behavior needed for iOS parity |
| Sync protocol | Transport abstraction, discovery and approval state, identity challenge/proof authentication, inventory and graph exchange, missing-content bundles, acknowledgements and packet framing/reassembly. | `test_peer_sync.py`; synchronized deletion cases |
| Reconciliation | Verify entity signatures and image hashes; merge mutable records by revision/sequence; deduplicate immutable records; apply valid tombstones before content; repair missing/corrupt images; filter outgoing and incoming content using graph visibility. | Peer exchange and deletion replay/tampering cases |
| Scheduling | Resettable debounce, maximum wait, periodic fallback, immediate manual/reconnect sync, one queued follow-up for local changes/manual requests during an exchange, and onward forwarding of received changes. | `test_sync_scheduling.py` |

Match Swift's current production wire protocol and canonical signing format for
Android/iOS interoperability. Pay particular attention to UUID representation,
binary encoding, timestamps, UUID-keyed maps and Swift Codable enum encoding.
Do not substitute a test-only sync protocol for the production engine.

Scheduling must preserve the tested distinctions: periodic triggers during a busy
exchange do not queue a follow-up, successful sync restarts the fallback timer,
and received changes forward to other connected peers without repeated echoes.
Production timings are a 5-second debounce, 30-second maximum wait and 15-minute
fallback; Debug tests override these with positive finite intervals.

## HTTP and multi-device harness work

Endpoint scope from [the HTTP contract](test-http-api.md):

- Implemented posts/feed: `/posts`, `/feed`, `/posts/delete`.
- Implemented interactions: `/comments`, `/comments/delete`, `/likes/toggle`.
- Implemented local diagnostics: `/test/storage`, `/test/images`.
- Implemented peer controls: `/peers`, `/peers/connect`, `/peers/respond`, `/sync`.
- Implemented sync diagnostics: `/test/sync/inventory`,
  `/test/sync/export`, `/test/sync/import`, `/test/sync/events`.

Preserve status codes, JSON types, error envelopes, prerequisites, DTOs and
rejected-mutation behavior. Feed reads must reload persisted application data.
Diagnostic imports must use production validation and reconciliation; storage
diagnostics must expose the production deletion verifier result.

Implement a Debug-only socket transport following
[the relay contract](test-socket-transport.md). It must carry unchanged production
packets, preserve framing/order and link lifecycle semantics, and remain separate
from the sync engine. Configure it through explicit isolated test mode; partial
relay configuration must fail startup. Health must report `socket` or `disabled`.

Milestone 3 runner implementation:

- `tests/support/launchers/android.py` accepts relay/timing configuration, routes
  the loopback relay through per-device adb reverse rules and preserves configuration
  across process restarts. Cleanup removes only owned forward/reverse rules.
- `peer_apps` and `three_peer_apps` select native launchers for either platform.
  Optional `--peer-platform`/`--third-platform` select mixed Android/iOS peers
  for interoperability scenarios. Android uses explicit distinct `--android-device`, `--android-peer-device` and
  `--android-third-device` serials, with per-app logs and isolated namespaces.
- `scripts/test-android.sh` prepares three devices, starts missing emulators,
  installs the Debug APK on each and selects the full shared suite.

Android device selection, relay reachability, relay/timing intent extras, cleanup
and per-app logs are implemented. Keep assertions and the shared HTTP client free
of Android-specific behavior branches. Relay-only tests in `test_relay.py` already
exercise the Python relay without an app; they do not replace Android transport
integration coverage.

## Recommended milestones

### 1. Local content

- [x] Implement posts, feed and image storage.
- [x] Implement comments and likes.
- [x] Implement signed deletion and local cleanup/suppression.
- [x] Complete the corresponding HTTP endpoints and local diagnostics.
- [ ] Build and validate the milestone on an Android device/emulator when requested.

Acceptance coverage: profiles, profile restart, posts, HTTP error contracts and
single-app deletion scenarios.

### 2. Sync foundations

- [x] Implement remote profiles, bilateral connections and graph/visibility rules.
- [x] Implement signed models/factories/verifiers for every synchronized entity.
- [x] Implement inventory, graph and bundle construction/application.
- [x] Implement authentication, exchange lifecycle and Swift-compatible packet encoding.
- [x] Implement peer state, metadata and application refresh after received changes.
- [ ] Build/run foundation unit tests when requested and verify Android/iOS interoperability
  using the milestone 3 socket transport.

Foundation JVM unit coverage is listed in [the Android guide](../android/README.md#sync-foundation-unit-coverage).
It exercises production logic using test repositories/transport; it does not establish
SQLite/device behavior or replace the shared Python socket scenarios.

Acceptance behavior: valid changes merge idempotently, invalid signed data is
ignored, stale content cannot resurrect deleted entities, and visibility follows
the same graph rules as iOS.

### 3. Multi-device testing

- [x] Implement Debug socket transport and relay/timing configuration.
- [x] Implement peer controls, bundle import/export and sync-event diagnostics.
- [x] Enable Android two-/three-device fixtures and relay connectivity.
- [x] Extend the Android runner to select the full suite.

Debug JVM coverage in `SocketTestTransportTest` covers fragmented frames,
ordered opaque payloads and relay acknowledgements, stale approvals/payloads after
link replacement, stopped submissions/callbacks, fatal relay teardown and invalid
frame lengths (zero, oversized and unsigned overflow). Added shared HTTP contract
coverage checks profile prerequisites for all peer/bundle actions, malformed peer/
bundle requests preserving feed/storage/inventory, missing peers/approvals,
empty manual sync and event access before profile creation. Launcher-selection
coverage checks Android pairs/triples, iOS triples, mixed pairs/triples and
missing/duplicate/implicit device rejection. These tests are added,
not executed. Shell syntax, Python parsing and whitespace checks passed; these
are static checks, not application validation.

- [ ] Build and execute the full Android suite and verify Android/iOS wire interoperability when requested.

Acceptance coverage: bilateral sync, declined approval, departure during approval,
disconnect/reconnect, synchronized deletion, stale/tampered bundles and onward
deletion propagation. Verify Android/iOS wire interoperability in addition to
Android-only suite execution.

### 4. Scheduling and production parity

- [ ] Implement and verify all scheduler scenarios, including busy exchanges and
  onward forwarding.
- [ ] Implement profile editing, visibility updates and photo revision updates.
- [x] Expose connection/introducer queries and graph/peer observable state (implemented with milestone 2).
- [ ] Verify scheduler and graph/peer state behavior through the shared multi-device suite.
- [ ] Implement production Google Nearby transport and dependency composition.

Acceptance: the entire shared Python suite passes on Android with required
multi-device scenarios enabled. Validate Google Nearby separately on real devices.
UI parity is a separate workstream beyond this application-layer plan.

## Implementation references

- [iOS application entry point](../Peers/Application/API/PeersApplication.swift)
  and [repository interfaces](../Peers/Application/API/RepositoryInterfaces.swift).
- [iOS domain](../Peers/Application/Domain/): models, entity signing/verifying,
  connection graph and visibility.
- [Sync engine](../Peers/Application/Sync/SyncEngine.swift),
  [sync data service](../Peers/Application/Sync/SyncDataService.swift),
  [sync models](../Peers/Application/Sync/SyncModels.swift) and
  [scheduler](../Peers/Application/Sync/SyncScheduling.swift).
- [iOS storage](../Peers/Application/Storage/) and
  [Debug adapters](../Peers/App/Development/).
- [Android architecture/setup](../android/README.md),
  [shared test guide](../tests/README.md) and [Python scenarios](../tests/).

Keep the HTTP adapter thin: invoke production application actions rather than
writing directly to storage. Keep domain/application code independent of activity,
HTTP and concrete SQLite classes. Inject clock, scheduler, transport and storage
dependencies where needed to preserve the iOS architecture and observable behavior.

Run builds/tests only when explicitly requested by the user, per `AGENTS.md`.
Record actual validation results separately from checklist completion.
