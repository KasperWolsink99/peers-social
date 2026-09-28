# Shared HTTP tests

These pytest scenarios call the production application API through the test HTTP
adapter. The assertions and HTTP client are platform-independent. The initial
launcher supports an iOS simulator; Android will supply another launcher using
the same HTTP contract.

## One-command run

From the repository root:

```sh
./scripts/test.sh
```

Requires macOS, full Xcode with an installed iOS simulator runtime, two available iOS simulators, and Python
3.11 or newer. The script handles everything else:

1. Checks prerequisites.
2. Creates the Python environment if needed and installs dependencies.
3. Selects two distinct available simulators and boots them if necessary.
4. Builds the current Debug app, reusing previous build results when possible.
5. Installs the app on both selected simulators.
6. Runs the whole pytest suite, including peer synchronization, with live per-test results.
7. Shuts down only simulators the script booted.

Each stage is announced. Long setup/build commands print a heartbeat every
15 seconds. Full logs are saved under `build/test-logs/run.*`, and a failed
command prints its last 60 log lines before stopping. Failed runs return a
nonzero exit code. Cleanup also runs on interruption.

By default, the script prefers a booted iOS simulator, then an available iPhone
16 Pro, then another available device. It chooses two distinct devices using this
order; `--device` and `--peer-device` override either selection. It does not open the Simulator window;
you may open it yourself to watch the app. Each selected simulator's existing
Peers installation is replaced with the current Debug build, and its running
Peers process is restarted. Do not interact with that app during the suite.

```sh
# Only profile tests:
./scripts/test.sh -k profiles

# Choose a simulator and stop at the first failure:
./scripts/test.sh --device YOUR-SIMULATOR-UDID -x

# Show script usage:
./scripts/test.sh --help
```

Additional arguments are forwarded to pytest. Run the script serially; its
build directory and simulator lifecycle are not designed for concurrent runs.
The first run needs network access for Python dependencies and Xcode packages.

## Manual prerequisites

For running pytest directly, you need a booted iOS simulator with an already-built
Debug Peers app installed. The pytest launcher does not build/install the app or
boot simulators; the shell script above performs those steps. Each test restarts
the app because the HTTP adapter has no reset endpoint.

## Manual install and run

From the repository root:

```sh
python3 -m venv tests/.venv
tests/.venv/bin/python -m pip install -r tests/requirements.txt

# With exactly one booted simulator:
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests

# Or select a particular already-booted simulator:
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests \
  --ios-device YOUR-SIMULATOR-UDID

# Run only the profile scenarios:
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests/test_profiles.py
```

Find simulator identifiers with `xcrun simctl list devices booted`.
Additional options are `--bundle-id` (default `nl.kasperwolsink.peers`) and
`--startup-timeout` (default 30 seconds). `--platform ios` is currently the only
platform choice. No endpoint or test-mode environment configuration is needed
in your Xcode scheme: the launcher sets `SIMCTL_CHILD_PEERS_TEST_MODE=1` and a
fresh `SIMCTL_CHILD_PEERS_TEST_HTTP_PORT` for every launch.

Run serially. Parallel pytest workers are rejected because relaunching one app
would invalidate another test's state. Concurrent suites must use different
simulators. The OS allocates an available localhost port before launch; there is
a short bind handoff window, so a competing process can still cause a startup
failure. Readiness checks verify API version, disabled transport, unconfigured
profile state, and a run ID not seen by earlier tests in the session.

HTTP calls have explicit timeouts and mutations are not retried. Readiness is
polled against a deadline. The app must remain in the foreground while requests
run. Startup failures report the latest response and application log tails.
Failed scenarios attach the simulator app's stdout/stderr logs to pytest output;
full files live in pytest's per-test temporary directories.

## Layout and coverage

```text
conftest.py                 Launch, readiness, per-test isolation and cleanup
support/client.py           Requests client and successful-operation helpers
support/launchers/ios.py     simctl lifecycle only
fixtures/photo.png          Deterministic 1x1 PNG; no external download
test_profiles.py           Readiness, creation, defaults, trimming, visibility,
                            retrieval and duplicate-profile rejection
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
in-memory create operation. It does not verify persistence across app restarts:
relaunching intentionally creates a fresh data namespace. Deletion diagnostics expose signed records and the production verifier result;
the Python suite does not implement a second cryptographic verifier.

Peer synchronization uses a local socket relay and the two automatically selected
simulators. To select specific devices and run only peer scenarios:

```sh
./scripts/test.sh --device FIRST_UDID --peer-device SECOND_UDID -k peer
```

The script always requires two devices and reports an error if it cannot select
both; create a second simulator in Xcode if needed. It boots and installs on both
and shuts down only devices it booted. When invoking pytest directly without a
second device, `test_peer_sync.py` scenarios skip; local tests use disabled transport. `test_relay.py` exercises the relay protocol
without any simulator. Each multi-app scenario owns a fresh relay, two application
namespaces, separate HTTP ports and per-app logs. Run serially.

See [the socket transport contract](../docs/test-socket-transport.md) for manual
invocation, framing, lifecycle semantics and Android integration requirements, and
[the HTTP API contract](../docs/test-http-api.md) for peer controls and observable
sync state. Interaction endpoints and broader cross-user visibility scenarios are
still future work.

## Deletion business scenarios

`test_deletions.py` groups assertions by user scenario: deleting a post includes
its comments, likes, image file, tombstone, timestamp/signature, and preservation
of unrelated content. Comment deletion likewise checks that the surrounding post
and interactions remain intact. It also covers ownership rejection, ordinary
socket sync, repeated sync, offline/stale content, deletion arriving first,
tampered tombstones before and after content, and upgrade from schema version 5.

Single-app deletion and migration cases use the normal launcher. Two-app cases
use `peer_apps` and `PeerRelay`, with real independent app databases/identities.
The relay controls discovery and disconnection and forwards unchanged production
packets. Controlled replay/tampering cases use the documented Debug bundle
endpoints to exercise production validation deterministically; they do not claim
to test transport framing for injected bundles. There are no in-process virtual
peers and no UI tests.

```sh
./scripts/test.sh --device FIRST_UDID --peer-device SECOND_UDID -k deletions
```

The onward-propagation case needs a third **already booted** simulator with the
same Debug build installed. Run pytest directly with all three identifiers:

```sh
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests/test_deletions.py \
  --ios-device FIRST_UDID --ios-peer-device SECOND_UDID --ios-third-device THIRD_UDID
```

Without the second or third device, the corresponding cases explicitly skip.
The shell wrapper only prepares two devices; it does not install/boot the third.
The migration fixture generates an isolated pre-upgrade deletion schema with
signed records, then lets normal startup migrate it. It verifies legacy signature
preservation and stale-content rejection as well as new post/comment deletions;
it does not test binary upgrades or restoration across simulator app installs.
