# Peers for Android

Native Kotlin application with a Jetpack Compose UI following the iOS design:
purple accents, rounded cards, circular avatars, and Feed/Nearby/Profile tabs. The application
layer implements profiles, posts/feed, comments, likes, signed deletion, connection
graphs, visibility, inventory/bundle reconciliation and the protocol-9 sync engine.
Debug socket transport, peer controls, signed bundle diagnostics, timing overrides
and multi-device fixtures are implemented. Production launches use Google Nearby;
isolated Debug tests can select socket transport. Build/device and Android/iOS
validation are pending.
The shared Python scenarios exercise the production application layer
through a debug-only HTTP adapter. Passing them still requires build/device validation.

## Structure

One Android application module, with ordinary package boundaries matching iOS:

```text
app/src/main/java/nl/kasperwolsink/peers/
  app/                      Activity, application lifetime, dependency construction
  application/
    api/                    PeersApplication, observable state, repository interfaces
    domain/                 Signed profiles/content/deletions, Ed25519 identity, canonical payloads
    storage/                SQLite repositories, image files, encrypted private-key storage
    sync/                   Authentication, wire codec, reconciliation, scheduling, transport contracts
app/src/debug/              Test composition and loopback HTTP adapter
app/src/release/            Production composition only
```

`PeersApplication` serializes actions and exposes `StateFlow<ProfileState>`. Its
repository factory is injected so startup errors become visible state and startup
can be retried. Neither domain nor application API depends on Android activities,
HTTP, or concrete SQLite classes. The activity hosts Compose screens; its
application runtime survives activity recreation. Screens observe lifecycle-aware
state and dispatch startup and mutations to an IO dispatcher.

`contentState` exposes posts, images, comments, like counts, current-user likes and
operation errors. Feed reads reload SQLite. Content dates use Unix milliseconds
from an injected clock; posts/comments/likes use version-2 signed payloads, while
deletion tombstones use version 3, matching iOS. Post deletion records a tombstone
and cascades comments/likes in one transaction. Comment deletion preserves its
surrounding post. Tombstones suppress later writes of the same authored entity;
unused image files and atomic recovery files are removed after content reload.

`graphState` exposes remote profiles/photos, bilateral connection IDs, distances
and shortest-path introducers. Graph edges require valid signed approvals from
both profiles; feed visibility follows the author's setting at distances 1/2/3.
Connection changes re-sign the current profile with its updated count and revision.
`peerState` exposes discovery, approval and exchange progress; successful sync
dates persist in SQLite. Storage, clock, transport, scheduler and timing can be
injected; engine callbacks/timers serialize with application actions on one monitor.

Sync exchanges authenticate signed profiles with a challenge/proof binding both
identities, then exchange inventories, graph changes, missing content and completion
acknowledgements. Incoming records are signature/hash checked and merged by ID,
revision or sequence. Tombstones apply before content, preventing resurrection.
Missing/corrupt post images and same-revision photos can be repaired.

`SyncCodec` explicitly matches Swift Codable: base64 binary fields, numeric visibility,
case objects for wire messages (including `_0` for an unlabeled connection), and
alternating UUID/hash arrays for UUID-keyed inventory maps. Peer packet dates use
seconds since 2001-01-01; diagnostic bundles use Unix milliseconds. Packet chunks
are at most 20,000 bytes and reassemble by transfer UUID/index/count. Compatibility
has been reviewed against the iOS source but is not yet device-validated.

The engine includes debounce/maximum-wait/fallback hooks, immediate manual/reconnect
sync, busy-exchange follow-ups and inventory-based onward forwarding. Shared Python
scheduler verification remains pending; Debug timing/event adapters are implemented.

Profile creation trims whitespace, defaults bio to empty and visibility to 1,
accepts visibility 1/2/3, and preserves the HTTP duplicate-profile/error contract.
Like Swift, it does not impose additional nonempty-name validation. SQLite stores
the complete signed profile and current-profile pointer transactionally. Optional
profile images are stored as files with signed photo metadata in SQLite.

Identity uses Ed25519; IDs are lowercase SHA-256 hashes of raw public keys. Profile
and photo signing use Swift's version-2 length-prefixed, big-endian canonical
payload format. Production encrypts the signing seed with an Android Keystore AES
key and keeps storage in the app's no-backup directory. Test mode uses a file seed
inside its isolated namespace, matching the iOS test architecture. Cross-platform
signature interoperability has not yet been exercised.

## One-command build and test

Prerequisites: Python 3.11+, JDK 17, and Android SDK command-line tools. Android
Studio is optional. On macOS, install the tools with
`brew install --cask android-commandlinetools`. Register your installed JDKs with
`jenv add /path/to/jdk` if using jenv. The script selects registered Java 17 for
Gradle without changing the global selection, and uses registered Java 21 for
newer SDK tools when available.

