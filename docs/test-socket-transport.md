# Socket transport for shared application tests

The Debug-only `SocketTestTransport` implements `PeerTransport` through a TCP relay
owned by the Python runner. Production continues to inject `NearbyTransport`.
The sync engine, signing, packet encoding, reconciliation and storage are shared.
HTTP remains the application control/observation interface; TCP carries peer events
and unchanged sync payloads. There is no Internet service involved.

## Launch and lifecycle

A test-mode app selects socket transport only when **all** these variables are set:

| Variable | Meaning |
| --- | --- |
| `PEERS_TEST_MODE` | `1`, required to enter isolated Debug test mode |
| `PEERS_TEST_RELAY_HOST` | `127.0.0.1` for iOS Simulator |
| `PEERS_TEST_RELAY_PORT` | Relay TCP port, 1–65535 |
| `PEERS_TEST_RELAY_TOKEN` | Per-relay random credential supplied by the runner |
| `PEERS_TEST_ENDPOINT` | Unique opaque endpoint ID within this relay |

Partial relay configuration fails startup. With no relay configuration the
existing disabled transport remains available. HTTP health reports `socket` or
`disabled`; it describes application readiness, not relay registration. Transport
starts when the application has a profile. The runner separately waits for relay
registration before changing proximity.

`PeerRelay` binds IPv4 loopback on an OS-allocated port, uses only Python's standard
library and runs in a dedicated thread/event loop. The test uses
`relay.set_nearby("alice", "bob", True/False)`; proximity is initially absent.
This API is runner-only and is not exposed to apps on the wire. Relay shutdown
closes all app connections. Fixtures stop apps and the relay even after failures.
The launcher replaces inherited relay environment settings for each launch.

The Android launcher routes the loopback relay through an owned `adb reverse`
rule on each device and forwards each HTTP listener to a distinct host port.
Relay settings and timing overrides use string activity intent extras in explicit
Debug test mode; the HTTP port uses an integer extra and test mode a boolean.
Two-/three-device Android fixtures require distinct explicit adb serials.
Optional `--peer-platform`/`--third-platform` overrides allow mixed Android/iOS
scenarios with the corresponding explicit device options and installed Debug apps.
The framing and event contract below are platform independent; actual sync bytes
must also match the production sync protocol across platforms.

## PeerTransport semantics

- Delegate callbacks and completions execute on the main queue in Swift.
- Discovery includes the advertising app's unchanged context bytes. Connection
  requests carry the initiator's supplied context bytes.
- Discovery does not connect peers. The app invokes `requestConnection`, the
  recipient's delegate accepts/rejects, and both delegates must approve
  verification before either receives `connected`.
- `send` preserves packet boundaries and order per connection. Completion reports
  submission to the relay, not acknowledgement by the receiving app. Application
  sync acknowledgements remain the sync engine's responsibility.
- Declines produce `rejected`; disconnects produce `disconnected`. Leaving
  proximity produces `lost` followed by `disconnected` for any active/pending
  connection. Closing a socket has the same effect on other peers.
- `disconnect` preserves discovery. `stop` closes discovery and all connections,
  completes outstanding submissions with an error, and invalidates old callbacks.
- Relay failure reports an error and tears down local peers. There is no hidden
  reconnect or retry; restarting the transport registers a new session.
- Each connection attempt has a new link ID. Delayed replies and payloads from old
  links cannot act on a later connection. Simultaneous requests for the same pair
  are resolved by accepting the first and failing the second submission.

This is equivalence at the application-facing contract, not simulation of radio
range, timing, bandwidth, encryption, OS permissions or every SDK failure mode.
Nearby encrypts its physical transport; this authenticated loopback test protocol
is plain TCP. Real-device integration tests remain necessary for the Nearby SDK.
The test transport must never interpret or synthesize production sync messages.

## Wire protocol, version 1

Every frame is a four-byte unsigned big-endian byte length followed by UTF-8 JSON.
Length excludes the prefix and must be 1–1,048,576 bytes. JSON frames may span TCP
reads; multiple frames may arrive together. Binary fields (`context`, `data`) use
standard base64. Other identifiers are strings; `accepted` is a JSON boolean.
Omit unused fields. Unknown commands/events or malformed frames close the session.

An app first sends:

```json
{"type":"register","version":1,"endpoint":"alice","context":"AAE=","token":"<runner credential>"}
```

The relay replies `{"type":"registered","version":1}`. Duplicate endpoint IDs,
wrong versions or wrong tokens are rejected. Endpoint IDs identify relay clients,
not signed application identities. Endpoint IDs, request IDs and tokens are
nonempty strings limited to 256 characters. A restarted endpoint may register
again after its old connection has closed; it never takes over a live client.

