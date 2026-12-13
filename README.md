# Peers

A minimal SwiftUI iOS app configured for [Google Nearby Connections for Swift](https://developers.google.com/nearby/connections/swift/get-started).

A native Kotlin Android application layer lives in [`android/`](android/README.md).
It implements profiles and local content, mirrors the application/storage boundaries
below, and reuses the Python tests through a debug HTTP adapter. Signed graph,
reconciliation and protocol-9 sync foundations are implemented; Android socket
test transport, multi-device execution, UI and production Nearby remain future
milestones. See the [completion plan](docs/android-application-plan.md).

## Code structure

Platform projects live in `ios/` and `android/`. Shared documentation, scripts,
and Python tests live in the root-level `docs/`, `scripts/`, and `tests/` folders.
The iOS Xcode project is `ios/Peers.xcodeproj`, with its source in `ios/Peers/`.

The iOS project remains a single Xcode application target, organized into ordinary
folders. Xcode's synchronized `Peers` group includes the source files automatically.

```text
ios/Peers/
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

The sync engine owns authentication, packet encoding/chunking, protocol version 9,
and graph-before-content exchange. It calls application callbacks to prepare or
apply data. Only `NearbyTransport` imports the Nearby SDK; the simulator restriction
lives there, so a future alternative transport can run the same engine in a
simulator. Transport callbacks and scheduled actions must run on the main queue.

A Debug-only HTTP adapter calls `PeersApplication` directly when explicitly enabled
with `PEERS_TEST_MODE=1`. It provides isolated profile/post/feed scenarios with peer
networking disabled. See [the test HTTP API guide](docs/test-http-api.md) for startup,
JSON contracts and curl examples. The [shared Python HTTP suite](tests/README.md)
exercises profile, post and error-contract scenarios against an installed Debug app.
Peer synchronization tests use a Debug-only TCP relay with two iOS simulators; see
[the socket transport guide](docs/test-socket-transport.md).

## Build Peers

Run from a Git checkout with the release tags fetched. Android requires JDK 17
and the Android command-line SDK with platform 35 and build tools installed.
Set `ANDROID_HOME` if the SDK is outside the usual locations. iOS requires
macOS and full Xcode with the iOS SDK. No running device is required.

```sh
./scripts/build.sh                     # Debug builds for both platforms
./scripts/build.sh --android --release # Unsigned release APK and AAB
./scripts/build.sh --ios --release     # Unsigned iOS device archive
./scripts/build.sh --release --signed  # Distribution builds for both
```

`./scripts/build-android.sh` and `./scripts/build-ios.sh` select one platform.
Add `--clean` to clean native build products first. The scripts leave previous
versions in `dist/`, print the resulting paths and sizes, and never install,
run tests or upload a build.

| Options | Android | iOS |
| --- | --- | --- |
| Default | Debug APK | Simulator app |
| `--release` | Unsigned APK and AAB | Unsigned device archive |
| `--release --signed` | Signed APK and AAB | Signed archive and App Store Connect IPA |

Outputs live in `dist/<platform>/<debug-or-release>/`. Unsigned artifacts
cannot be installed directly. The signed APK can be installed directly.
The IPA is for App Store Connect, including TestFlight.

### Versions from Git

Both build and test scripts use the same Git metadata. Tag the first stable
release `v1.0.0`. A tag on HEAD takes precedence, otherwise the highest reachable
`vMAJOR.MINOR.PATCH` tag supplies the numeric version. Before the first tag
the version is `0.0.0`. The build number is `git rev-list --count HEAD`.
Publish from a single advancing history, since parallel branches and rebuilds
can reuse build numbers. Signed builds require a full checkout.

The display version appears in artifact names and is embedded in the Android
`peers_display_version` string resource and the iOS `PeersDisplayVersion` key.
For example, five commits after `v1.0.0` it is `1.0.0-dev.5+abc1234`. Before
the first tag it is `0.0.0-dev+abc1234`. Local changes append `-dirty`.
Release builds work on untagged and modified checkouts. Direct Gradle and
Xcode builds without the scripts default to version `0.0.0`, build 1.

### Signing

For `./scripts/build-android.sh --release --signed`, provide these environment
variables through your shell or secret manager. Keep the keystore and passwords
outside the repository and back them up securely.

- `PEERS_KEYSTORE` is the absolute path to the signing keystore.
- `PEERS_STORE_PASSWORD` unlocks the keystore.
- `PEERS_KEY_ALIAS` selects the signing key.
- `PEERS_KEY_PASSWORD` unlocks that key.

For `./scripts/build-ios.sh --release --signed`, configure an Apple Developer
account in Xcode with distribution access to the project's team. Automatic
signing can update provisioning profiles. Export preserves the Git-derived
version and build number. Before App Store submission, supply the missing
1024×1024 iOS icon in the AppIcon asset catalog.

## Run HTTP tests

Run both complete platform suites concurrently:

```sh
./scripts/test.sh
```

Use `./scripts/test.sh --android` or `./scripts/test.sh --ios` to run only one
platform. Each suite prepares its devices, builds and installs the Debug app,
runs all tests (including peer synchronization), and cleans up. Requires the
selected platforms' prerequisites: see the [shared test guide](tests/README.md)
for setup, options, and log locations.

## Run

1. Open `ios/Peers.xcodeproj` in Xcode.
2. Select the `Peers` target and choose your development team under Signing & Capabilities.
3. Run on a physical iPhone or iPad. Nearby communication cannot be fully tested in the simulator.

Xcode resolves `https://github.com/google/nearby.git` from its `main` branch. The bundle identifier is `nl.kasperwolsink.peers`. The initial Nearby service ID remains `com.example.peers`; these identifiers do not need to match.

## Reset local state during development

Debug builds support `--reset-state` when launched from Xcode, including on a
physical iPhone:

1. Choose **Product > Scheme > Edit Scheme**, then **Run > Arguments**.
2. Add `--reset-state` under **Arguments Passed On Launch** and enable its checkbox.
3. Run Peers on the selected device.
4. Uncheck the argument afterward to preserve data on subsequent Xcode runs.

Every launch with this argument deletes the local database (including SQLite
sidecar files), saved post and profile images, app preferences including sync
metadata, and Peers' identity signing key in Keychain. This happens before normal
storage and sync initialization, so the app can create a fresh identity. If any
throwing reset operation fails, startup stops and reports the error.

Launching from the Home Screen does not pass the argument. Release builds ignore
it. Isolated HTTP test mode (`PEERS_TEST_MODE=1`) takes precedence and does not reset
production storage. Other devices retain their data and may sync it back later.

## Changing the service ID

Nearby peers must use the same service ID. If you replace `com.example.peers`, regenerate the Bonjour service type by taking the first 12 hexadecimal characters of the SHA-256 hash, uppercasing them, and formatting the result as `_<HASH>._tcp`. Then update `NSBonjourServices` in `ios/Peers/Info.plist`.

## Sync exchange

After authentication, sync exchanges inventories of entity IDs, versions and available image hashes before selecting content:

1. The initiator sends `syncInventory` describing its local data.
2. The recipient returns its inventory and only missing or newer profiles and connections in `syncGraphResponse`.
3. The initiator merges that graph, then sends its graph changes and eligible content missing from the recipient's inventory in `syncContent`.
4. The recipient merges the graph before applying content, then returns only missing or newer content in `syncBundle`, using the initiator's inventory to avoid echoing received data.
5. The initiator applies the response and sends `syncCompleted` with the result.

Both devices merge the other's graph before preparing content. Visibility and signature checks still apply. Posts and comments are compared by ID; mutable profiles, connections, photos, likes and deletion records are compared by revision or sequence. Likes and comments can arrive without resending an existing post. Missing or corrupt image files are omitted from the inventory so peers can repair them; constructing an inventory therefore still reads and verifies local images.

Graph records already sent in an exchange are excluded from its content bundle. Inventories are rebuilt for each exchange, so reconnects and interrupted transfers do not rely on a timestamp as proof of delivery. An unchanged sync transfers inventory metadata and empty changes, rather than post/image payloads.

The lower profile ID schedules periodic syncs. Either user can request a sync; if both initiate together, the lower profile ID's exchange wins. Each exchange has its own sync ID.

This exchange uses Nearby protocol version 9; devices using older protocol versions are excluded from discovery and connection requests. Both devices must run the updated app.
