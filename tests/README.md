# Shared HTTP tests

These pytest scenarios call the production application API through the test HTTP
adapter. The assertions and HTTP client are platform-independent. Launchers support
iOS simulators and Android application behavior through the same HTTP contract. Android
implements local content and sync foundations, with Debug socket transport,
peer HTTP adapters and two-/three-device fixtures.
Android build/device validation remains pending.

Post scenarios cover ordered galleries of one through five pictures, rejection of
empty and oversized selections, persistence, deletion of all picture files, and
bidirectional gallery sync. Incoming bundles with reordered metadata, mismatched
hashes, excessive picture counts, missing bytes, or corrupt bytes must not
create a partial post. These scenarios exercise application behavior through the
HTTP adapter; picture selection and gallery gestures are not covered by UI tests.

Feed scenarios cover tied timestamps across cursor boundaries, deletion and
backfill, operations outside the window, order changes and restart, delayed
peer delivery, duplicate imports, repair of missing media after restart, and
isolation of receipt times from sync. They also cover toggling an existing like
after commenting on an unloaded post, holding arrivals while reading, refreshing
by button or return to top, and removing the final pending post.
One-shot read failures exercise startup recovery, appending a page, switching
sort order, and revealing pending posts by button or return to top. The scenarios
check that a failed read preserves the prior window and saved sort and that a
retry loads the intended posts, likes, and comments, including when the last
visible post is deleted before retrying pagination. They also cover a successful
post save followed by a failed refresh, retry availability across unrelated reads,
and requesting a page again after dismissing its error. The automatic sync
scenario also checks delivery to a peer when the sender's feed refresh fails.
The Debug adapter exercises the application window. Native scroll anchoring,
image eviction and gesture behavior still need device inspection.

## Run the suites

```sh
./scripts/test.sh           # Infrastructure, then Android and iOS, then interoperability
./scripts/test.sh --infrastructure # Python checks only, no mobile SDKs or devices
./scripts/test.sh --infrastructure -- -k relay # Filter infrastructure checks
./scripts/test.sh --android # Full Android suite only
./scripts/test.sh --ios     # Full iOS suite only
./scripts/test.sh --single-device # One Android emulator and one iOS simulator
./scripts/test.sh --android --single-device # One Android device only
./scripts/test.sh --two-device # Android pairs and iOS pairs
./scripts/test.sh --android --two-device # Two Android devices only
./scripts/test.sh --three-device # Android triples and iOS triples
./scripts/test.sh --ios --three-device # Three iOS simulators only
./scripts/test.sh --ios --single-device -- -k profiles # One simulator, filtered
./scripts/test.sh --interoperability # Two-device iOS–Android communication only
./scripts/test.sh -- -k profiles # Filter both suites
```

The default run checks `tests/infrastructure/` once before starting either
platform. These Python tests cover the relay, launcher selection, process reuse,
peer startup and teardown, deadlines and cleanup. A failure stops the run before
device setup. The infrastructure phase needs Python 3.11+ and installs the
shared dependencies in `tests/.venv`. Its logs are under
`build/test-logs/infrastructure.*`.

Explicit suite flags select only those suites. For example,
`./scripts/test.sh --infrastructure --ios` runs the checks before iOS.
The platform and interoperability scripts exclude the infrastructure directory.

Choose one of `--single-device`, `--two-device` or `--three-device` before
`--` to run only scenarios requiring exactly that many devices. The runner
prepares that number per selected platform. Single-device runs include startup
and restart cases. Two-device runs exclude three-device propagation scenarios.
The same flags work with the individual platform scripts and direct pytest.
When supplying existing devices, use `--device` for the first, `--peer-device`
for the second and `--third-device` for the third.

Device-count flags skip infrastructure and default to both same-platform suites.
Use `--interoperability` explicitly to run a mixed iOS–Android pair. It can be
combined with `--two-device` and an explicit platform flag to run both that
platform's pair scenarios and the mixed pair. The iOS option
`--skip-onward-propagation` still includes local cases and conflicts with
`--three-device`.

Pytest groups cases by fixture dependencies, preserving collection order
within each group. Each platform starts with single-device cases that reuse
the app, followed by fresh launches and restarts, two-device cases,
then three-device cases. This keeps local cases together so switching to
peers does not repeatedly discard the reusable app.

Verbose runs print a timing line after each case with the platform, case name,
total seconds and separate setup, call and teardown times. These durations
exclude device boot, building and installation. Add `-- --durations=15` for
a summary of the slowest phases at the end of the run.

With no options, all app tests run on each platform, including two- and three-device
scenarios. Tests within each platform run serially on that platform's devices.
After both platform suites finish and clean up, the master runs the two-device
iOS–Android communication scenarios. It exits unsuccessfully if any suite fails.
Interrupting the master stops the active suites and invokes their device cleanup.

