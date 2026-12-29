# 0021 — Automatic retry of transient download failures

Status: Accepted (2026-06-17)

## Context

Some downloads fail intermittently with `unable to download video data: HTTP Error 403: Forbidden`
(and occasionally `429`, connection resets, timeouts). YouTube serves the media from `googlevideo.com`
URLs carrying short-lived signatures/throttling tokens; under concurrency they sometimes get rejected.
The tell is that **hitting Retry almost always works** — a fresh yt-dlp invocation re-extracts new
stream URLs and the download goes through. Making the user do that by hand for every flaky track is
poor UX.

## Decision

When a download fails with a **transient** error, Grabby re-runs it **automatically** — the same
graceful-degradation shape already used for SponsorBlock (ADR-0010), in `DownloadManager.run`.

- `YTDLPService.isTransientDownloadFailure(stderr)` classifies the failure. Transient: `HTTP Error 403`,
  `403/Forbidden`, `HTTP Error 429`, `unable to download video data`, the connection/network family
  (`unable to download webpage`, `urlopen error`, connection reset/refused/aborted, `timed out`,
  `name resolution`, `network is unreachable`, `remote end closed`). A **permanent** signal (video
  unavailable, private, members-only, DRM, geo-restricted, no formats, age-restricted) always wins, so
  those never waste retries. `mapDownloadError` routes a transient stderr to the new
  `YTDLPError.transientDownloadError` case; everything else stays `.downloadFailed`. The transient list
  is kept aligned with the connectivity phrases `ErrorMessages` already recognizes.
- `run` re-runs up to `Constants.maxAutomaticRetries` (3) times, waiting
  `Constants.automaticRetryBackoffSeconds` × attempt between tries (3 s, 6 s, 9 s — escalating, to ease
  rate-limiting). The job stays `.downloading` throughout (no flicker to "failed"); only after the
  retries are exhausted does it become `.failed`, with a clearer 403 message.
- The backoff is **injected** (`retryBackoff`, default from the constant) so tests exercise the path
  with `.zero` wait.

A cancel/pause arriving during the backoff is honoured **promptly**: between attempts there is no live
child process (so `service.cancel`'s SIGINT can't reach it, and we must not `Task.cancel()` the run Task
or we'd break a real download's SIGINT cleanup), so the wait is a poll-loop (`backoffSleep`) that wakes
within ~100 ms when `cancelRequested`/`pauseRequested` contains the job — otherwise pausing a job mid-
backoff would keep its concurrency slot (and, at the default limit of 1, the whole queue) stalled for up
to ~9 s. An app-teardown cancellation leaves the job `.downloading` so it resumes next launch.

## Consequences

- The flaky-403 case that needed a manual Retry now clears itself — usually invisibly. The user only
  sees a failure if YouTube blocks it ~persistently.
- Retries are **bounded** and **discriminating**: a permanent failure (private/DRM/unavailable) fails at
  once, exactly as before — no pointless waiting. The escalating backoff avoids turning a 429 into a
  worse rate-limit.
- The retry holds the job's concurrency slot during its backoff (it's still that job's turn), so a long
  escalation briefly slows the queue — acceptable, and bounded at ~18 s worst case.
- **Discarded — relying on yt-dlp's own `--retries`/`--fragment-retries`**: those retry *within one
  invocation*, reusing the same rejected URLs/signatures, so they don't clear a signature/URL 403. A
  full re-run (fresh extraction) is what works — which is why the manual Retry works. (Grabby already
  passes `--fragment-retries`, ADR/Table 2, for the orthogonal flaky-fragment case.)
- **Discarded — retrying *every* failure**: would stall on permanent errors that can never succeed; the
  transient/permanent classifier is the point.

## Tests

- `YTDLPArgumentsTests.transientDownloadFailuresAreClassified`: 403/429/reset/timeout → transient;
  unavailable/private/DRM/members-only → not; a permanent phrase co-occurring with a transient one →
  not. `mapDownloadErrorRoutesTransientToItsOwnCase`: a 403 stderr maps to `.transientDownloadError`, a
  permanent one stays `.downloadFailed`.
- `DownloadManagerConcurrencyTests.transientFailureIsAutoRetriedThenCompletes`: two 403s then a stream →
  the job completes after exactly `initial + 2` download calls, never surfacing as failed.
  `…GivesUpAfterMaxRetries`: always-403 fails after `maxAutomaticRetries + 1` calls.
  `permanentFailureIsNotRetried`: a permanent `.downloadFailed` fails after a single call.
- `ConstantsDriftTests` pins `maxAutomaticRetries == 3` and `automaticRetryBackoffSeconds == 3`.

## Code

`Grabby/Services/YTDLPService.swift` (`isTransientDownloadFailure`, `mapDownloadError`,
`YTDLPError.transientDownloadError`), `Grabby/Services/DownloadManager.swift` (`run` retry branch,
injected `retryBackoff`), `Grabby/Services/ErrorMessages.swift` (clearer 403 message),
`Grabby/Models/Constants.swift`.

## Note (2026-12-28)

A bot check ("Sign in to confirm you're not a bot") is never transient, even when a 429 accompanies it. It has
its own case and its own fallback: see [0022](0022-embedded-player-fallback-on-bot-check.md). When the retries
run out on several videos in a row the queue holds itself: see [0024](0024-queue-holds-on-network-failures.md).
