# Peers

A minimal SwiftUI iOS app configured for [Google Nearby Connections for Swift](https://developers.google.com/nearby/connections/swift/get-started).

## Code structure

The project remains a single Xcode application target, organized into ordinary
folders. Xcode's synchronized `Peers` group includes the source files automatically.

```text
Peers/
  App/                 Startup and production dependency construction
    Development/       Debug sample-data generation
  UI/                  SwiftUI views and the thin AppState observation adapter
    Features/
    DesignSystem/
  Application/
    API/               PeersApplication, application state, repository contracts
    Domain/            Models, signing, connection graphs, visibility rules
    Storage/           SQLite, image files, Keychain, sync metadata
    Sync/              Sync sessions, wire protocol, data preparation and merging
      Transport/       Nearby implementation of PeerTransport
```

```text
SwiftUI -> AppState -> PeersApplication -> Domain rules / Repository interfaces
                              |
                              +-> SyncDataService -> Repository interfaces
                              |
                              +-> SyncEngine -> PeerTransport -> NearbyTransport
```

`PeersApplication` is the production entry point for actions and queries. It
publishes state with Combine and runs on the main actor. `AppState` forwards
operations and observation to SwiftUI; views do not access the sync engine or
storage directly. Existing synchronous operation results and error state are
retained. Sync requests initiate an exchange; peer status and last-successful-sync
dates expose its progress and outcome.

`AppComposition` constructs production dependencies. Repository creation is a
throwing closure so startup failures remain visible and retryable. Database and
image directories are injected, as are the identity key store, clock, scheduler,
sync metadata store, and transport. Production keeps the existing database path,
image paths, Keychain identifiers, and UserDefaults keys.

The sync engine owns authentication, packet encoding/chunking, protocol version 7,
and graph-before-content exchange. It calls application callbacks to prepare or
apply data. Only `NearbyTransport` imports the Nearby SDK; the simulator restriction
lives there, so a future alternative transport can run the same engine in a
simulator. Transport callbacks and scheduled actions must run on the main queue.

A Debug-only HTTP adapter calls `PeersApplication` directly when explicitly enabled
with `PEERS_TEST_MODE=1`. It provides isolated profile/post/feed scenarios with peer
networking disabled. See [the test HTTP API guide](docs/test-http-api.md) for startup,
JSON contracts and curl examples. The [shared Python HTTP suite](tests/README.md)
exercises profile, post and error-contract scenarios against an installed Debug app.
An alternative peer transport is not included yet.

## Run HTTP tests

On a Mac with Xcode, an installed iOS simulator runtime, and Python 3.11+:

```sh
./scripts/test.sh
```

The script reports progress while setting up Python, booting a simulator, building
and installing the Debug app, running the tests, and cleaning up. See the
[shared test guide](tests/README.md) for options and log locations.

## Run

1. Open `Peers.xcodeproj` in Xcode.
2. Select the `Peers` target and choose your development team under Signing & Capabilities.
3. Run on a physical iPhone or iPad. Nearby communication cannot be fully tested in the simulator.

Xcode resolves `https://github.com/google/nearby.git` from its `main` branch. The bundle identifier is `nl.kasperwolsink.peers`. The initial Nearby service ID remains `com.example.peers`; these identifiers do not need to match.

## Changing the service ID

Nearby peers must use the same service ID. If you replace `com.example.peers`, regenerate the Bonjour service type by taking the first 12 hexadecimal characters of the SHA-256 hash, uppercasing them, and formatting the result as `_<HASH>._tcp`. Then update `NSBonjourServices` in `Peers/Info.plist`.

## Sync exchange

After authentication, each sync exchanges graphs before selecting content:

1. The initiator sends `syncGraph` with its known profiles and connection records.
2. The recipient verifies and merges that graph, then returns its merged graph in `syncGraphResponse`.
3. The initiator verifies and merges the response, selects eligible content for the recipient, and sends `syncContent`.
4. The recipient validates and applies that content, then selects content for the initiator and returns it in `syncBundle`.
5. The initiator applies the response and sends `syncCompleted` with the result.

Both devices therefore merge the other device's graph before preparing content. A graph processing failure ends the connection before content is sent. Content still undergoes signature and visibility checks on receipt, and syncs still send full eligible bundles rather than only changed records. Each exchange has its own sync ID, allowing both devices to initiate exchanges concurrently.

This exchange uses Nearby protocol version 7; devices using older protocol versions are excluded from discovery and connection requests.
