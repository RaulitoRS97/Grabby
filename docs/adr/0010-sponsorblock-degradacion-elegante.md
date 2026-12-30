# 0010 — SponsorBlock: graceful degradation when its API goes down

Status: Accepted (2026-06-14)

## Context

With "Remove sponsor segments (SponsorBlock)" enabled, Grabby adds `--sponsorblock-remove` to
yt-dlp. That post-processor queries an **external API** (`sponsor.ajay.app`). When that API is
unreachable (outage, timeout, the user's DNS/firewall), yt-dlp treats the failure as **fatal** and
aborts **the entire download** —even if the audio/video has already been fetched— with
`Preprocessing: Unable to communicate with SponsorBlock API`. In practice this took down dozens of
music downloads at once. An **optional** feature that depends on a third party must not break the
core function (downloading).

yt-dlp has no clean flag that makes this specific failure non-fatal without affecting other
post-processing errors (verified against the project's issues), so the solution lives in the app.

## Decision

**Retry the download once without SponsorBlock** when, and only when, the failure is a communication
error with the SponsorBlock API:

- The service maps that stderr to its own case `YTDLPError.sponsorBlockUnavailable` (distinct from
  `downloadFailed`).
- `DownloadManager.run(skipSponsorBlock:)` catches that case and re-runs the download with
  `skipSponsorBlock: true`, which the service translates into removing `--sponsorblock-remove` from the
  arguments (`removingSponsorBlock`). The user gets the file; only the sponsor trimming is skipped.

## Consequences

- A SponsorBlock API outage no longer breaks downloads: they degrade to "no trimming".
- The retry **re-downloads** the media (the SponsorBlock failure happens in post-processing, after the
  fetch). Acceptable cost: it only triggers on that error and only once; for music (~10 MB) it's trivial.
- It only retries on the SponsorBlock error and only if cancellation was **not** requested: any other
  failure is still marked `.failed` with its message, and a user cancel wins.
- **Probes strip SponsorBlock.** A `-J` metadata probe runs yt-dlp's `after_filter` post-processors,
  SponsorBlock included, so an API outage would make a pure *analyze* fail with a confusing "couldn't
  read the video info" — and the probe path has no degrade. So `collectOutput` runs the probe with
  `removingSponsorBlock(globalArguments)`: SponsorBlock is download-only, irrelevant to extraction.
- **Discarded** alternatives: `--ignore-errors`/`-i` (too broad: it would also silence real
  ffmpeg/format failures); a yt-dlp "ignore SponsorBlock" flag (doesn't exist); applying SponsorBlock
  to video only (doesn't fix a video when the API is down); letting it fail (the original complaint).

## Tests

`DownloadManagerConcurrencyTests.sponsorBlockApiFailureRetriesWithoutItAndCompletes`: with the fake
failing the 1st time due to SponsorBlock, the job completes after the retry without SB.
`YTDLPArgumentsTests`: `mapDownloadError` returns `.sponsorBlockUnavailable` only for that stderr;
`removingSponsorBlock` strips the flag and its value. Sabotage: map the error to `downloadFailed` or
don't retry → the job stays `.failed` and the test fails.

## Code

`Grabby/Services/YTDLPService.swift` (`sponsorBlockUnavailable`, `mapDownloadError`,
`removingSponsorBlock`, `download(skipSponsorBlock:)`), `Grabby/Services/DownloadManager.swift`
(`run(skipSponsorBlock:)`).

## Note (2026-12-30) — the file may already be there

The Context says that yt-dlp aborts the entire download. That isn't always so: the current one delivers the file,
uncut, and only then reports the failure and exits with an error. Running it again left a second copy, "(1)". So the
retry is now only for a run that delivered nothing; otherwise that file is the result.
