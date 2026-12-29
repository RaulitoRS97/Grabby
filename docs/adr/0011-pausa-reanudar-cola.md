# 0011 — Pause/resume the queue by re-enqueueing active downloads

Status: Accepted (2026-06-14)

## Context

When enqueueing a list, downloads wouldn't stop: the user had to cancel or remove the queued entries
one by one. We needed a **global Pause/Resume button** that worked whenever there's something queued
and/or downloading. The design question was what to do with the **already-running** downloads when
pausing.

## Decision

**Full pause by re-enqueueing the active downloads** (the option the user chose over the alternatives):

- `DownloadManager.isPaused` (persisted in `Preferences`, so a pause survives a restart).
- `pump()` gains `guard !isPaused`: while paused, **nothing** starts (whatever you enqueue stays in the
  queue).
- On **pause**, the active downloads are placed into `pauseRequested` and sent a **SIGINT** (like a
  cancel, yt-dlp cleans up its partials); when their stream ends, `run()` returns them to `.queued`
  with `requeue()` (instead of marking them cancelled/failed). On **resume**, `pump()` dispatches them
  again.
- If an active download **manages to produce the file**, winning the race against the SIGINT, it stays
  `.completed` (it's neither re-downloaded nor orphaned — same T3 rule as cancel).
- **Note**: a live recording is the exception to all of this. The pause ends it and it is saved, which can take
  minutes ([0025](0025-live-recordings-are-never-thrown-away.md)).

## Consequences

- **Instant and total** pause: nothing keeps downloading or consuming network/CPU; no frozen processes
  to manage (it doesn't complicate the I3 teardown).
- The active downloads **are re-downloaded from scratch** on resume (they lose their progress).
  Acceptable: most usage is music (small files); for large video it's the known cost of this option.
- **Discarded** alternatives: (A) pausing only the queue and letting the active downloads finish (not a
  "real" pause); (B) **suspending** the active downloads with SIGSTOP/SIGCONT (a real pause without
  re-downloading, but it freezes processes —file handles, sockets— and on long pauses the connection
  drops, plus it complicates the I3 teardown with SIGCONT-before-kill).
- `requeue()` calls `pump()` (a no-op during a real pause) to cover a very fast pause→resume: if the
  resume un-paused us before the active download finished re-enqueueing, it gets re-dispatched
  immediately.

## Tests

`DownloadManagerConcurrencyTests`: pausing re-enqueues the active download and dispatches nothing
(`.queued`, not cancelled/failed); while paused, enqueueing starts nothing; resuming dispatches.
Sabotage: have `pause` mark the active downloads as cancelled, or have `pump()` ignore `isPaused` →
the test fails.

## Code

`Grabby/Services/DownloadManager.swift` (`isPaused`, `setPaused`, `pauseRequested`, `requeue`, guard in
`pump`), `Grabby/Models/Preferences.swift` (`isPaused` persisted), `Grabby/ContentView.swift`
(Pause/Resume button + "Paused" indicator), `Grabby/GrabbyApp.swift` (startup with the persisted pause).
