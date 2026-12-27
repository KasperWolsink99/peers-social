# SQLite upgrades

Both apps migrate the existing file before exposing repositories. Android opens
`peers.sqlite` in SQLiteRepositories and iOS opens `peers.sqlite3` in DatabaseManager.
Each uses its own SQL and column names. The SQLite header's `user_version` tracks
the last completed step independently of app releases and signed record formats.

## Baseline

The schema creation code in tags `v0.0.1`, `v0.1.1`, `v0.2.0` and `v0.2.1`
matches commit `e55f346` on each platform. These paths created tables and indexes
on open without setting a version. We assume installed builds used those paths.
The tags do not establish which binaries ran on individual phones.

* V1 creates the platform's tables and supporting indexes. For version zero with
  existing application tables, it first compares their stored CREATE TABLE SQL
  with an in-memory V1 database. SQLite internal tables and Android's locale
  metadata are excluded. Android normalizes indentation from the original two
  source files. A partial or different set of table definitions fails closed.
  Even equivalent SQL from another generator may require explicit support.
* V2 ensures the two chronological feed indexes exist.
* V3 ensures the two per-author indexes exist.
* V4 adds device-local activity receipts and viewing state. SQLite triggers capture
  new remote posts and other users’ comments and likes on local posts atomically.
  Android replaces like rows and iOS also updates them in place. Unlike removes
  the receipt. Post and comment deletions cascade. Existing content is not backfilled.
  Receipt IDs order the timeline and separate post groups across feed visits.
* V5 adds device-local sync batches and post membership. Existing posts stay
  standalone. For new members the indexed receipt column stores the batch
  start, and the membership row stores the individual receipt time. Deleting
  a post cascades to its membership. An unfinished batch can resume with
  the same authenticated peer within 30 minutes of its last progress.
* V6 adds comment likes keyed by comment and profile. Deleting a comment
  or its parent post removes its likes. Existing post likes stay unchanged.

The tagged layout already includes both sets of indexes. These steps use
`IF NOT EXISTS` so adopting that layout leaves rows and existing indexes in place.
Fresh installs run the same chain. V1 and V2 are intermediate steps, not claims
about previous releases. No migration accesses keys, photos or image files.

## Native unit tests

Both suites open temporary files through the production storage entry points.
The test-only `peers-v0.2.1.sql` files capture the Android DDL and the SQL
corresponding to the tagged SQLite.swift declarations. Keep these fixtures
independent of the current schema. Their rows contain synthetic keys, hashes
and signatures for checking byte preservation. The shared application tests
cover real signing and image access across restarts.

## Adding a version

1. Append a function to the ordered list in Android's `DatabaseMigrations.kt`
   and iOS's `DatabaseManager.swift`. The first entry is V1. Keep positions
   aligned with a no-op on an unaffected platform. Never edit, remove or
   reorder released entries or their dependencies. If live iOS mappings change,
   replace the DatabaseSchema alias with separate mappings and keep BaselineSchema
   frozen. Check SQLite.swift upgrades against the tagged DDL.
2. Use the supplied connection and fixed SQL. Propagate errors. The runner
   locks before reading the version and commits all pending steps and version
   changes together. Avoid nested transactions, changes to foreign key mode,
   external side effects and manual version writes. Preserve signed bytes,
   foreign keys, file references and the current profile.
3. Extend DatabaseMigrationsTest (Robolectric) and DatabaseMigrationsTests
   (XCTest) and update their expected versions. Preserve a fixture
   for the previous layout before changing it. Cover fresh creation, skipped
   releases, a failed upgrade followed by retry, repeat opens and newer files.
   Verify both native suites and a representative copy from
   a released installation before rollout.

An error rolls back the pending chain. Reopen after correcting the cause.
A negative or newer version requires a compatible build. For an unfamiliar
unversioned file, investigate its origin and add a reviewed adoption path.
Never clear data, lower a phone's version, or delete its signing key to recover.
