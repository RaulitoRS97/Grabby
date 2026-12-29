# 0023 — The library lives in its own store file

Status: Accepted (2026-12-28)

## Context

`ModelContainer(for:)` without a configuration stores in `~/Library/Application Support/default.store`.
For a sandboxed app that path is private. Grabby is not sandboxed (ADR-0003), so the file is **shared with
every other non-sandboxed SwiftData program**. Whoever opens it migrates it to their own schema, and the
migration **drops the tables of the others**. On the developer's Mac the file's history showed three
programs taking turns (Grabby, NotchNook and Apple's `icloudmailagent`), and Grabby's table was empty.
Reproduced with two small programs: each one wiped the other's rows, with no error on either side.

## Decision

- The library is `~/Library/Application Support/Grabby/Grabby.store`, opened by `LibraryStore`.
- The first time, a history that still survives in the shared file is brought over by **copying** the file
  (plus its `-wal`) and counting Grabby's rows with SQLite **in the copy**. With no rows, nothing is imported.
- The shared file is **never opened in place and never deleted**: it belongs to other programs.
- If the imported copy can't be opened, it is dropped and the library starts empty. If not even an empty
  one opens (full disk), nothing is left behind, so the next launch can still import.
- Opening is serialized between processes with a lock file: two first launches at once (the installed app
  and one run from Xcode) would import over each other and lose the history.
- When hosting the unit tests, the app uses an in-memory library and separate settings. Tests run inside
  Grabby.app, so they used to open the real library, and would have used up the one-time import.

## Consequences

- No other program can wipe the history, and Grabby stops wiping theirs.
- A history already lost can't be recovered. Downloaded files were never affected.
- **Discarded — opening `default.store` with the `DownloadJob` schema to read it**: that open is exactly
  what migrates the file and destroys the other programs' data.
- **Discarded — copying row by row**: every new `DownloadJob` field would have to be added to the copy too.

## Tests

`LibraryStoreTests`. Sabotage: open the legacy file as the library → three of its tests fail.

## Code

`Grabby/Services/LibraryStore.swift`, `Grabby/GrabbyApp.swift`.
