# Peers

Peers is a local-first social app for iOS and Android. Each device stores its own
profile, posts, photos, comments and likes. Nearby devices synchronize directly
through Google Nearby Connections without a central server.

## Architecture

The two native apps implement the same behavior and sync protocol. They share a
[Python test suite](tests/README.md).

| Layer | [iOS](ios/Peers/) | [Android](android/README.md) |
| --- | --- | --- |
| UI | SwiftUI and AppState | Jetpack Compose |
| Application state | Swift and Combine | Kotlin and StateFlow |
| Storage | SQLite and image files | SQLite and image files |
| Identity protection | Keychain | Android Keystore |
| Production transport | NearbyTransport | NearbyPeerTransport |

Each app wires its dependencies in `AppComposition`. Views observe state and send
actions to `PeersApplication`, which coordinates domain rules and repositories.
Local actions and incoming sync data use the same repositories.

- **Domain** defines signed profiles, connections, posts, interactions and
  deletions. A connection requires signed approval from both profiles.
- **SyncEngine** authenticates peers, schedules exchanges and handles packets.
  Its `PeerTransport` interface lets the same engine run over Nearby or a Debug
  socket relay.
- **SyncDataService** compares inventories, selects eligible content, verifies
  incoming records and merges changes into local storage.

## Connections and visibility

Each app calculates reachability up to two hops. If Alice is connected to Bob
and Bob is connected to Charlie, Alice and Charlie are friends of friends.
They can see each other's profile photos. Alice's posts reach Charlie only if
she selects **Friends of friends**. With **Friends only**, Bob can see her posts
and Charlie cannot.

The two-hop limit applies to reachability, introductions and profile photos.
Peers can still exchange signed graph records beyond that range to establish
relationships and verify authorship.

## Shared tests

The [Debug HTTP adapter](docs/test-http-api.md) exposes application operations
to pytest. Multi-device scenarios use a [controlled TCP relay](docs/test-socket-transport.md)
to carry production sync packets. These scenarios cover application behavior
and persistence. Native radio transport and UI parity require separate checks.

See the [test guide](tests/README.md) for prerequisites, device setup and logs.
The default command runs the Android and iOS suites concurrently, then runs
two-device interoperability scenarios.

```sh
./scripts/test.sh
./scripts/test.sh --android
./scripts/test.sh --ios
./scripts/test.sh --interoperability
```

## Run on Android

With the Android SDK configured and a device connected via adb, run from the
repository root.

```sh
cd android
./gradlew :app:installDebug
adb shell am start -n nl.kasperwolsink.peers/.app.MainActivity
```

## Run on iOS

1. Open `ios/Peers.xcodeproj` in Xcode.
2. Select the `Peers` target and choose your development team under Signing & Capabilities.
3. Run on a physical iPhone or iPad. Nearby communication cannot be fully tested in the simulator.

Xcode resolves `https://github.com/google/nearby.git` from its `main` branch. The bundle identifier is `nl.kasperwolsink.peers`. The initial Nearby service ID remains `com.example.peers`. These identifiers do not need to match.

### Reset local state during iOS development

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

Nearby peers must use the same service ID. If you replace `com.example.peers`, update both apps and regenerate the Bonjour service type by taking the first 12 hexadecimal characters of the SHA-256 hash, uppercasing them, and formatting the result as `_<HASH>._tcp`. Then update `NSBonjourServices` in `ios/Peers/Info.plist`.

## Sync exchange

After authentication, sync exchanges inventories of entity IDs, versions and available image hashes before selecting content.

1. The initiator sends `syncInventory` describing its local data.
2. The recipient returns its inventory and only missing or newer profiles and connections in `syncGraphResponse`.
3. The initiator merges that graph, then sends its graph changes and eligible content missing from the recipient's inventory in `syncContent`.
4. The recipient merges the graph before applying content, then returns only missing or newer content in `syncBundle`, using the initiator's inventory to avoid echoing received data.
5. The initiator applies the response and sends `syncCompleted` with the result.

Both devices merge the other's graph before preparing content. Visibility and signature checks apply. Posts and comments are compared by ID. Mutable profiles, connections, photos, likes and deletion records are compared by revision or sequence. Likes and comments can arrive without resending an existing post. Missing or corrupt image files are omitted from the inventory so peers can repair them. Constructing an inventory therefore still reads and verifies local images.

Graph records already sent in an exchange are excluded from its content bundle. Inventories are rebuilt for each exchange, so reconnects and interrupted transfers do not rely on a timestamp as proof of delivery. An unchanged sync transfers inventory metadata and empty changes without post or image payloads.

The lower profile ID schedules periodic syncs. Either user can request a sync. If both initiate together, the lower profile ID's exchange wins. Each exchange has its own sync ID.

Peers uses sync protocol version 10. Devices using other protocol versions are excluded from discovery and connection requests. Both devices must run the updated app.
