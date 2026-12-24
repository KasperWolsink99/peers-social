# Agent Instructions

- Do not run builds or tests unless the user explicitly asks you to do so.
- Discuss the intended approach with the user and wait for agreement before implementing changes. Do not edit files first and ask afterward.
- Android Studio is not installed. Use command-line tools (the Gradle wrapper, Android SDK tools, and `adb`) for Android development, builds, installation, and launching. Do not suggest Android Studio workflows or require its installation.
- Pull request descriptions do not need to mention that builds or tests were not run under this instruction. Do not claim they passed unless they were run successfully.
- Every pull request description must list all tests added or modified by the PR. Use each test’s name or a short plain-language description, including distinct parameterized scenarios where relevant. Keep the implementation summary brief; make the test coverage visible to reviewers. Listing a test does not imply it was run.
- Agents may commit changes directly to the master branch in this repository.
- Use the commit message format `scope: <commit message>`, where the scope names the feature touched, for example `UI: Add button` or `Data sync: Send only missing records`.
- Whenever you commit changes, also push the commit to the remote. If pushing fails, clearly report that the commit remains local.

- This app is still a pre-1.0.0 release, is in development, and has not been deployed anywhere. Breaking changes are allowed in any part of the app, without backward-compatibility constraints. Do not add or preserve database migrations, legacy-data compatibility, or migration tests; target only the current schema and data formats.

## Shared Android and iOS test suite

- `tests/` contains a shared Python/pytest suite. Python is intentional: keeping the scenarios outside either app's implementation language lets the exact same tests and assertions exercise both Android and iOS. This provides a common behavioral contract, catches differences between the implementations, and protects future feature parity without maintaining two independently evolving suites.
- Application scenarios call real app operations through a Debug HTTP adapter and the platform-independent `AppClient` in `tests/support/client.py`. Platform-specific launch, restart, device forwarding and cleanup belong in `tests/support/launchers/`; fixtures in `tests/conftest.py` provide isolated app instances. Keep shared behavior assertions platform-independent rather than adding platform branches or weakening expectations to accommodate a discrepancy. When adding or changing shared behavior, extend the shared scenarios and implement the same contract on both platforms.
- Coverage includes profiles, posts/images, comments, likes, HTTP validation, persistence across process restarts, ownership and signed deletions, peer approval/synchronization, onward propagation across three devices, and sync scheduling. Multi-device scenarios use independent app instances and a controlled socket relay carrying production sync packets. These tests exercise application behavior and persistence; they do not verify UI parity or native radio transport.
- The same two-device scenarios can also run with one iOS app and one Android app to check interoperability. Keep these scenarios reusable across same-platform and mixed-platform fixtures.
- See `tests/README.md` for prerequisites, coverage and execution details, and `docs/test-http-api.md` and `docs/test-socket-transport.md` for adapter contracts. When explicitly asked to run tests, `./scripts/test.sh` runs both platform suites followed by interoperability; `--android`, `--ios` and `--interoperability` select individual suites. Run scenarios serially on each set of devices; parallel pytest workers are unsupported. The instruction above requiring an explicit request before running builds or tests still applies.
