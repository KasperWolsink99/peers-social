# Test HTTP API (version 1)

The adapter calls the same `PeersApplication` instance as the UI. It is compiled
only in Debug and starts only when `PEERS_TEST_MODE=1` is present in the app's
process environment. Normal launches do not create an HTTP listener.

## Start an instance

In Xcode, edit the Peers scheme's **Run > Arguments > Environment Variables**:

```text
PEERS_TEST_MODE       1
PEERS_TEST_HTTP_PORT  8765
```

Use a Debug configuration and launch the app in an iOS simulator or as a Mac
Catalyst app. The port defaults to 8765; valid explicit values are 1 through 65535.
Use a different port for each concurrent instance. Keep the app running in the
foreground; this is not an iOS background server.

The listener binds only to IPv4 loopback (`127.0.0.1`). The Mac test runner can
connect to a simulator or local Catalyst instance at `http://127.0.0.1:8765`.
A physical device's loopback interface is not directly accessible from your Mac.
The adapter uses Apple's Network framework without an additional package dependency;
[`requiredLocalEndpoint`](https://developer.apple.com/documentation/network/nwparameters/requiredlocalendpoint)
sets the listener's local address and port.

Wait for `GET /health` to return HTTP 200 with `ready: true`. A profile is not
required for readiness. The Xcode console logs the listening URL and `runID`.
Invalid startup configuration or a listener failure terminates the test launch
rather than switching to production storage. A port already in use is a startup
failure; a runner should compare the health `runID` with the launched instance's
console log when reusing a port.

## Isolation and scope

Every launch creates a fresh UUID-named directory under the app's temporary
`PeersHTTPTests` directory. The database, post images, profile photos and signing
key all live there. Sync metadata is in memory. Production data, Keychain entries
and UserDefaults are not used. The directory is left for temporary-file cleanup;
relaunching creates a new namespace and does not restore the previous test run.
There is no reset endpoint or caller-supplied storage path in this version.

Nearby is replaced with a disabled transport by default. Supplying the complete
[socket relay configuration](test-socket-transport.md) enables multi-instance
peer synchronization through the real sync engine. The runner controls proximity;
HTTP exposes the application's existing discovery state, connection approval and
explicit sync actions. Deletions and interactions are documented below. Controlled
time and persistence across app relaunches are not exposed over HTTP yet. The ordinary UI remains usable against the isolated
test instance.

## Contract

Requests and responses use JSON, with `Content-Type: application/json` on POSTs.
Binary image fields are base64 strings. Dates are JSON integers containing Unix
epoch milliseconds, rounded to the nearest millisecond. Identifiers are strings;
treat them as opaque. Optional fields
are omitted from responses when absent. No private signing keys are returned.
Ordinary DTOs are independent of Swift's internal sync encoding; the diagnostic
sync endpoints below intentionally expose signed bundle fields.

| Method | Path | Result |
| --- | --- | --- |
| GET | `/health` | Readiness, API version, run ID, profile state and transport mode |
| GET | `/profile` | Current profile, or 409 when not created |
| POST | `/profile` | Create the local profile; 201 on success, 409 if one already exists |
| POST | `/profile/visibility` | Set the default for future posts with `{"postVisibility":1}` or `{"postVisibility":2}` and return the updated profile (200) |
| POST | `/posts` | Create a signed post using the current identity; 201 on success |
| GET | `/feed` | Return the currently loaded visible posts with image bytes |
| POST | `/test/activity` | Read grouped activity or record a tab visit |
| POST | `/test/feed` | Read or extend the native feed window, or change the device sort |
| POST | `/test/posts` | Create a signed post at a specified local clock time for deterministic scenarios |
| GET | `/peers` | Discovered peers, incoming approval, last successful sync dates and error |
| POST | `/peers/connect` | Request a connection or sync with an existing connected peer; 202 |
| POST | `/peers/respond` | Accept/reject the matching incoming connection request; 202 |
| POST | `/sync` | Request immediate sync with authenticated connected peers; 202 |

POST `/profile` accepts:

```json
{"username":"alice","name":"Alice","bio":"Hello","postVisibility":1}
```

The application trims leading and trailing Unicode White_Space before counting
Unicode scalar values. It preserves interior whitespace and combining marks.
Invalid text returns HTTP 400 without saving the operation.

| Field | Allowed scalar count | Error code |
| --- | --- | --- |
| Profile `username` | 1–30 | `invalid_profile` |
| Profile `name` | 1–50 | `invalid_profile` |
| Profile `bio` | 0–150 | `invalid_profile` |
| Post `description` | 0–1,000 | `invalid_description` |
| Comment `body` | 1–500 | `invalid_comment` |

`username` and `name` are required strings. `bio` defaults to an empty string.
`postVisibility` defaults to 1: 1 means friends and 2 means friends of friends.
Other values are rejected. Optional `imageBase64` supplies profile image bytes
and requires `imageCrop`: `{"left":0.0,"top":0.0,"width":1.0,"height":1.0}`,
normalized in the oriented source image, matching the 1:1 frame and staying in
bounds. Missing or invalid crops return HTTP 400 (`invalid_image`).

The response is `{"profile":{...}}`. Profile fields are `id`, `username`, `name`,
`bio` and numeric `postVisibility`. Application trimming and signing are performed
by `PeersApplication`.

POST `/posts` requires `description`, `imagesBase64`, an ordered array of one to
five base64-encoded pictures, and `imageCrops`, an equally ordered array of crop
rect objects `{"left":...,"top":...,"width":...,"height":...}` normalized in each
oriented source image with the 4:5 frame aspect ratio. Missing or invalid crops
return HTTP 400 (`invalid_image`). Empty lists and lists exceeding five pictures
return HTTP 400 (`invalid_json`). The app takes both the author and
`postVisibility` from the current profile. There is no request override.
Later changes to the default leave existing posts unchanged. The response is `{"post":{...}}`.
GET `/feed` returns `{"posts":[...]}`. Each post contains `id`, `posterId`,
`description`, numeric `postVisibility`, `createdAt`, and an ordered `images` array. Each picture contains
a base64-encoded SHA-256 `hash` and, when available, verified `imageBase64` bytes.
Version 4 post signatures include the hop limit as a big-endian UInt64 between
the description and the image count. Signed records contain the ordered list of `{"hash":"..."}` references.
Sync inventories advertise available hashes and bundles pair each `hash` with its `data`.
These operations require a profile; otherwise they return 409 `profile_required`.
The feed initially contains up to ten visible posts. Its default order is recently
received. The device remembers a switch to recently created. Both orders use
descending time, then descending canonical UUID. Own posts use creation time for
both keys. A peer post gets a local receipt time only on its first successful save.
Receipt time stays outside signatures, inventories and synchronization records.

POST `/test/activity` accepts `{"action":"snapshot"}`, `visit` (mark current activity seen)
or `feed` (close the current batch of new posts). Returns `unseen` and newest-first
`items`, each with `kind` (post, comment or like) and `count`.

POST `/test/feed` accepts `{"action":"snapshot"}` to inspect the loaded window.
The response contains `sort`, `hasNewPosts`, `canRetry`, `timeline` and `posts`.
The physical `posts` window includes `batchId` (empty for unbatched posts), `id`,
`createdAt` and `receivedAt` (Unix milliseconds), plus the visible `likeCount`
and `commentCount`. The adapter checks that cursor rows match the published
post IDs in order. No photo bytes are read.

`timeline` lists the rendered cards in order. Each has an `id`, a displayed
`batchId` (empty on standalone cards), a visible group `count` and the number
of preview `thumbnails`. Received groups initially show up to three posts.
Created order always shows standalone cards.

| Action | Behavior |
| --- | --- |
| `more` | Append up to ten visible posts after the current cursor. |
| `moreGroups` | Append the next page, skipping the rest of the final received batch as in the native feed. |
| `expand`, `collapse` | Supply `batchId` to show ten additional cards or return to the three-card preview. |
| `received`, `created` | Select an order. Switching loads the first ten and clears the notification. |
| `reading` | Simulate scrolling away from the top. New posts that would shift the loaded cards set `hasNewPosts`. Older posts are available through normal pagination. |
| `showNew` | Simulate tapping “New posts ↑” to load the first ten and clear the notification. |
| `top` | Simulate scrolling back to the top. Refresh the first ten if new posts are waiting. |
| `failNextRead` | Fail the next per-post comment read once. The marker is scoped to the isolated Debug instance and survives a restart. |
| `retry` | Repeat the failed feed operation using the latest committed cursor, or refresh from storage after a startup or reconciliation failure. |
| `dismiss` | Clear the pending retry and its message without changing the visible feed. |

A failed page or sort request returns HTTP 500 (`application_error`). Use
`snapshot` to inspect the unchanged feed before retrying. The visible posts,
their interactions, the cursor, and the selected order advance together after
a successful read. A startup feed error leaves the profile ready for retry.
`canRetry` reflects the same failure state as the native retry control. A successful
background refresh preserves a pending page or sort retry. A saved post returns
HTTP 201 even if the subsequent feed read fails. Retrying refreshes the feed
without creating another post.

Deletions and access revocations take effect immediately, even while reading.
The notification carries no count. Once a reader returns to the top, new arrivals
at the head appear automatically.

POST `/test/posts` uses the same payload and production signing path as `/posts`
with an additional required integer `createdAt` in Unix milliseconds. This lets
tests exercise equal timestamps and delayed deliveries without sleeps.

A healthy new instance responds to GET `/health` with:

```json
{"apiVersion":1,"peerTransport":"disabled","profileState":"needsProfile","ready":true,"runID":"<run UUID>"}
```

`profileState` is `loading`, `needsProfile`, `ready` or `failed`. Loading and failed
instances respond with 503 and `ready: false`; an available profile error is
included as an `error` string. Health is informational; other error responses use
this envelope:

```json
{"error":{"code":"profile_required","message":"Create a profile first."}}
```

Socket-mode health returns `peerTransport: "socket"`. HTTP readiness does not mean
the relay is registered: the peer transport starts after profile creation.

All `/peers` and `/sync` operations require a profile. GET `/peers` returns:

```json
{"peers":[{"endpointId":"bob","profileId":"<opaque ID>","username":"bob","status":"connected","lastSyncAt":1780000000000}]}
```

Peer statuses are `available`, `requesting`, `authenticating`, `syncing`, `connected`
or `failed`. A failed peer includes `error`. `lastSyncAt` is Unix milliseconds and
is omitted until the first successful sync. Optional top-level `incomingRequest`
contains `endpointId`, `profileId`, `username`; optional `error` is the sync engine's
error message. With no discovered peers, `peers` is an empty array.

POST `/peers/connect` takes `{"endpointId":"bob"}`; a missing peer returns 404
`peer_not_found`, an in-progress attempt returns 409 `peer_busy`. POST
`/peers/respond` takes `{"endpointId":"alice","accept":true}`; a mismatched or
absent request returns 409 `request_not_found`. POST `/sync` takes `{}`. These
actions return `202 {"accepted":true}`, meaning the application action was invoked,
not that connection or synchronization completed. Poll `/peers` and `/feed` with a
deadline. No connected peers makes `/sync` a no-op, as in the production API.

Errors include 400 for malformed HTTP/JSON/base64 or an invalid visibility value,
404 for an unknown path, 405 for an unsupported method (`Allow` is supplied),
409 for application prerequisites, 411 for a POST without Content-Length,
413 for an oversized body, 415 for a non-JSON POST, 417 for an Expect header,
431 for oversized headers, and 500/503 for application or startup state failures.
Storage operations retain the production API's failure semantics: a failed write
may have partially persisted data. Mutations are not idempotent; do not blindly
retry a timed-out POST.

## Example workflow

After launching the app in test mode, run these commands from your Mac:

```sh
curl --fail-with-body http://127.0.0.1:8765/health

curl --fail-with-body http://127.0.0.1:8765/profile \
  -H 'Content-Type: application/json' \
  --data-binary '{"username":"alice","name":"Alice","bio":"HTTP test","postVisibility":1}'

# A small PNG encoded as base64.
curl --fail-with-body http://127.0.0.1:8765/posts \
  -H 'Content-Type: application/json' \
  --data-binary '{"description":"First test post","imagesBase64":["iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="],"imageCrops":[{"left":0,"top":0,"width":0.8,"height":1}]}'

curl --fail-with-body http://127.0.0.1:8765/feed
```

The created post should appear in the feed with the same ID returned by the POST.
This exercises application signing, storage and feed selection without the UI.

## HTTP subset and implementation

The server accepts HTTP/1.0 and HTTP/1.1 (Host is required for HTTP/1.1), one request
per connection, and closes the connection after the response. POSTs require a
Content-Length; transfer encodings, `Expect: 100-continue`, query strings, and
persistent/pipelined requests are not supported. Clients should send a new
request after consuming each response. `curl --data-binary` supplies the length;
use `-H 'Expect:'` if your client adds an Expect header for a large body.

Headers are limited to 16 KiB and JSON request bodies to 24 MiB, including base64
expansion. The server accepts at most 16 simultaneous connections and closes each
connection after 15 seconds if it has not finished. Extra connections are closed.

Source files are under `ios/Peers/App/Development/HTTP/`:

- `TestModeComposition.swift`: isolated application dependencies and configuration.
- `TestHTTPServer.swift`: loopback listener, connection lifetime and main-actor dispatch.
- `TestHTTPProtocol.swift`: incremental request framing and JSON response encoding.
- `TestHTTPRouter.swift`: endpoint mapping and DTOs for a future Android adapter to match.

All application calls execute on the main actor. No HTTP operation bypasses the
production application API to insert records directly into repositories.

## Deletion scenarios and controlled sync delivery

The Debug adapter also exposes these shared-suite operations. They require a
profile and use the production application actions and repositories:

| Method | Path | Request / result |
| --- | --- | --- |
| POST | `/posts/delete` | `{"id":"post UUID"}`; 200 `{"deleted":true}` |
| POST | `/comments` | `{"postId":"post UUID","body":"text"}`; 201 `{"comment":...}` |
| POST | `/comments/delete` | `{"id":"comment UUID"}`; 200 `{"deleted":true}` |
| POST | `/likes/toggle` | `{"id":"post UUID"}` with optional `commentId` for a comment on that post; 200 `{"liked":true/false}` |
| GET | `/test/storage` | Persisted `posts`, `comments`, `likes`, `deletions`, and `validDeletionSignatures` |
| POST | `/test/images` | `{"hash":"base64 SHA-256"}`; whether its file exists on disk |
| GET | `/test/sync/inventory` | Production sync inventory |
| POST | `/test/sync/export` | `{"recipientId":"profile ID","inventory":null}`; diagnostic bundle; optionally supply a recipient inventory |
| POST | `/test/sync/import` | Diagnostic bundle; 200 `{"applied":true}` after production validation/application |

Deletion of missing content returns 404 `not_found`; deletion by someone other
than its author returns 409 `not_author`. Empty comments return 400
`invalid_comment`. The HTTP adapter invokes the confirmed action directly.

Ordinary peer scenarios use `/peers`, `/sync`, and the socket relay. Bundle
export/import is only for deterministic stale-content, ordering and tampering
scenarios: it bypasses transport/authentication framing, but not entity signature
validation, tombstone reconciliation, storage, or application refresh. A successful
import response means the bundle was processed, not that every entity was accepted.
Tests assert resulting storage. These diagnostic bundles expose signed entity
fields, never private keys. Their JSON dates use Unix milliseconds; UUID-keyed
maps retain Swift Codable's representation. The relay remains opaque and does not
parse or rewrite production messages.