Install the prerequisites described below for each selected platform. Output from
both suites shares the terminal; each platform also saves its own logs under
`build/test-logs`. The master uses separate `tests/.venv-android` and
`tests/.venv-ios` environments so concurrent dependency setup does not conflict.
Interoperability uses `tests/.venv-interoperability` and saves its pytest log under
`build/test-logs/interoperability.*`.
Additional arguments are forwarded to every selected suite script. Use the
individual scripts for platform-specific options when running both platforms.

## Test devices

The suite reserves `peers_test_1`, `peers_test_2` and `peers_test_3` on each
platform. Keep personal data off devices with these names. The runners start
the slots they need and stop them on exit, even if they were already running.

```sh
./scripts/devices.sh start  # Create missing devices and boot them
./scripts/devices.sh stop   # Shut down and retain devices for reuse
./scripts/devices.sh clean  # Stop and delete all reserved devices and their data
```

Append `--android` or `--ios` for one platform. Run these commands between
suites. Manual startup requires the Android 35 Google APIs image and emulator
tools for Android, or an installed iOS simulator runtime for iOS. The Android
test runner installs missing SDK packages during setup.

Cleanup uses exact names. It leaves differently named devices, SDK images,
runtimes and build caches alone. If several iOS simulators share a reserved
name, rename the duplicates before retrying. Explicit device options use
already-running devices instead of the corresponding automatic slots.

## iOS–Android interoperability

```sh
./scripts/test_interoperability.sh
./scripts/test_interoperability.sh --ios-device IOS_UDID --android-device emulator-5554
./scripts/test_interoperability.sh -- -k deletions
```

This script reuses the platform launchers to prepare one iOS simulator and one
Android device, build and install both Debug apps, and stop the automatic slots.
It requires the prerequisites of both platforms. Android SDK license acceptance
can be requested with `--accept-sdk-licenses`.

Only tests using the `peer_apps` fixture run: peer discovery/approval, bidirectional
post sync, two-device deletion scenarios, and two-device sync scheduling. Tests
using `three_peer_apps`, single-device tests, and relay/launcher unit tests are
excluded. Selection follows fixture dependencies, so new two-device scenarios are
included automatically. The first device is iOS and the second is Android; this
includes the existing bidirectional post exchange scenario. Communication uses
the Debug socket relay with production sync packets, rather than native radio
transport. Run serially with other device suites.

## Android application scenarios

See [Android setup and architecture](../android/README.md). Run the full shared suite
with one command:

```sh
./scripts/test-android.sh
```

Requires Python 3.11+, JDK 17 (registered with jenv when using jenv), and Android
SDK command-line tools. Android Studio is optional. The script discovers the SDK,
installs missing Android 35 packages, prepares Python, starts the three dedicated
emulators, installs the APK on each, and runs the full suite. Emulators run
without a window or Quick Boot snapshots. New AVDs request a 2 GiB data
partition, which does not cap total disk use. The runner stops automatic slots
on completion, failure or interruption.

On first use, accept SDK licenses with `./scripts/test-android.sh --accept-sdk-licenses`
or run `sdkmanager --licenses` yourself. To select an already-online emulator or
phones, use `./scripts/test-android.sh --device emulator-5554 --peer-device emulator-5556 --third-device emulator-5558`. Other arguments
are forwarded to pytest. Run serially. Progress heartbeats and failure log tails
match the iOS script; full logs are saved under `build/test-logs/android.*`.

For an already-installed Debug APK, run shared profile tests directly:

```sh
tests/.venv/bin/python -m pytest -c tests/pyproject.toml \
  tests/test_profiles.py tests/test_profile_persistence.py \
  --platform android --android-device emulator-5554
```

For the full suite, supply `--android-peer-device` and `--android-third-device`
as well. Optional `--peer-platform ios` or `--third-platform ios` selects a mixed
platform scenario; supply the corresponding explicit `--ios-peer-device` or
`--ios-third-device` simulator UDID. Every selected device must have the Debug app
installed. Shared assertions remain unchanged.

The launcher uses `adb` HTTP forwarding, relay reverse forwarding, isolated
per-test storage, and logcat capture.
`test_profile_survives_process_restart` additionally verifies profile and identity
reload and duplicate rejection after a process restart on both Android and iOS. Existing profile assertions
and `AppClient` are shared without platform branches.

`test_text_limits.py` covers Unicode scalar boundaries, whitespace, optional
empty fields, rejection and retry. The peer scenarios also check that oversized
signed fields cannot be trimmed into valid records or prevent unrelated imports.

