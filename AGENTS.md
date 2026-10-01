# Agent Instructions

- Do not run builds or tests unless the user explicitly asks you to do so.
- Pull request descriptions do not need to mention that builds or tests were not run under this instruction. Do not claim they passed unless they were run successfully.
- Every pull request description must list all tests added or modified by the PR. Use each test’s name or a short plain-language description, including distinct parameterized scenarios where relevant. Keep the implementation summary brief; make the test coverage visible to reviewers. Listing a test does not imply it was run.
- Agents may commit changes directly to the master branch in this repository.
- Use the commit message format `scope: <commit message>`, where the scope names the feature touched, for example `UI: Add button` or `Data sync: Send only missing records`.
- Whenever you commit changes, also push the commit to the remote. If pushing fails, clearly report that the commit remains local.

- This app is still a pre-1.0.0 release, is in development, and has not been deployed anywhere. Breaking changes are allowed in any part of the app, without backward-compatibility constraints. Do not add or preserve database migrations, legacy-data compatibility, or migration tests; target only the current schema and data formats.
