# Agent Instructions

- Do not run builds or tests unless the user explicitly asks you to do so.
- When the user asks for a compile, compile both platforms in parallel without running tests and without producing packaged build artifacts: run Android `:app:compileDebugKotlin` (via `scripts/lib/android-env.sh` plus the Gradle wrapper) and an unsigned iOS Simulator `xcodebuild` build using `-scheme PeersSimulator` (`CODE_SIGNING_ALLOWED=NO`). Do not run the full `scripts/build.sh`, install apps, launch devices, or run test suites unless explicitly asked.
- Android Studio is not installed. Use command-line tools (the Gradle wrapper, Android SDK tools, and `adb`) for Android development, builds, installation, and launching. Do not suggest Android Studio workflows or require its installation.
- Pull request descriptions do not need to mention that builds or tests were not run under this instruction. Do not claim they passed unless they were run successfully.
- Every pull request description must list all tests added or modified by the PR. Use each test’s name or a short plain-language description, including distinct parameterized scenarios where relevant. Keep the implementation summary brief; make the test coverage visible to reviewers. Listing a test does not imply it was run.
- Agents may commit changes directly to the master branch in this repository.
- Use the commit message format `scope: <commit message>`, where the scope names the feature touched, for example `UI: Add button` or `Data sync: Send only missing records`.
- Whenever you commit changes, also push the commit to the remote. If pushing fails, clearly report that the commit remains local.

## Compatibility with deployed devices

Peers is deployed on real phones. Assume devices can update at different times.

- Keep sync messages backward compatible within each protocol version. If a breaking change is unavoidable, increment the protocol version on both platforms and document the impact on older peers.
- Preserve existing identities, data and files across upgrades on both platforms. Keep released database migrations immutable, append new versions in order, and add matching native upgrade and fresh-install unit tests on Android and iOS for schema or persisted format changes. Never reset storage on migration failure or downgrade. See docs/database-migrations.md.

## Choosing where to test

For each new feature or bug fix, identify what could break and use the cheapest test that would reliably catch it.

- Default to native unit tests for isolated rules, edge cases and platform-specific logic. Cover shared rules with matching cases on Android and iOS.
- Use shared Python scenarios when the risk depends on how components work together in a running app, persistence across restarts, peer sync, interoperability or an important user workflow behaving identically on both platforms.
- When both apply, keep the variations in unit tests and cover one representative workflow in Python. Extend a related scenario when it stays focused. Add a new scenario only for a distinct risk that existing coverage misses.

For example, test gallery size limits in native unit tests and verify in Python that a synced gallery retains its picture order on the receiving device.

## Shared Android and iOS test suite

- `tests/` contains a shared Python/pytest suite. Python is intentional: keeping the scenarios outside either app's implementation language lets the exact same tests and assertions exercise both Android and iOS. This provides a common behavioral contract, catches differences between the implementations, and protects future feature parity without maintaining two independently evolving suites.
- Application scenarios call real app operations through a Debug HTTP adapter and the platform-independent `AppClient` in `tests/support/client.py`. Platform-specific launch, restart, device forwarding and cleanup belong in `tests/support/launchers/`; fixtures in `tests/conftest.py` provide isolated app instances. Implement the same shared contract on both platforms. Keep shared assertions platform-independent and never weaken them to accommodate a discrepancy.
- Coverage includes profiles, posts/images, comments, likes, HTTP validation, persistence across process restarts, ownership and signed deletions, peer approval/synchronization, onward propagation across three devices, and sync scheduling. Multi-device scenarios use independent app instances and a controlled socket relay carrying production sync packets. These tests exercise application behavior and persistence; they do not verify UI parity or native radio transport.
- The same two-device scenarios can also run with one iOS app and one Android app to check interoperability. Keep these scenarios reusable across same-platform and mixed-platform fixtures.
- See `tests/README.md` for prerequisites, coverage and execution details, and `docs/test-http-api.md` and `docs/test-socket-transport.md` for adapter contracts. When explicitly asked to run tests, `./scripts/test.sh` runs both platform suites followed by interoperability; `--android`, `--ios` and `--interoperability` select individual suites. Run scenarios serially on each set of devices; parallel pytest workers are unsupported. The instruction above requiring an explicit request before running builds or tests still applies.
