# 0007 — Process→stream bridge teardown without a file-descriptor race

Status: Accepted (2026-06-14)

## Context

`ProcessLineStream` drains a child's (yt-dlp) stdout/stderr with `readabilityHandler` and exposes them
as `AsyncThrowingStream<String>`. The original design detected the end by reading the descriptor from
**two places**: the `readabilityHandler` (the `FileHandle`'s private queue) and the
`terminationHandler`, which set `readabilityHandler = nil` and then called `readDataToEndOfFile()`.
Setting the handler to `nil` does **not cancel** an already-dispatched block: an in-flight
`readabilityHandler` could be reading `availableData` at the same time the `terminationHandler` read
the same fd. Possible outcomes:

- the **last line** (e.g. `[GRABBYFILE]<path>`) is ingested after `continuation.finish()` and is
  **lost** → the download ends `.completed` with `outputPath = nil`;
- a valid metadata `-J` gets **reordered/corrupted** → spurious `metadataDecodingFailed`;
- two concurrent reads of the same fd → possible `NSFileHandleOperationException` (crash).

## Decision

A descriptor is read **from a single place**: its `readabilityHandler`. EOF is detected **inside** the
handler (an empty `availableData`); that is where the final partial line is flushed and the stream is
marked done. The `terminationHandler` **does not touch the descriptors**: it only records the exit
status (signal / code). The `continuation` is finished **exactly once**, when all three conditions are
met —stdout at EOF, stderr at EOF, and process exited— via `finalizeIfReady()` under a lock.

## Consequences

- The race is eliminated: no concurrent reads of the same fd, and no ingestion after `finish()`.
- Requiring stderr EOF before finishing guarantees that `.terminated(stderr:)` carries the **complete**
  stderr (a reliable human-readable error message). It adds no risk of hanging: when the child exits,
  its write ends are closed and both pipes receive EOF (the same dependency as the old
  `readDataToEndOfFile`, which also blocked until EOF).
- Discarded: reading everything synchronously on a dedicated thread (a larger rework) and continuing
  to use `bytes.lines` (it hangs the cooperative pool — a well-known gotcha).

## Tests

`ProcessLineStreamTests` (R1): the last line without a trailing `\n` is delivered; a burst survives the
teardown in order and completes; an exit ≠ 0 captures the **complete** stderr; `cancel()` produces a
`CancellationError`; a launch failure produces `.launchFailed`. Sabotage: finishing from the
`terminationHandler` / re-reading the fd there → the last line is lost and/or stderr comes back empty →
they trip.

## Code

`Grabby/Services/ProcessLineStream.swift` (reinforces I3; related to ADR-0005).

## Note (2026-06-14) — refinements from the 2nd review (N1, N2, N5)

- **N1 (residual window):** marking `stdoutAtEOF` *before* emitting the final line left a gap in which
  another queue could `finish()` the continuation and turn the `yield` into a no-op (the last line was
  lost just like before R1, in a narrower window). Now the **final lines are emitted first** and then
  `stdoutAtEOF` is marked: no `finish` can happen until everything is emitted.
- **N2 (escaping the EOF-gated hang):** if a grandchild holds the pipe, EOF never arrives and the
  consumer is left hanging (cancelling a Task does **not** break the iteration of an
  `AsyncThrowingStream`). `abandon(throwing:)` is added (idempotent under `didFinish`), which closes the
  handlers, escalates to SIGTERM, and finishes the stream without waiting for EOF;
  `runCollectingOutput(timeout:)` uses it to bound metadata and `--version`.
- **N5 (signal ≠ cancellation):** an **unsolicited** death by signal (SIGSEGV/SIGBUS/OOM) is no longer
  mapped to `.cancelled` (which hid the crash); with the `userInterrupted` flag, it is only
  `.cancelled` if we requested it (cancel/terminate/abandon); otherwise it is `.failure` with the
  captured stderr.
