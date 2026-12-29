# 0016 — Per-job download sandbox (the destination folder only ever receives the final file)

Status: Accepted (2026-06-15)

## Context

yt-dlp creates **intermediate** files during a download: `.part` (download in progress), `.fNNN.<ext>`
(separate video/audio streams, before merging them) and `.temp.<ext>` (merge output). By default it writes
them **into the destination folder**. On a **successful finish**, yt-dlp deletes them itself. But:

- if the download **fails** (especially the merge), those intermediates are **left orphaned** in the user's
  folder (real case: a 4K video that ran out of disk halfway through the merge left `f701.mp4` +
  `temp.mp4`, ~18 GB); and
- when deleting the failed download, Grabby **did not clean them up** (`moveToTrash` only sent the final
  `outputPath` to the Trash —`nil` on a failure—; `remove` did not touch any files).

The result: the user had to hunt down and delete the garbage by hand.

## Decision

**Download inside a per-job sandbox, and let only the finished file leave it.**

- yt-dlp receives **`-P "home:<sandbox>"`** (not just `temp:`) pointing at a **per-job hidden**
  subdirectory of the destination: `<destination>/.grabby-tmp/<jobID>/`. yt-dlp writes **everything** there:
  intermediates **and** the final file. The **same volume** guarantees that promoting the final file is an
  **instant rename**.
- The `-o` is passed **RELATIVE** (name only, `OutputNaming.filenameTemplate`). **Essential:** yt-dlp
  **IGNORES `--paths` if the `-o` is an absolute path** (it emits `WARNING: --paths is ignored…`) — the
  absolute `-o` used previously meant a `-P` had no effect.
- `YTDLPService.download` creates the sandbox, and upon receiving the `after_move` marker (final file ready,
  inside the sandbox) it **promotes** the file to the real destination (`promoteFinal`, with
  `uniqueDestination` that appends " (1)", " (2)"… so it never overwrites on a re-download). When the stream
  ends it **deletes the entire sandbox** in ALL outcomes (success/failure/cancellation), unless a
  pathological promotion left the final file inside it (the file is not lost).
- `DownloadManager.remove`/`moveToTrash` **sweep** the job's sandbox **only if it is NOT active**
  (`sweepIntermediates`): this covers the orphan left by a **crash** (the download task never got to clean
  up); an active download is cancelled and its own task cleans the sandbox on exit. **Exception:** if the
  `outputPath` points **inside** the sandbox (the pathological promotion above), `remove` does **not** sweep
  it —it would be the only copy—; once the final file has been promoted out, it does sweep it.

## Why the sandbox and not plain `-P temp:`

`-P temp:` only isolates `.part`/`.temp` **during** the download. But when **the merge fails, yt-dlp
RELOCATES the `.fNNN` streams to `home`** (the destination folder) — verified by running the binary. With
`home` = the sandbox, that relocation also lands in the sandbox, so a merge failure **likewise** leaves
nothing in the user's folder. That is why `home` (everything in the sandbox) instead of `temp` (only part).

## Consequences

- The user's folder **never** contains `.part`/`.fNNN`/`.temp` — neither during the download nor after a
  failure, **including a merge failure** (the case that motivated this). Zero manual cleanup.
- No fragile "guess what to delete from the `[id]`" logic in the name (which would also break with the
  "Title" scheme without an id).
- Sandbox **per job (UUID)** → concurrent downloads do not collide and each one cleans up only its own.
- Grabby takes on the **final move** (previously yt-dlp did it inside the destination) and therefore the
  name **collision rule**; it uses the same " (n)" as yt-dlp.
- A `.grabby-tmp` (hidden, empty) is left in the destination between downloads; harmless. A crash leaves a
  subdir until the job is retried (it is deleted before recreating) or removed from the list (`remove`
  sweeps it).
- **Correction (2026-12-29)**: up to and including 1.0.1, a `%` in the folder was escaped to `%%`, as in a template. yt-dlp takes
  `-P` as it is, so it worked in another folder (`100%% Live`), left it behind, and nothing Grabby looks for in
  the sandbox was there. Known limit: it does expand variables, so a folder named like an existing one (`$HOME`)
  has the same problem, and there is no way to escape it.
- **Discarded** alternative: leave the intermediates in the destination and *glob* by `[id]` on failure.
  Fragile (matching, "Title" scheme) and it dirties the folder during the download.
- **Discarded** alternative: the system temp dir (`/var/folders`). It breaks same-volume if the destination
  is on an external disk → slow cross-volume copy + double the space.

## Tests

- `YTDLPArgumentsTests.sandboxIsolatesDownloadViaHomePathAndRelativeOutput`: the argv carries
  `-P home:<sandbox>` and a **relative** `-o` (an absolute `-o` would make yt-dlp ignore `--paths`), a single
  `-P`, with no `temp:`. `homePathIsNotEscaped` and `RealYTDLPOptionsTests.worksInTheFolderItIsGiven`: the real
  yt-dlp works in the very folder it is given, also with a `%`. `promoteFinalMovesOutAndAvoidsNameCollision`:
  `promoteFinal` moves the final file and, on a duplicate name, leaves it as " (1)" without overwriting;
  `promoteFinalKeepsFileInSandboxWhenMoveFails`: if the `move` fails, it returns the file **without** moving it (the only copy is not lost).
- `LibraryActionsTests.removeSweepsLeftoverIntermediateDir`: `remove` of a non-active job deletes an orphaned
  sandbox from disk. `removeKeepsFinishedFileStrandedInsideSandbox`: if a pathological promotion left the
  final file **inside** the sandbox, `remove` does NOT sweep it (it is the only copy). `removeSweepsLeftoverWhenOutputPromotedToRealDestination`:
  with the final file promoted **out**, `remove` does sweep the orphaned sandbox. Sabotage: use an absolute
  `-o` (yt-dlp ignores `-P`), escape the `%`, return the target in the `catch` of `promoteFinal`, drop
  the promotion, widen the strand guard to `outputPath != nil`, or drop `sweepIntermediates` → it trips.

## Code

`Grabby/Models/OutputNaming.swift` (relative `filenameTemplate`), `Grabby/Services/YTDLPService.swift`
(`intermediateDirectory`, `-P home:` + relative `-o`, `promoteFinal`/`uniqueDestination`, lifecycle
in `download`), `Grabby/Services/DownloadManager.swift` (`sweepIntermediates` only if non-active).

## Note (2026-12-29) — a truncated file is not a finished one

By default yt-dlp skips the HLS/DASH fragments it can't get, reports the truncated file as finished and only
then exits with an error, or with none at all. Grabby had already promoted that file, and the automatic retry
left the complete one next to it as "(1)". Downloads now pass `--abort-on-unavailable-fragments`, and
"fragment N not found" is retried as transient (ADR-0021). Trade-off: a video with a fragment missing for good
fails, after its retries, instead of arriving with a hole in it.

A live recording is the exception to "leaves nothing behind": see [0025](0025-live-recordings-are-never-thrown-away.md).
