# Agent Instructions

- Do not run builds or tests unless the user explicitly asks you to do so.
- Pull request descriptions do not need to mention that builds or tests were not run under this instruction. Do not claim they passed unless they were run successfully.
- Agents may commit changes directly to the master branch in this repository.
- Use the commit message format `scope: <commit message>`, where the scope names the feature touched, for example `UI: Add button` or `Data sync: Send only missing records`.
- Whenever you commit changes, also push the commit to the remote. If pushing fails, clearly report that the commit remains local.

- This app is in development and has not been deployed anywhere. Breaking changes are allowed. Do not add or preserve database migrations, legacy-data compatibility, or migration tests; target only the current schema and data formats.
