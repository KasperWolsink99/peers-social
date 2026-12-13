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

After authentication, both peers synchronize the social graph before advertising content.

1. The initiator sends profile revisions and connection sequences in `syncInventory`.
2. The responder returns its graph inventory and missing or newer profiles and connections in `syncGraphResponse`.
3. The initiator merges those changes and sends the remaining graph updates in `syncGraphComplete`.
4. The responder merges the graph and sends its full content metadata in `syncContentInventory`.
5. The initiator replies with its own metadata in `syncContentInventory`. Both peers now know what the other holds.
6. The responder sends the permitted content the initiator lacks in `syncContent`.
7. The initiator applies the content and returns the permitted content the responder lacks in `syncBundle`.
8. The responder applies the response and sends `syncCompleted` with the result.

Authenticated peers share profiles, connections and content metadata regardless of hop distance. Inventories can reveal post and comment IDs, image hashes, profile photo revisions, like records and deletion history even when the recipient cannot view the post. Content inventories include profile revisions to avoid sending profiles twice.

The sender checks the recipient's distance from each author before sending posts, images, comments or likes. Profile photos follow the two-hop reachability rule. Missing or corrupt images are omitted from inventories so peers can repair them. Signed deletions propagate independently of current visibility so devices can remove stale copies after access changes.

Graph records already sent in an exchange are excluded from its content bundle. Inventories are rebuilt for each exchange, so reconnects and interrupted transfers do not rely on a timestamp as proof of delivery. An unchanged sync transfers inventory metadata and empty changes without post or image payloads.

The lower profile ID schedules periodic syncs. Either user can request a sync. If both initiate together, the lower profile ID's exchange wins. Each exchange has its own sync ID.

Peers keeps the sync protocol at version 1 until the first release. Development builds can have incompatible message formats even when their protocol versions match. Use matching builds on both devices. After release, increment the protocol version for breaking changes. Devices with different protocol versions ignore each other during discovery and connection requests.
