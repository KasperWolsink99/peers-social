# Nearby transport and shared emulator tests

Investigated on 2026-09-28 by inspecting the repository and official documentation.
No builds, tests, or runtime connectivity experiments were performed.

## Conclusion

Do not make the shared Python application/synchronization suite depend on Nearby.
Apple's published engineering guidance says Simulator does not support Bluetooth
devices; our iOS implementation also explicitly refuses to start Nearby. Modern
Android emulators have relevant radio/network emulation, but the documentation
reviewed does not establish end-to-end Nearby Connections SDK compatibility or
reliability for our configuration. Android support should be validated separately
when an Android implementation exists.

## What the repository does today

- Production `AppComposition` injects Google's `NearbyTransport` into `SyncEngine`.
  It uses Nearby Connections with the `.cluster` strategy.
- `ios/Peers/Application/Sync/Transport/NearbyTransport.swift` has a
  `targetEnvironment(simulator)` guard that immediately reports
  `physicalDeviceRequired`. No advertising or discovery starts on the simulator.
- `ios/Peers/App/Development/HTTP/TestModeComposition.swift` instead injects
  `DisabledTestTransport`. Existing profile/post/feed HTTP tests therefore do not
  depend on Nearby, but also do not exercise communication between peers.
- `ios/Peers/Application/Sync/PeerTransport.swift` already provides the abstraction
  needed to introduce another transport without replacing the sync engine.

## Platform evidence

An [Apple Developer Tools Engineer states](https://developer.apple.com/forums/thread/14983):
“Simulator does not support the use of Bluetooth devices.” The engineer directs
developers to real hardware for BLE development. This is an Apple staff answer
from August 2015, not a new 2026 compatibility statement; no newer Apple statement
reversing it was found during this review. This establishes the published Apple
position independently of our simulator guard.

Apple's [TN2295](https://developer.apple.com/library/archive/technotes/tn2295/_index.html)
describes a historical iOS 5 simulator setup using a USB Bluetooth adapter, but
Apple explicitly marks it retired. It is not evidence of current support.

Google's [Swift setup guide](https://developers.google.com/nearby/connections/swift/get-started)
requires Bluetooth and local-network access for Nearby discovery, connection and
transfer. It does not promise simulator support. Combined with Apple's guidance,
the normal Bluetooth-dependent Nearby path is unsuitable as the shared simulator
test foundation. This is an inference about Nearby from its dependencies, not an
Apple statement about Google's SDK. It does not prove that every possible
LAN-only Nearby configuration is impossible; such a configuration has not been
verified here. Ordinary simulator IP networking remains a separate option for
the proposed test transport.

For Android, the old blanket statement that emulators cannot emulate Bluetooth
is outdated. Google's current [emulator networking documentation](https://developer.android.com/studio/run/emulator-networking)
lists Classic/BLE support for API 31+ and Wi-Fi peer-to-peer support with Emulator
36.5-era releases. The [April 2026 announcement](https://android-developers.googleblog.com/2026/04/Test-Multi-Device-Interactions-with-the-Android-Emulator.html)
describes Wi-Fi Direct and network service discovery between AVDs on the same host.
These are underlying capabilities, not an explicit guarantee for the full Nearby
SDK, its selected connection strategy, or Android-to-iOS-simulator communication.

## Recommended next feature

The proposed transport is now implemented in this branch; see
[the socket transport contract](test-socket-transport.md) for its behavior and
remaining platform work. The original recommendation follows.

Implement a development-only network transport conforming to `PeerTransport` on
each platform. A host relay over TCP or WebSocket would let the Python runner
control which app instances can discover/connect to one another and inject
disconnects. Relay opaque sync payloads through the real sync engine; keep
signing, reconciliation, validation and persistence in application code.

Keep the existing HTTP adapter as the test control surface, adding peer controls
and observable sync state as needed. Define a common transport framing/event
contract for Swift and Android as well as the shared HTTP contract. The runner
will need multiple isolated app instances and platform-specific network setup.

Use a separate physical-device integration suite for real Nearby discovery,
connection approval, payload delivery, reconnects and iOS/Android interoperability.
The alternative transport will validate application sync behavior but will not
validate radio behavior or the Nearby SDK adapter.

Before adding Android Nearby emulator coverage, explicitly validate two AVDs
with pinned emulator/system-image/Google Play services versions, required
permissions, the production service ID and cluster strategy, bidirectional
payloads and reconnects. This remains follow-up work, not a verified capability.
