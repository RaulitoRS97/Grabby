# 0014 — Audio: copy the native codec instead of re-encoding; bitrate only on a real re-encode

Status: Accepted (2026-06-15)

## Context

YouTube serves audio as **Opus** (itag 251, ~128–160 kbps) or **AAC/M4A** (itag 140, ~128 kbps);
that is the quality ceiling of the source. The previous logic used the same `-f ba/b` selector
("best audio") for all 5 output formats and passed `--audio-quality` to everything that wasn't
lossless. An audit (verified by **running** yt-dlp and reading the actual ffmpeg command) revealed:

- **M4A**: since `ba/b` picks Opus (the best), requesting M4A forced `ffmpeg … -acodec aac -b:a 128k`,
  i.e. it **transcoded Opus→AAC** — a generational loss **and** a drop to 128k. The worst possible case.
- **Opus**: it already copied (`-acodec copy`); `--audio-quality` is **ignored** on a stream copy,
  yet the UI showed a bitrate selector that had no effect (misleading).
- **MP3**: always re-encodes (`libmp3lame -b:a <n>k`); there the bitrate **does** apply.
- **FLAC/WAV**: re-encode lossy→lossless (they wrap compressed audio; they inflate the size without
  gaining quality).

## Decision

1. **A per-format `formatSelector`** (in `DownloadRequest`), preferring the **native stream** of the
   target codec so yt-dlp **copies** without re-encoding:
   - Opus → `ba[acodec=opus]/ba/b`
   - M4A  → `ba[ext=m4a]/ba[acodec~='^(aac|mp4a)']/140/ba/b`
   - MP3/FLAC/WAV → `ba/b` (re-encoded/wrapped anyway)
   All of them end in `/ba/b` as a **fallback** for the rare video lacking the native codec.

2. **`--audio-quality` only when actually re-encoding** (= MP3). Opus/M4A copy (yt-dlp ignores the
   bitrate on a copy) and FLAC/WAV are lossless. Materialized in `AudioFormat.appliesBitrate`.

3. **Bitrate UI** (`FormatPicker`): enabled only for MP3 `[128,192,320]`; for Opus/M4A a label
   "Calidad original (copia sin recodificar)"; for FLAC/WAV the notice that they don't improve quality.

## Consequences

- **Known M4A trade-off**: YouTube's native AAC (itag 140) is ~128k, **lower bitrate** than native
  Opus (251, ~160k). So "M4A copy" yields fewer kbps than "Opus copy" — but **without the transcode
  loss** of before. It is strictly better than the previous opus→AAC@128. Rule of thumb for the user:
  maximum quality → Opus; Apple/QuickTime compatibility → M4A.
- **M4A and case (b)**: M4A can end up on two paths depending on the video — (a) a copy of native AAC,
  or (b) a fallback to an opus→AAC re-encode when there is no native AAC. yt-dlp decides the format
  **after** the argv is built, so there's no way to know at runtime which one happened. **Decision:**
  M4A **never** passes `--audio-quality`; in the very rare case (b), yt-dlp is left to use its
  **default re-encode bitrate**. Simpler than detecting the path, with no practical value lost.
- **Opus**: the real behavior (copy) does not change; what changes is that the UI stops lying with a
  bitrate that had no effect.
- **Discarded** alternative: detecting "target == source codec" in Swift to decide on a copy. yt-dlp
  **already** does exactly this in its `FFmpegExtractAudio` postprocessor; it's enough to feed it the
  correct native stream. Reimplementing it would be fragile and redundant.

## Note (2026-06-17) — Opus files are correct, but macOS can't display them

A user reported Opus downloads looking "erratic": no cover art and a wrong/longer duration. Investigated
empirically on the user's own 17-track album (NUEVAYoL, etc.):

- **The files are correct.** `ffprobe` shows every Opus duration matching its M4A twin within 0.1 s, and
  `mutagen-inspect` shows the embedded cover (`METADATA_BLOCK_PICTURE`) present on all 17. yt-dlp embeds
  the Opus cover via mutagen, not an MJPEG stream, so nothing is malformed.
- **macOS can't read the Ogg/Opus container.** `mdls` (Spotlight — the source Finder/Music/QuickTime
  use) returns `kMDItemDurationSeconds = (null)` for `.opus` and never indexes the cover; the same query
  on the `.m4a` returns the exact correct duration. macOS classifies `.opus` as `org.xiph.ogg-audio`,
  which it only half-supports. So Apple apps invent/blank the duration and show no cover — a **macOS
  limitation, not a Grabby or file bug** (the files play correctly in VLC, on Android, etc.).

Decision: keep Opus as-is (the file is right) and **warn in the picker**. When Opus is selected,
`FormatPicker` shows an orange caveat: macOS apps won't show its cover/duration → choose M4A for Apple
apps. Reinforces the "Apple/QuickTime → M4A" rule of thumb above without changing the download.

## Empirical verification (not inferred)

Real ffmpeg commands captured with `-v` on a short video:
- Opus `ba[acodec=opus]/ba/b` → `-vn -acodec copy` (copy).
- M4A `ba[ext=m4a]/…/ba/b` → itag 140 → `[ExtractAudio] Not converting audio … already in target
  format m4a` (copy).
- MP3 → `-vn -acodec libmp3lame -b:a 192.0k` (re-encode, the `-b:a` reflects the UI).
- Fallback: an impossible primary (`ba[acodec=zzz]/ba/b`) **falls through** to `/ba/b` and downloads
  (it doesn't abort).

## Tests

- `YTDLPArgumentsTests.audioFormatSelectorPrefersNativeCodec` — the `-f` of the **generated argv**
  carries the exact per-format selector (including the M4A string with its regex, verbatim as a single argv).
- `YTDLPArgumentsTests.onlyMp3CarriesAudioQuality` — MP3 carries `--audio-quality <bitrate>K`; Opus, M4A,
  FLAC and WAV do **not**.
- `AudioFormatTests.mp3ReencodeCarriesFormatAndBitrate` / `nativeCopyFormatsExtractWithoutBitrate` /
  `losslessFormatsOmitBitrate` — the same decision on the `postProcessingArguments` surface.
- Sabotage: revert M4A to `ba/b` → the selector test fails; pass `--audio-quality` to Opus/M4A → the
  matrix test fails.

## Code

`Grabby/Models/DownloadRequest.swift` (`formatSelector`, `postProcessingArguments`),
`Grabby/Models/Enums.swift` (`AudioFormat.appliesBitrate`), `Grabby/Views/FormatPicker.swift`
(`audioControls`).
