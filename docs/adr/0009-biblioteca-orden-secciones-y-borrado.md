# 0009 — Library: ordering by status sections and deletion as two actions

Status: Accepted (2026-06-14)

## Context

The window showed every download in a single list ordered by `createdAt` descending. With a
freshly added playlist (dozens of entries with near-simultaneous `createdAt`), the entry that
downloads first —the one with the oldest `createdAt`— ended up **at the very bottom**: the user had
to scroll to see what was actually happening ("it shows up starting from the bottom"). On top of
that, with many downloads it was hard to search and manage them, and the delete button only removed
the record from the list while leaving the file in the folder, which surprised the user.

## Decision

1. **Ordering by status sections**, not by a global date. The list is grouped into: *Downloading* →
   *Queued* → *Completed* → *Failed and cancelled*. Active and queued items go on top in their
   **natural processing order** (`createdAt` ascending, so a playlist's first entry stays on top);
   finished items go below, **most recent first** (`completedAt` descending).
2. **Sidebar** (`NavigationSplitView`) with status filters, title **search**, and **multiple
   selection** with batch actions.
3. **Deletion as two separate actions** (user's decision):
   - *Remove from the list* — deletes only the record; the file stays on disk (non-destructive).
   - *Move to Trash* — moves the file to the **Mac's Trash** (recoverable) and removes it from the
     list. Never an irreversible delete: it uses `FileManager.trashItem`, not `removeItem`.

## Consequences

- The "shows up from the bottom" issue is solved: what matters (downloading/queued) is always on top
  and in playlist order. The **processing** order is still driven by `pump()` via `createdAt`
  ascending, so the visual order matches the download order without touching scheduling.
- Grouping/ordering is computed in memory in the view from the `@Query`; for personal use (a few
  hundred rows at most) the cost is trivial. **Discarded** alternative: multiple `@Query` with a
  `SortDescriptor` per section — more rigid and worse for combined search.
- *Move to Trash* is recoverable on purpose: if a delete was a mistake, the user restores it from the
  Trash. **Discarded** alternative: have "delete" always remove the file directly (simpler, but
  destructive and contrary to the "undo" expectation).
- `moveToTrash` returns **whether a file was moved to the Trash** (not "whether the row
  disappeared"), so the batch count doesn't overstate how many files were actually moved out:
  - File present and moved → the row is removed, `true`.
  - File **present but `trashItem` fails** (permissions, file open, read-only volume) → **keeps the
    row** and returns `false`: the row is the user's only pointer to the file, so the record is never
    deleted leaving the file behind as if it had been moved.
  - **No file** (job not completed, or file already gone) → the row is removed (cancelling it if it
    was in progress) and `false`: nothing was moved.
- Both the batch action and the single-row destructive action ask for confirmation.

## Tests

`LibraryActionsTests`: `moveToTrash` removes the file from disk **and** from the list; `remove`
leaves the file intact; `analyze` caches metadata and doesn't re-probe the same URL (perceived
speed). Sabotage: have `moveToTrash` not delete the file, or have `remove` delete it → it trips.

## Code

`Grabby/ContentView.swift` (sections/ordering, sidebar, search, selection, batch),
`Grabby/Views/DownloadRow.swift` (menus, *move to Trash*), `Grabby/Services/DownloadManager.swift`
(`moveToTrash`, `remove([UUID])`, `clearTerminal`, `overallFraction`).