From the repository root:

```sh
./scripts/test-android.sh
# First use, if SDK licenses have not been accepted:
./scripts/test-android.sh --accept-sdk-licenses
# Choose three already-online emulators or physical phones:
./scripts/test-android.sh --device emulator-5554 --peer-device emulator-5556 --third-device emulator-5558
```

The script discovers the SDK from `android/local.properties`, `ANDROID_HOME`,
`ANDROID_SDK_ROOT`, or standard Android Studio/Homebrew locations. It installs
missing Android 35 SDK packages and the appropriate ARM64/x86_64 emulator image,
prepares Python, and selects three distinct online emulators. Missing devices are
created as `peers_api35_1`, `peers_api35_2`, or `peers_api35_3` and booted without
windows. Explicit device options can select physical phones. The script builds
once, installs on all three devices and runs the full shared suite, including
peer exchange, deletion propagation, replay/tampering, scheduling and restart
scenarios. Additional arguments go to pytest.

The selected Peers installation is replaced; production data is preserved. Do not
interact with the app during the suite. Only emulators started by the script are
stopped on completion, failure, or interruption. Existing devices remain running.
Run serially. Stages and 15-second heartbeats report progress; failures show log
tails, with full logs under `build/test-logs/android.*`.

The checked-in wrapper pins Gradle 8.11.1 with a distribution checksum; AGP is 8.9.2
and Kotlin is 2.1.20. First use needs network access for SDK packages, Gradle, and
Python/build dependencies. For manual Gradle use, set `ANDROID_HOME` or put
`sdk.dir=/absolute/path/to/sdk` in untracked `android/local.properties`.

Or perform the steps separately:

```sh
./android/gradlew -p android :app:assembleDebug
adb -s emulator-5554 install -r android/app/build/outputs/apk/debug/app-debug.apk
python3 -m venv tests/.venv
tests/.venv/bin/python -m pip install -r tests/requirements.txt
tests/.venv/bin/python -m pytest -c tests/pyproject.toml \
  tests/test_profiles.py tests/test_profile_persistence.py \
  --platform android --android-device emulator-5554 -v
```

Pytest requires an installed debuggable APK and never builds, installs, or boots
anything. With one online device, `--android-device` can be omitted for local
scenarios. The full suite requires three distinct explicit serials:

```sh
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests --platform android \
  --android-device emulator-5554 --android-peer-device emulator-5556 \
  --android-third-device emulator-5558
```

For Android/iOS interoperability, use already-installed Debug apps and an
explicit simulator UDID. The same shared assertions and relay carry production
packets across platforms:

```sh
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests/test_peer_sync.py \
  --platform android --android-device emulator-5554 \
  --peer-platform ios --ios-peer-device SIMULATOR_UDID
```

`--third-platform` similarly chooses the third app's platform; supply the matching
`--android-third-device` or `--ios-third-device`. Interoperability is not yet validated.

## Test lifecycle and contract

The shared client and profile assertions are unchanged. `AndroidLauncher` uses
`adb` to force-stop/start the app and forward a free host TCP port to device
loopback port 8765. It passes these activity extras:

- `PEERS_TEST_MODE` (boolean): explicitly enable the debug adapter.
- `PEERS_TEST_HTTP_PORT` (integer): device listener port.
- `PEERS_TEST_NAMESPACE` (string): generated canonical UUID, never a filesystem path.
- Relay host/port/token/endpoint and sync timing (strings), as defined in the
  [relay contract](../docs/test-socket-transport.md). Partial relay configuration
  and nonpositive/nonfinite timing fail startup.

Each ordinary launch gets a fresh storage namespace under `no_backup/PeersHTTPTests`.
Each process gets a fresh health `runID`. The restart fixture retains its namespace
while force-stopping/relaunching the process, checking SQLite and identity reload.
Cleanup removes only that test namespace and owned forward/reverse rules; it never clears the
package's production data. Interrupted processes may leave isolated test files.
Runs must be serial for a given device.

Implemented HTTP endpoints: `/health`, `/profile`, `/posts`, `/feed`, `/comments`,
`/likes/toggle`, `/posts/delete`, `/comments/delete`, `/test/storage`, and
`/test/images`, `/peers`, `/peers/connect`, `/peers/respond`, `/sync`,
`/test/sync/inventory`, `/test/sync/export`, `/test/sync/import` and
`/test/sync/events`, as defined in [the shared HTTP contract](../docs/test-http-api.md). Health reports
`socket` or `disabled` according to the selected transport. JSON types, UTF-8, visibility and base64 are checked
before mutations. The server binds only to device loopback, bounds headers to
16 KiB and bodies to 12 MiB, and closes each connection after its response.
Release source sets contain neither this adapter nor test-intent handling.

