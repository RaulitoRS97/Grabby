# 0022 — Fall back to YouTube's embedded player on a bot check

Status: Accepted (2026-12-28)

## Context

YouTube can restrict a **network** from watching anonymously: every video, for every default yt-dlp
client, fails with "Sign in to confirm you're not a bot". Measured on 2026-12-28 with yt-dlp 2026.12.12
on a residential line without a VPN: `tv_samsung`, `visionos` (the defaults), `mweb`, `android_vr` and
`web_safari` were all refused, while **`web_embedded`** (the iframe player) answered without signing in.
Until now Grabby gave up on the first refusal, so on such a network it could not download anything.

## Decision

- The bot check is its own error, `YTDLPError.botCheck`, detected on the raw stderr **before** the
  transient test (it often travels with a 429, and retrying the same client only confirms the suspicion).
- On it, `YTDLPService` runs the same operation **once** more with the other `PlayerClient`. It applies to
  metadata and downloads of YouTube URLs only. Any other error is final: it is about the video.
- After a refusal the service **remembers** it for `Constants.botCheckMemorySeconds` and starts with the
  embedded player, so a playlist doesn't send one doomed request per item. In that order **any** failure
  that could be the embedded player's own limitation gets one try with the standard clients: outside a
  block, a non-embeddable video fails there with its own text ("Playback on other websites has been
  disabled…"), and would otherwise stay stuck after the network recovers. A standard success clears the
  memory, unless another job was refused after that run began.
- A run that already delivered a file is never repeated with the other client.
- Metadata from the embedded player is marked and **not cached** by the composer: it lacks the qualities the
  video may really have.
- The fallback lives inside the service. The manager only sees a job that worked or a final `.botCheck`.

## Consequences

- Limits of the embedded player: only **embeddable** videos (others return the same bot message, hence one
  signal is enough), H.264 up to **1080p**, and **muxed** streams only. Therefore:
  - audio selectors end in `93/18/b` for this client. A bare `/b` would fetch 1080p60 video for an MP3;
  - Opus has no native stream and is re-encoded. The picker says so instead of "original quality", and for
    lists and batches, where it can't know, it only promises a copy "when the video offers this format";
  - MKV needs `--remux-video mkv`, because `--merge-output-format` ignores a stream that isn't merged.
- For up to half an hour after the block lifts, quality stays limited to what the embedded player offers.
- **Discarded — `web_embedded` always, or as `default,web_embedded`**: on a healthy network it changes the
  chosen format to the muxed stream and adds requests to every extraction.
- A second launch per job opened a hole in I3: a child started while the app was quitting outlived it.
  `ChildProcessRegistry` now refuses new children once teardown begins.
- **Discarded — PO token providers**: a yt-dlp maintainer states they do not bypass this check.
- **Discarded — browser cookies**: Grabby never reads them (`neverEmitsCookiesArgument`), and yt-dlp's wiki
  warns that an account used this way can be banned.

## Tests

`BotCheckFallbackTests` (a fake yt-dlp that logs which client ran), `AudioFormatTests`,
`ConstantsDriftTests`.

## Code

`Grabby/Models/PlayerClient.swift`, `Grabby/Services/YTDLPService.swift` (`withClientFallback`),
`Grabby/Services/ErrorMessages.swift` (`isBotCheck`), `Grabby/Models/DownloadRequest.swift`.
