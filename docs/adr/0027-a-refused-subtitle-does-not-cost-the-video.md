# 0027 — A subtitle that YouTube refuses doesn't cost the video

Status: Accepted (2026-12-30)

## Context

With "Download subtitles" on and a video without them in that language, yt-dlp asks YouTube for its automatic
translation. Since mid-2025 YouTube answers most of those with an HTTP 429 (yt-dlp issue #13831, still open), and
yt-dlp makes that **fatal before fetching the video**. Grabby took it for a passing 429: it tried three more times,
failed with "YouTube is rate-limiting downloads" and counted it towards the hold of the queue
([0024](0024-queue-holds-on-network-failures.md)). For whoever watches videos in another language, turning subtitles
on meant hardly downloading anything.

## Decision

`YTDLPError.subtitlesUnavailable`, recognised before the 429, makes the manager run the job again:

1. **without the automatic ones**, and accepting any variant of the language (`es(-.*)?`). Those the author uploaded
   aren't refused, and they are often under a regional code, such as `es-419`, that asking for `es` doesn't find;
2. if that fails too, **without subtitles**.

When the download of the subtitle is **cut** instead of refused, yt-dlp goes on, delivers the video and still ends with
an error. It was taken for a failure of the video, which was downloaded again up to three times, a copy each. Now an
error after the file of **one YouTube video** was delivered no longer counts: yt-dlp only delivers complete videos, so
it can only be about an extra. On another site it does, because its page may hold more videos.

None of these runs counts as an automatic retry ([0021](0021-automatic-retry-transient-failures.md)). The job keeps the
user's choice, so downloading it again asks for everything again.

## Consequences

- The video may come without subtitles, and the row doesn't say so. It already happened with a video that has none.
- Each video of a list whose translations are refused takes one more run of yt-dlp.
- A page of another site with several videos starts again too, and leaves a second copy of those already delivered.
- On another site, a subtitle that is cut still leaves copies.
- A language with several variants uploaded gets all of them.
- **Discarded — yt-dlp's `--ignore-errors`**: it would also hide the errors of the later steps, as in
  [0010](0010-sponsorblock-degradacion-elegante.md).
- **Discarded — asking for the variants from the start**: with the automatic ones on, the pattern would also choose
  translations.

## Tests

`DownloadManagerConcurrencyTests` (`aRefusedSubtitleDoesNotCostTheVideo`, `anErrorAfterTheVideoWasDeliveredKeepsIt`,
`anErrorOnAPageWithSeveralVideosIsStillAFailure`), `YTDLPArgumentsTests`, `OutputExtrasTests`,
`RealYTDLPOptionsTests.theAuthorsSubtitlesInAnyVariantAreFound`. Sabotage: see `docs/pruebas.md`.

## Code

`Grabby/Services/DownloadManager.swift` (`run`), `Grabby/Services/YTDLPService.swift` (`mapDownloadError`,
`downloadArguments`), `Grabby/Models/DownloadRequest.swift` (`automaticSubtitles`).
