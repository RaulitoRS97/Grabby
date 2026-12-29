# 0024 — The queue holds itself when the network is the problem

Status: Accepted (2026-12-29)

## Context

Every failed download starts the next one. That is right when the video is the problem, and wrong when the
**network** is: with YouTube refusing it, or no internet, a 1000-video playlist failed video by video, with
one notification each, more requests from an address YouTube already distrusts, and no way to retry them
together. The fallback of [0022](0022-embedded-player-fallback-on-bot-check.md) doesn't cover videos that
can't be embedded, nor a block that reaches that player too.

## Decision

`DownloadManager.hold` stops new starts, with the reason shown above the list and a **Resume** button.

- **Refused by YouTube**: `networkFailuresBeforeHold` YouTube downloads in a row that end in a bot check, or
  in a 403/429/connection failure after every retry ([0021](0021-automatic-retry-transient-failures.md)). The
  count restarts with any completed download and when the queue empties. Those jobs stay **failed**.
- **Session limit** ("rate-limited by YouTube for up to an hour"): stops at the first one and returns the job
  to the queue, because the message is never about the video.
- **No network** (`NWPathMonitor`): the job returns to the queue without retries, and the queue continues **by
  itself** when the network is back.
- A refusal posts one notification, instead of that of the failure that triggers the hold and those of later
  ones of the same kind. An offline hold posts none, because it ends by itself.
- A hold ends when the user resumes (banner) or pauses (toolbar), and when nothing is left in the queue: it
  would otherwise keep the next download from starting.
- **Retry failed**, in the header of the failed section, re-queues them all.

## Consequences

- A hold is **not a pause** ([0011](0011-pausa-reanudar-cola.md)): active downloads keep running, since
  interrupting them would throw away their progress, and it isn't persisted, so a relaunch tries again.
- The network state is only consulted **after a failure**. If macOS were wrong about it, a queue that works
  would not be stopped.
- A hold stops the **whole** queue, other sites included, and after a session limit the same job goes first
  again: until the limit ends, the way past it is to remove that job.
- A router without internet looks like a network to macOS. There the count applies, and the user resumes.
- **Discarded — returning the counted jobs to the queue**: the queue goes by age, so three videos that can't be
  embedded would be tried first after every resume and hold it again, forever.
- **Discarded — holding at the first bot check**: on a blocked network, one video that can't be embedded would
  stop a list whose other videos download fine.

## Tests

`QueueHoldTests`. Sabotage: see the index in `CLAUDE.md`.

## Code

`Grabby/Services/DownloadManager.swift` (`hold`, `countNetworkFailure`, `networkChanged`),
`Grabby/Services/YTDLPService.swift` (`YTDLPError`), `Grabby/ContentView.swift` (`holdBanner`),
`Grabby/Models/Constants.swift`.
