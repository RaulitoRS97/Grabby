# 0013 — Channel enumeration with fallback to the root when there is no /videos tab

Status: Accepted (2026-06-15)

## Context

To enumerate a playlist or a channel in flat mode (`--flat-playlist`), `channelVideosURL` rewrites a
channel URL to its `/videos` tab (`/@handle` → `/@handle/videos`). This way yt-dlp returns real
videos and not the channel's sub-tabs (an ADR prior to this one, N8). But **some channels do not have
a `/videos` tab** (e.g. auto-generated music channels, or "Topic"-type channels); forcing `/videos`
fails with `ERROR: This channel does not have a videos tab` and the app could not download the
channel, even though pasting the channel's **root URL** does let yt-dlp enumerate it (real case: a
channel with 181 videos that the root lists but `/videos` rejects).

In addition, the `maxPlaylistItems` cap was set to 200, intended for playlists; an entire channel
easily exceeds it, so it was being truncated silently.

## Decision

A single entry point, `fetchPlaylistOrChannel(rawURL:)`, decides the strategy:

- **Not a channel** (playlist `list=…`): it is enumerated as-is (`channelVideosURL` leaves it
  unchanged). A failure propagates **without** retries — there is no "root" to try.
- **Is a channel:** the `/videos` tab is attempted; if it **throws or returns 0 entries**, it falls
  back to the channel's **bare root** (`channelRootURL`, which strips any tab) and enumerates from
  there.

`channelRootURL` and `channelVideosURL` share a private helper `channelRootParts` (extracts the
identifier segments `@handle` or `channel|c|user/<name>`, without the tab), so the root is
reconstructed via `URLComponents.path` and **preserves a tracking query** `?si=…`.

The `maxPlaylistItems` cap goes up **200 → 1000** to cover entire channels without letting a
pathological channel of tens of thousands flood the queue/disk and trigger YouTube's rate limit.

## Consequences

- A channel without `/videos` now **downloads** (via the root); one with `/videos` keeps using that
  tab (more specific, prevents the root from mixing in shorts/streams depending on the channel).
- The fallback performs **two probes** (first `/videos`, then root) only in the channel-failure case;
  the happy path still uses one. The overhead is one extra `--flat-playlist`, which is cheap.
- It also applies to `/playlists`, `/featured`, etc. already redirected to `/videos` by N8: if that
  redirect yields no entries, the fallback to the root recovers them anyway.
- **Discarded** alternative: always go to the root (without trying `/videos`). The root of some
  channels with a videos tab returns the home/featured page, not the full list; `/videos` is more
  reliable when it exists, hence the order "try `/videos`, fall back to root".
- **Discarded** alternative: parse yt-dlp's stderr looking for "does not have a videos tab". Fragile
  (text that changes between versions); the "threw **or** 0 entries" criterion additionally covers the
  case where `/videos` resolves but comes back empty.

## Tests

- `PlaylistTests.channelRootURLStripsAnyTab`: the root strips any tab (`/videos`, `/streams`), leaves
  an already-bare root unchanged, preserves `?si=…`, and does not fabricate a root for a URL that is
  not a channel.
- `DownloadManagerConcurrencyTests.channelFallsBackToRootWhenVideosTabFails`: with a fake that fails
  the URL containing `/videos`, `fetchPlaylistOrChannel` falls back to the root and enumerates anyway.
- `DownloadManagerConcurrencyTests.nonChannelPlaylistDoesNotTriggerRootFallback`: a playlist URL that
  fails **propagates** the error (does not retry a root).
- `ConstantsDriftTests` / `PlaylistTests.playlistArgumentsAreFlatCappedAndSafe`: pin
  `maxPlaylistItems == 1000` and that `--playlist-end` uses the constant.

Sabotage: force `/videos` without fallback → the channel-without-tab test fails; retry the root for a
playlist → the non-channel test fails.

## Code

`Grabby/Models/YouTubeURL.swift` (`channelVideosURL`, `channelRootURL`, `channelRootParts`),
`Grabby/Services/DownloadManager.swift` (`fetchPlaylistOrChannel`), `Grabby/Models/Constants.swift`
(`maxPlaylistItems`). Sites that enumerate: `Grabby/Views/Composer.swift` (`analyze`,
`enqueuePlaylists`), `Grabby/ContentView.swift` (`downloadWholePlaylist`).