The full suite also includes `test_posts.py`, `test_http_contract.py`,
`test_local_content.py`, `test_content_persistence.py` and all deletion tests. Local interaction scenarios cover attribution/trimming, image
hashes, increasing like sequences, empty-comment rejection, missing content and
profile prerequisites. Content restart coverage checks images, comments, likes,
tombstones and continuing signing/like sequences on both platforms. Build/device validation of
the Android implementation is pending.

## iOS one-command run

From the repository root:

```sh
./scripts/test-ios.sh
```

Requires macOS, full Xcode with an installed iOS simulator runtime, and Python
3.11 or newer. The script handles everything else:

1. Checks prerequisites.
2. Creates the Python environment if needed and installs dependencies.
3. Selects three distinct simulators, creating and booting them as needed.
4. Builds the current Debug app, reusing previous build results when possible.
5. Installs the app on all three selected simulators.
6. Runs the app suite, including peer synchronization, with live per-test results.
7. Shuts down the automatic slots.

Each stage is announced. Long setup/build commands print a heartbeat every
15 seconds. Full logs are saved under `build/test-logs/run.*`, and a failed
command prints its last 60 log lines before stopping. Failed runs return a
nonzero exit code. Cleanup also runs on interruption.

By default, the script uses three dedicated simulators. Use `--device`,
`--peer-device` and `--third-device` to specify already-booted simulator UDIDs.
The runner leaves those simulators running. It does not open the Simulator window,
but you may open it yourself to watch the app. Each selected simulator's existing
Peers installation is replaced with the current Debug build, and its running
Peers process is restarted. Do not interact with that app during the suite.

```sh
# Only profile tests:
./scripts/test-ios.sh -k profiles

# Choose a simulator and stop at the first failure:
./scripts/test-ios.sh --device YOUR-SIMULATOR-UDID -x

# Show script usage:
./scripts/test-ios.sh --help
```

Additional arguments are forwarded to pytest. Run the script serially; its
build directory and simulator lifecycle are not designed for concurrent runs.
The first run needs network access for Python dependencies and Xcode packages.

## Manual prerequisites

For running pytest directly, you need a booted iOS simulator with an already-built
Debug Peers app installed. The pytest launcher does not build/install the app or
boot simulators; the shell script above performs those steps. Ordinary single-device
cases reuse the running app with a new HTTP client after `POST /test/reset`
clears its UUID namespace. A failed case, failed reset or unexpected health
response forces a fresh launch. Request `fresh_launch` alongside `app` for
startup assertions. Tests using `restart_app` automatically get a dedicated
launch and preserve their namespace across restarts. Peer fixtures stop any
cached single app before starting their own isolated processes. The launcher
deletes its namespace when it stops the process.

## Manual install and run

From the repository root:

```sh
python3 -m venv tests/.venv
tests/.venv/bin/python -m pip install -r tests/requirements.txt

# With exactly one booted simulator:
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests --single-device

# Or select a particular already-booted simulator:
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests --single-device \
  --ios-device YOUR-SIMULATOR-UDID

# Run only the profile scenarios:
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests/test_profiles.py
```

Find simulator identifiers with `xcrun simctl list devices booted`.
Additional options are `--bundle-id` (default `nl.kasperwolsink.peers`) and
`--startup-timeout` (default 30 seconds). `--platform ios` is the default; `--platform android` selects the Android launcher. No endpoint or test-mode environment configuration is needed
in your Xcode scheme: the launcher sets `SIMCTL_CHILD_PEERS_TEST_MODE=1` and a
fresh `SIMCTL_CHILD_PEERS_TEST_HTTP_PORT` for every launch.

Run serially. Parallel pytest workers are rejected because relaunching one app
would invalidate another test's state. Concurrent suites must use different
simulators. The OS allocates an available localhost port before launch; there is
a short bind handoff window, so a competing process can still cause a startup
failure. Readiness checks verify API version, disabled transport, unconfigured
profile state, and a unique run ID for each process launch. Reset must retain that ID.

Each pytest item has a 90-second wall-clock budget. Override it with a positive
number of seconds, for example `./scripts/test.sh --ios -- --test-timeout 120`.
Setup and the test body share one deadline, leaving 20% of the budget (up to
15 seconds) for teardown. Teardown can also use unused setup and test time.
Readiness polling, state polling and HTTP requests respect the remaining budget.
A timeout identifies the blocked pytest phase (`setup`, `call` or `teardown`).
On the main thread of POSIX runners the suite uses SIGALRM to interrupt blocking
calls. With an existing real-time timer or without SIGALRM, enforcement relies
on operation timeouts and phase exit checks. Worker threads and native calls
that defer Python signal handling can delay cleanup beyond the budget.

