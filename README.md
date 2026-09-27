# Peers

A minimal SwiftUI iOS app configured for [Google Nearby Connections for Swift](https://developers.google.com/nearby/connections/swift/get-started).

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
