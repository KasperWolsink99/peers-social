# Peers

A minimal SwiftUI iOS app configured for [Google Nearby Connections for Swift](https://developers.google.com/nearby/connections/swift/get-started).

## Run

1. Open `Peers.xcodeproj` in Xcode.
2. Select the `Peers` target and choose your development team under Signing & Capabilities.
3. Run on a physical iPhone or iPad. Nearby communication cannot be fully tested in the simulator.

Xcode resolves `https://github.com/google/nearby.git` from its `main` branch. The bundle identifier is `nl.kasperwolsink.peers`. The initial Nearby service ID remains `com.example.peers`; these identifiers do not need to match.

## Changing the service ID

Nearby peers must use the same service ID. If you replace `com.example.peers`, regenerate the Bonjour service type by taking the first 12 hexadecimal characters of the SHA-256 hash, uppercasing them, and formatting the result as `_<HASH>._tcp`. Then update `NSBonjourServices` in `Peers/Info.plist`.