App logcat output is written to `app.logcat.log` in pytest's per-test temporary
directory and attached to failed scenarios. Startup failures also include the last
health response. The new `test_profile_survives_process_restart` checks stable
profile contents/identity, a new process run ID, and duplicate rejection after
restart. `test_content_and_deletions_survive_process_restart` also checks persisted
content, images, interactions, tombstones, continuing like sequences and signing
after restart. Both skip on iOS because that launcher currently always creates fresh storage.

## Sync foundation unit coverage

JVM unit tests under `app/src/test/` exercise the production Kotlin application,
signing, graph, codec and sync engine with in-memory repositories and a queued
packet transport. They complement the shared Python real-storage/device scenarios;
the Android runner selects the full shared Python suite. These unit tests were
added without running builds/tests; validation is pending.

Debug-only JVM coverage in `app/src/testDebug/` adds `SocketTestTransportTest`:
fragmented registration/discovery, ordered opaque sends with relay acknowledgements,
stale approval/payload isolation across replacement links, and stop failing pending
submissions while invalidating approval callbacks, fatal relay teardown and invalid
frame lengths (zero/oversized/unsigned overflow). It has not been run.

- `SigningAndGraphTest`: signed approval fields, challenge/both-identity proof
  binding, photo revision/hash binding, bilateral graph validation, shortest
  introducers, depth limit and visibility.
- `SyncDataServiceTest`: empty unchanged deltas; corrupt post/missing photo repair;
  interaction-only deltas and stale like rejection; post/comment deletions before
  and after content; replay/idempotence; tampered entity ID/author/date before and
  after content; signed profile/connection version merges; outgoing/incoming
  visibility; invalid content signatures and image hashes.
- `SyncCodecTest`: Swift-shaped UUID dictionaries, base64, packets and enum cases;
  Foundation/Unix date encodings and preserved signature validity; malformed JSON
  types/base64/UTF-8, unknown cases and incomplete UUID map pairs.
- `SyncEngineTest`: approved challenge/proof exchange with chunked content,
  interactions, metadata, signed connection counts and deletion propagation;
  rejection/departure; bad proofs; inconsistent packet counts; automatic reconnect.

Implementation references: [AGP compatibility](https://developer.android.com/build/releases/agp-8-9-0-release-notes),
[adb forwarding and activity launch](https://developer.android.com/tools/adb),
[Android Keystore key parameters](https://developer.android.com/reference/android/security/keystore/KeyGenParameterSpec),
[Gson strict parsing](https://github.com/google/gson/blob/main/Troubleshooting.md).

### Milestone 4 application actions and production transport

`PeersApplication.updateProfile(bio, newImageData)` trims the bio, signs a new
profile revision and, when supplied, a new independent photo revision.
`updatePostVisibility` signs and syncs changed visibility; setting the current
visibility is a no-op. Both refresh observable application data and schedule sync.

Production composition uses Google Nearby Connections (`P2P_CLUSTER`, service
`com.example.peers`, matching iOS). The activity requests location permissions on
older Android versions and Bluetooth/Nearby Wi-Fi permissions on newer versions.
Denied permissions can be retried from the foreground host. Debug test mode skips
Nearby permissions and retains the isolated socket/disabled composition.
Nearby serializes byte payloads per link and invalidates stale callbacks on stop.
Google Play services and real-device verification are required for production
transport validation; shared socket scenarios do not validate Nearby radios.

Additional `SyncEngineTest` coverage exercises debounce reset/maximum wait,
busy local/manual coalescing and periodic suppression, fallback reset, manual
cancellation of debounce, signed profile and photo revisions, persistence reload,
visibility filtering, and three-peer forwarding/graph queries without echoes.
This coverage has not yet been executed.

## Android interface

The UI includes profile creation with an optional photo, visibility settings,
photo posts and captions, likes, comments, authored-content deletion, profile
editing, three-column profile grids, connection lists, Nearby approval prompts
and sync status. Loading, empty, permission denial and operation failure states
have explicit screens or messages. The theme supports light and dark mode.

Photo selection uses the system photo picker without requesting library access.
Files are validated and limited to 10 MB before loading; display images are
downsampled off the main thread. Text drafts and navigation survive activity
recreation; selected photo bytes must be picked again after recreation.

The Debug APK has been built and the profile creation screen launched on an
Android 35 emulator. Full UI interaction and physical-device validation remain
pending.
