# 0012 — Global per-batch progress bar (monotonic, includes the queue)

Status: Accepted (2026-06-14)

## Context

The global progress bar (the one at the bottom) was the **average fraction of only the active
downloads**: `Σ(fraction of the active ones) / number of active ones`. This produced two oddities:

- **It went backwards when switching groups:** when an active download reached ~95% and finished, it
  *dropped out* of the calculation and another entered at 0%, so the average **fell abruptly** (e.g.
  70% → 46%). The progress already earned didn't "weigh" anything.
- **It ignored the queue:** the denominator was only the active downloads, not the dozens queued, so
  it didn't represent the total work.

## Decision

The bar becomes the **progress of the current batch**, where each job is weighted by its state and
**finished downloads do NOT drop out of the calculation**:

```
bar = ( number resolved (terminal)·1.0  +  Σ fraction of the active ones  +  queued·0 ) / batch total
```

- The **batch** is the set of live jobs from when the queue starts until it empties (downloading +
  queued + the ones already resolved in that run). It empties (and the bar hides) once it drains; the
  next thing enqueued starts a new batch.
- It is accompanied by an **"X/N"** counter (resolved/batch total) next to the percentage.
- **Adding more while there's a queue** (an option chosen by the user): they join the same batch → the
  total grows and the % adjusts downward, but the "X/N" makes it clear ("12/35"). A single bar for
  everything.

Implementation: the manager keeps the batch as `batchJobs: Set<UUID>` (membership) plus a counter
`batchResolved`, updated on enqueue/finish/retry/remove. This way `overallFraction` is **O(active)**
per render —it doesn't walk every job per tick (respecting the decoupling of L10/ADR-0009)—.

## Consequences

- The bar **advances monotonically** within a batch: finishing one pushes it upward (the resolved one
  goes from weighing its fraction to 1.0); starting the next at 0% doesn't lower it (it already weighed
  0 while queued).
- It **includes the queue** (queued items count as 0 in the denominator).
- **Discarded** alternatives for "adding more": a bar that never goes down (lies about the real
  progress); a second batch that resets the bar to 100% (another visual "reset" and more code).
- The **resolved** ones include failed/cancelled (they count as 1.0) so the bar reaches 100% even if
  some fail; the "X/N" reads as "processed", not just "successfully completed".
- The counter's bookkeeping lives in enqueue/finish/retry/remove; a membership guard
  (`batchJobs.contains`) prevents double counting when a remove and a cancellation finish coincide.
- **At startup**, `resumeInterruptedJobs` seeds the batch with the restored queue (not just what was
  enqueued this session), but **only if the batch is empty** —`.task` runs per-window and a 2nd window
  mid-batch must not stomp on it (mirrors the M1 guard)—.
- **While paused** the Dock shows no progress bar (only the pending badge), consistent with the
  "Paused" indicator in the footer; otherwise the batch fraction would leave a frozen bar in the Dock.

## Tests

`DownloadManagerConcurrencyTests`: the batch total includes the queue and the bar **goes up** when one
finishes (it doesn't drop when the next enters at 0%); adding more grows the total; when the whole
batch finishes it drains and the bar hides; removing one from the queue shrinks the total. Sabotage:
revert to the average of active ones, or take the resolved ones out of the calculation → the bar drops
on finish and the test fails.

## Code

`Grabby/Services/DownloadManager.swift` (`batchJobs`/`batchResolved`, `overallFraction`,
`batchProgress`, helpers `batchDidResolve`/`batchDidUnresolve`/`batchDidRemove`/`pruneBatchIfDrained`),
`Grabby/ContentView.swift` (`SummaryFooter`: "X/N" counter).

## Note (2026-12-30) — one notification per batch, and no bar for a live stream

- Each download posted its own notification, with sound: a list of 200 songs, 200 times. Now the batch posts **one when
  it ends**, with how many were completed and how many failed; a batch of one keeps the title of its video. Cancelled
  downloads aren't counted, nor is one that the user ended with a stop or a pause, even if its file was saved. A live
  recording, which can last for hours, isn't waited for: it has its own if it ends after the rest, and is counted with
  them if it ends before. In exchange, a failure in the middle of a list is only announced at the end; what stops the
  queue still is at once ([0024](0024-queue-holds-on-network-failures.md)).
- While only live streams are being recorded there is no fraction, and so no bar: nobody knows how long they last, and
  it stayed at 0%.
