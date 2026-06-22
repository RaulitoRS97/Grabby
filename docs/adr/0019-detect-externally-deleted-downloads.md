# 0019 — Detect externally-deleted downloads (FSEvents watcher + revalidation)

Status: Accepted (2026-06-16)

## Context

A `DownloadJob` records its `outputPath` once, at completion, and Grabby never re-checks the disk. So
if the user moves or deletes a finished file in Finder, the library keeps a **stale** view: the
completed row still offers *Open*, *Show in Finder* and *Move to Trash* on a file that is already in
the Trash (or gone). `moveToTrash` already self-heals that one action (M4: file absent → just removes
the row, reports nothing trashed), but the UI still showed the wrong affordances and *Open* / *Show in
Finder* failed silently. The user hit exactly this ("I deleted it in Finder and Grabby still lets me
trash it"). The class of bug is general: Grabby holds a one-shot snapshot of disk and doesn't observe
external changes.

## Decision

Observe the filesystem and re-validate, in real time:

- **`FolderWatcher`** (FSEvents) watches the distinct parent folders of the finished downloads and
  emits a **path-agnostic, coalesced tick** (`AsyncStream<Void>`, latency
  `Constants.fileWatcherLatencySeconds`) whenever anything under a watched folder changes.
- On each tick, `DownloadManager.revalidateMissingFiles()` does one `stat` per completed job and
  maintains `missingFileJobIDs` (an `@Observable` set). The watcher is re-aimed at the current set of
  folders as jobs complete / are removed.
- The row presents a **"moved or deleted"** state (orange badge + caption) and swaps its action set:
  no *Open* / *Show in Finder* / *Move to Trash*; instead *Download again* + *Remove from list*. The
  multi-selection **bulk bar** is kept coherent the same way: its *Move to Trash* button only appears
  when at least one selected row still has a file on disk; a selection of only moved/deleted rows offers
  *Remove from list* alone. The confirmation also counts **only the files actually trashed**
  (`trashableSelection`), not the whole selection — picking one present + one missing row says "Move 1
  file to the Trash", and the missing row is just removed from the list.
- **Belt-and-suspenders revalidation** that does not depend on FSEvents: an initial scan inside
  `startFileWatching()` at launch (catches deletions made while Grabby was **closed**), and a re-scan
  on `NSApplication.didBecomeActiveNotification` (covers an unmounted volume or any FSEvents gap). The
  inline *Open*/*Show in Finder* actions also re-check existence and flip the row if the file vanished
  since the last tick.

## Consequences

- The library tracks reality live — deleting a file in a side-by-side Finder updates the row without
  switching apps, which the cheaper lazy-only approach could not do (see Discarded).
- **Mostly path-agnostic**: the tick says "something relevant under a watched folder changed"; the
  consumer answers the one question that matters ("do my files still exist?") with a cheap `stat` per
  finished job. Cost is O(completed jobs) stats per coalesced tick — negligible at personal scale.
  The **one** exception is the sandbox filter below; we still avoid per-file granularity
  (`kFSEventStreamCreateFlagFileEvents`).
- **Sandbox-churn filter** (the non-obvious bit): ADR-0016 puts each download's intermediate sandbox at
  `<destination>/.grabby-tmp/<uuid>/` — *inside* a folder that is almost always already watched (it
  holds prior finished files). An active download writes/deletes fragment files there several times a
  second, which FSEvents (recursive) would surface as a tick every `fileWatcherLatencySeconds`, each
  driving a full O(history) re-scan that can never affect a *finished* file — pure churn for the whole
  download. So `FolderWatcher` decodes the event paths (`kFSEventStreamCreateFlagUseCFTypes`) and drops
  a batch whose paths all sit under `.grabby-tmp` (`YTDLPService.intermediateDirName`). A real change to
  the destination folder — including the promote that moves the finished file *out* of the sandbox —
  still ticks. (Surfaced by the ADR-0019 review.)
- **Lifetime/safety**: the FSEvents context **retains** `FolderWatcher` (retain/release callbacks), so a
  live stream keeps the watcher alive. That makes the unretained-back-reference use-after-free
  impossible and guarantees `deinit` only runs once no stream is alive — teardown happens on the
  watcher's own serial queue (`FSEventStreamInvalidate` must be called there), never from an arbitrary
  deinit thread. (Also surfaced by the review.)
- `FolderWatcher` is `nonisolated @unchecked Sendable`: all mutable state (the `FSEventStreamRef`, the
  watched set) is confined to a private serial `DispatchQueue` that also receives the FSEvents
  callbacks; it vends an `AsyncStream` consumed on the `MainActor`. The default project isolation is
  `MainActor`, hence the explicit `nonisolated`.
- **Dormant until wired**: the watcher only starts via `startFileWatching()` (called by the app, and
  idempotent so a second window can't start a duplicate — the M1 pattern). Unit tests never call it, so
  they exercise the **pure** `revalidateMissingFiles()` path against real temp files and never spin up
  FSEvents (`refreshWatchedDirectories()` no-ops while `watchTask == nil`).
- Interplay with [0016](0016-intermedios-en-temporal-aislado.md): a finished file pathologically
  stranded inside the per-job sandbox (promote failure) is watched/validated like any other file —
  deleting it flags the row missing, consistently.
- **Discarded** alternative A — *lazy only* (`fileExists` on render + on foreground, no FSEvents):
  cheaper and simpler, but it cannot update while Grabby is foregrounded and the user deletes the file
  in another window. The user explicitly asked for the real-time watcher, so the lazy checks were kept
  only as the fallback layer, not the whole solution.
- **Discarded** alternative — per-file FSEvents (`kFSEventStreamCreateFlagFileEvents`): unnecessary,
  since we re-stat wholesale; directory-granularity events are fewer and sufficient.

## Tests

- `LibraryActionsTests.revalidateFlagsCompletedFileGoneFromDisk`: a present file is unflagged; deleting
  it then re-validating flags the job missing. Sabotage: make revalidate a no-op or invert the
  existence check → trips.
- `LibraryActionsTests.revalidateOnlyConsidersCompletedJobs`: a failed/cancelled job carrying a stale
  `outputPath` is never flagged. Sabotage: drop the `state == .completed` filter → trips.
- `LibraryActionsTests.retryClearsMissingFlag` / `removeClearsMissingFlag`: re-queuing or removing a
  missing job clears it from the set. Sabotage: remove `missingFileJobIDs.remove(jobID)` from
  retry/remove → trips.
- `LibraryActionsTests.trashableJobsExcludesMissingAndNonCompleted`: `trashableJobs(among:)` returns only
  the selected completed jobs whose file is on disk — a missing or failed/non-completed row is excluded —
  so the bulk "Move to Trash" count is honest. Sabotage: drop the `!missingFileJobIDs.contains` filter →
  trips.
- `FolderWatcherTests`: `FolderWatcher.shouldTick` drops an event batch confined to `.grabby-tmp` but
  ticks on a real folder change or a mixed batch, and fails open with no filter / empty paths. Sabotage:
  remove the sandbox filter (always tick) → `sandboxOnlyEventsAreDropped` trips.
- `ConstantsDriftTests` pins `fileWatcherLatencySeconds == 0.5`.

## Code

`Grabby/Services/FolderWatcher.swift`, `Grabby/Services/DownloadManager.swift`
(`missingFileJobIDs`, `startFileWatching`, `revalidateMissingFiles`, `refreshWatchedDirectories`,
`trashableJobs`), `Grabby/Views/DownloadRow.swift` (`isMissing` presentation),
`Grabby/ContentView.swift` (`trashableSelection` → `manager.trashableJobs` gates/counts the bulk bar's
Move to Trash), `Grabby/GrabbyApp.swift` (wiring).