HTTP calls default to a 30-second timeout, configurable with `--request-timeout`
for slower devices or emulators. Mutations are not retried. Android debug logs
record each request's method, path, response status and handling duration to help
diagnose timeouts. Readiness is
polled against a deadline. The app must remain in the foreground while requests
run. Startup failures report the latest response and application log tails.
Failed scenarios attach the simulator app's stdout/stderr logs to pytest output;
full files live in the temporary directory of the case that launched the process.

Each app and the relay get up to fifteen seconds each for teardown, capped by
the remaining test time with a one-second minimum for emergency cleanup.
Commands share that budget. If an operation fails, teardown still attempts
independent steps and reports failures together with the device or relay name.

## Layout and coverage

```text
conftest.py                 Launch, readiness, per-test isolation and cleanup
support/client.py           Requests client and successful-operation helpers
support/launchers/ios.py     simctl lifecycle only
fixtures/photo.png          Deterministic 1x1 PNG; no external download
test_profiles.py           Readiness, creation, defaults, trimming, visibility,
                            retrieval and duplicate-profile rejection
test_images.py             Scaling, explicit cropping, adaptive JPEG compression,
                            profile photos, validation and signed image sync
test_posts.py              Empty feed, post/image round-trip, authorship,
                            multiple posts and profile prerequisites
test_http_contract.py      Invalid JSON/types/base64, unknown paths, wrong
                            methods/content types and state after rejection
```

`AppClient.request()` returns the raw Requests response so negative tests can
inspect status, headers and error bodies. Success helpers check the documented
status and JSON content type before returning decoded DTOs. Requests ignore
ambient proxy configuration for localhost traffic.

All test data is generated through HTTP application operations. GET `/feed`
reloads persisted data, so the post round-trip exercises storage as well as the
in-memory create operation. Separate profile and content persistence scenarios verify
that data survives process restarts within a test. Deletion diagnostics expose signed records and the production verifier result;
the Python suite does not implement a second cryptographic verifier.

Peer synchronization uses a local socket relay and the two automatically selected
simulators. To select specific devices and run only peer scenarios:

```sh
./scripts/test-ios.sh --device FIRST_UDID --peer-device SECOND_UDID -k peer
```

Peer scenarios require at least two devices. The runner boots and installs on both
and shuts down the automatic slots. When invoking pytest directly without a
second device, `test_peer_sync.py` scenarios skip; local tests use disabled transport. `infrastructure/test_relay.py` exercises the relay protocol
without any simulator. Each multi-app scenario owns a fresh relay
and separate application namespaces, HTTP ports and logs. Peer apps start
concurrently on distinct devices and shut down concurrently before the relay
closes. Scenarios still run serially on each set of devices.

See [the socket transport contract](../docs/test-socket-transport.md) for manual
invocation, framing, lifecycle semantics and Android integration requirements, and
[the HTTP API contract](../docs/test-http-api.md) for peer controls and observable
sync state. The simultaneous sync scenario holds relay traffic until both peers
have started a manual sync. It checks convergence and a subsequent exchange on
the same connection, including in the interoperability suite.

## Deletion business scenarios

`test_deletions.py` groups assertions by user scenario: deleting a post includes
its comments, likes, image file, tombstone, timestamp/signature, and preservation
of unrelated content. Comment deletion likewise checks that the surrounding post
and interactions remain intact. It also covers ownership rejection, ordinary
socket sync, repeated sync, offline/stale content, deletion arriving first,
and tampered tombstones before and after content. A three-device scenario checks
that an offline comment deletion reaches a friend after the post author changes
the default from two hops to one. The original post remains visible two hops
away while the new post, its media and its interactions stay within one hop.

Peer sync scenarios check that changing the default in either direction preserves
signed limits, and that altering a post limit invalidates the signed post and
prevents import of its images and interactions.

Single-app deletion cases use the normal launcher. Two-app cases
use `peer_apps` and `PeerRelay`, with real independent app databases/identities.
The relay controls discovery and disconnection and forwards unchanged production
packets. Controlled replay/tampering cases use the documented Debug bundle
endpoints to exercise production validation deterministically; they do not claim
to test transport framing for injected bundles. There are no in-process virtual
peers and no UI tests.

```sh
./scripts/test-ios.sh --device FIRST_UDID --peer-device SECOND_UDID -k deletions
```

Onward-propagation scenarios run by default. The script boots and installs the
Debug app on all three simulators. To select them explicitly:

```sh
./scripts/test-ios.sh --device FIRST_UDID --peer-device SECOND_UDID --third-device THIRD_UDID
```

To explicitly skip onward-propagation scenarios and prepare only two simulators:

```sh
./scripts/test-ios.sh --skip-onward-propagation
```

An unavailable explicitly requested simulator causes an error.
Use pytest selection options such as `-k` or `--deselect` to opt out of other tests.
