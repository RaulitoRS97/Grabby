# 0020 — Album tag from the playlist/channel title (injected literal)

Status: Accepted (2026-06-17)

## Context

A user downloading a playlist as music wants each track's **`album`** tag set to the playlist name, so
the list shows up as one coherent album in Music/Apple Music. The canonical yt-dlp recipe is
`--parse-metadata "playlist_title:%(album)s"` with `--yes-playlist` — yt-dlp processes the whole list in
one run and knows `%(playlist_title)s` for every entry.

Grabby can't use that directly. It downloads each playlist/channel entry as a **standalone** job: the
job URL is the bare `watch?v=…` and the argv carries `--no-playlist` (one job = one video, so per-file
progress, the per-job sandbox/promote of ADR-0016, retry, cancel, and concurrency all work per file).
In that context yt-dlp has **no `%(playlist_title)s`** — it never sees the list. But Grabby *does* know
the title: it enumerated the list (`PlaylistMetadata`) to build the queue.

## Decision

Thread the enumerated list/channel title onto each entry's request and inject it as a **literal**
album when embedding metadata.

- `PlaylistMetadata.albumName` (real `title ?? channel ?? uploader`, never the "List" placeholder) is
  stamped onto every entry's `DownloadRequest.albumOverride` in `Composer.playlistItems`. It is
  persisted on `DownloadJob` so a retry reuses it.
- When `embedMetadata` is on and `albumOverride` is set, `downloadArguments` adds
  `--parse-metadata "=<title>=:=%(meta_album)s="` (`YTDLPService.albumParseMetadata`). `meta_album` maps
  to the embedded `album` tag and **overrides** any native album.

The escapes + sentinels are **verified against yt-dlp's `MetadataParserPP`/`FFmpegMetadataPP`** (and a
round-trip simulation of `to_action`/`field_to_template`/`format_to_regex`):
- the title is wrapped in **`=` sentinels on BOTH sides** — FROM `=<title>=`, TO `=%(meta_album)s=`
  (→ regex `\=(?P<meta_album>.+)\=`). The **leading** `=` forces a literal (yt-dlp's `field_to_template`
  turns a FROM made of only `[A-Za-z_]`, e.g. "Favorites", into an empty *field reference*). The
  **trailing** `=` guarantees the `FROM:TO` splitter colon is never preceded by a `\`, so a title
  **ending in a backslash** (e.g. "Mixtape\") can't make yt-dlp read the separator as escaped and abort
  the whole-list download. yt-dlp only un-escapes `\:` (never `\\`), so escaping the backslash itself
  does not round-trip — the trailing sentinel is the fix.
- `%`→`%%`: a literal percent inside an output template (the same escape as the `-P home:` path, N7).
- `:`→`\:`: the `FROM:TO` parser splits on the first **un**escaped colon.

## Consequences

- Playlists and channels downloaded with metadata embedding get `album = list title` on every track —
  the requested behaviour. Standalone videos are untouched: yt-dlp's own `album` (YouTube Music "Art
  Tracks") is still embedded by `--embed-metadata`, so the "when possible" case already worked.
- Forcing the album **overrides** a track's native album. That is intentional (a custom playlist should
  read as one album); a track from an official-album playlist will take the playlist's name instead of
  its studio album. Accepted — it matches the request and is consistent.
- **No toggle.** Always-on for list downloads (gated only by the existing "embed metadata" switch),
  following the same "don't add UI + state for a preference nobody flips" call as ADR-0018.
- **Discarded — download the whole list in one `--yes-playlist` invocation** (which would give
  `%(playlist_title)s` natively): rejected because it dissolves the one-job-per-video model that
  everything else relies on (per-file progress/sandbox/retry/cancel/concurrency). The injection keeps
  that model intact.
- **Discarded — `--ppa "ffmpeg:-metadata album=…"`**: yt-dlp space-splits the postprocessor-args value
  (breaks multi-word titles) and it targets a specific postprocessor by name (fragile). `--parse-metadata`
  is the supported, escape-able path.
- Only the `album` tag is set; track numbers from the playlist index were left out (would need the
  per-entry index threaded through) — a possible later addition.

## Tests

- `YTDLPArgumentsTests.albumOverrideEmitsParseMetadataValue`: a list request emits
  `--parse-metadata "=<title>:=%(meta_album)s"`.
- `YTDLPArgumentsTests.albumParseMetadataEscapesAndForcesLiteral`: `%`/`:` escaped, both `=` sentinels
  present, and a title ending in `\` round-trips. Sabotage: drop the leading `=` → a one-word title
  becomes an empty field; drop the trailing `=` → a backslash-terminated title breaks `FROM:TO`.
- `YTDLPArgumentsTests.noAlbumArgumentWithoutOverride` / `…WhenMetadataEmbeddingOff`: no
  `--parse-metadata` for a standalone download, an empty title, or when metadata embedding is off.
- `ComposerManagerStateTests.playlistItemsStampAlbumWithListTitle` / `playlistWithoutTitleStampsNoAlbum`:
  list entries carry the list title as `albumOverride`; a title-less list forces no album.

## Code

`Grabby/Services/YTDLPService.swift` (`albumParseMetadata`, the `--embed-metadata` block),
`Grabby/Models/DownloadRequest.swift` + `Grabby/Models/DownloadJob.swift` (`albumOverride`),
`Grabby/Models/PlaylistMetadata.swift` (`albumName`), `Grabby/Views/Composer.swift` (`playlistItems`).