| App command | Required fields besides `type` | Effect |
| --- | --- | --- |
| `request` | `id`, `endpoint`, `context` | Request a discovered peer |
| `accept` | `endpoint`, `link`, `accepted` | Recipient's connection approval |
| `verify` | `endpoint`, `link`, `accepted` | Either peer's verification decision |
| `payload` | `id`, `endpoint`, `link`, `data` | Submit unchanged packet bytes |
| `disconnect` | `endpoint`, `link` | End a pending/active connection |

`endpoint` in commands names the other app. The relay uses the registered socket
as sender identity; a client cannot impersonate another sender through a field.

| Relay event | Fields besides `type` | Meaning |
| --- | --- | --- |
| `registered` | `version` | Registration complete |
| `found` | `endpoint`, `context` | Peer discovered |
| `lost` | `endpoint` | Peer no longer discoverable |
| `ack` | `id`, optional `message` | Command submitted; `message` means error |
| `connecting` | `endpoint`, `link` | Initiator's attempt started |
| `incoming` | `endpoint`, `link`, `context` | Recipient must accept/reject |
| `verify` | `endpoint`, `link` | Ask delegate for verification decision |
| `connected` | `endpoint`, `link` | Both sides approved |
| `rejected` | `endpoint`, `link` | Approval or verification declined |
| `disconnected` | `endpoint`, `link` | Connection ended |
| `payload` | `endpoint`, `link`, `data` | Unchanged packet from the other app |
| `error` | `message` | Fatal protocol/session error |

Only `request` and `payload` have submission IDs and receive `ack`. Acceptance,
verification and disconnect are asynchronous decisions/actions. Unknown/stale link
IDs are ignored for decisions and disconnect; stale payload submissions fail.
No payload can pass until both verification decisions are positive. Registration
is acknowledged before discovery; `connected` is emitted to both clients before
any payload can be forwarded.

Limits: 32 relay sockets; 8 MiB buffered output per socket; Swift allows 512
outstanding submissions. Exceeding a limit fails rather than silently dropping
packets. Registration and Swift submissions time out after 10 seconds. A frame
header, once started, and its body each must finish within 10 seconds on the relay.
Idle registered peers remain connected and
pending user approval has no artificial timeout.

## Shared scenarios

```sh
./scripts/test-ios.sh --device FIRST_UDID --peer-device SECOND_UDID -k peer
```

By default, `./scripts/test-ios.sh` automatically selects two distinct simulators and
runs the whole suite. The options above override device selection and filter to
peer tests. The script builds once, boots/installs on both selected simulators, and
shuts down only simulators it booted. Both must support the app's deployment target.
If fewer than two simulators are available, the script fails with setup guidance.
For two already-booted simulators with the current Debug app installed:

```sh
tests/.venv/bin/python -m pytest -c tests/pyproject.toml tests/test_peer_sync.py \
  --ios-device FIRST_UDID --ios-peer-device SECOND_UDID
```

Scenarios cover bilateral post/image sync, retention of signed post limits after
profile default changes, rejection, departure during approval,
and disconnect/reconnect with posts created while apart. Tests poll observable
application state with deadlines and do not retry HTTP mutations. Production sync uses a resettable 5-second debounce, a 30-second maximum wait,
and a 15-minute fallback measured from the last completed exchange. Existing
connections catch up immediately on discovery. Manual requests bypass the debounce.

`test_sync_scheduling.py` overrides real scheduler timings per launch using the
indirect `sync_timing` fixture (`debounce`, `maximum_wait`, `fallback`, `inactivity`, in seconds).
These map to `PEERS_TEST_SYNC_DEBOUNCE`, `PEERS_TEST_SYNC_MAXIMUM_WAIT`,
`PEERS_TEST_SYNC_FALLBACK`, and `PEERS_TEST_SYNC_INACTIVITY`. Overrides must be finite and positive and are read only
in explicit Debug test mode. No override changes the exchange protocol.

`GET /test/sync/events` returns the latest 1,000 events with monotonically increasing
`sequence`, `endpointId`, `kind` (`started` or `completed`), monotonic `timestamp`,
and `reason` for starts or `succeeded` for completions. Starts record actual outgoing
exchanges, not skipped/queued requests; simultaneous starts can be arbitrated into
one exchange by the protocol. Tests take a sequence cursor after setup to exclude
initial connection traffic.

`relay.hold_payloads("alice", "bob", True/False)` holds and releases opaque payloads
in order without disconnecting. Held buffers are bounded and discarded on disconnect.
`relay.step_payloads("alice", "bob")` forwards only the currently held packets and
returns their opaque payloads to the scenario. Responses remain queued, allowing
a scenario to disconnect at a specific point in a gallery transfer.

Relay protocol scenarios (`tests/test_relay.py`) require no simulator. They cover
framing, proximity, bilateral verification, unchanged ordered payloads, stale
approval, rejection, socket loss and registration credentials.
