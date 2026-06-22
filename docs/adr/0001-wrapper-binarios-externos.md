# 0001 — Wrapping external binaries instead of reimplementing extraction

Status: Accepted (2026-06-13)

## Context

Grabby downloads video/audio from YouTube. YouTube deliberately obfuscates and rotates its streams:
it is a cat-and-mouse game that changes every few weeks. Reimplementing extraction (signature/`nsig`
resolution, player parsing, DASH/HLS formats, muxing) is a permanent maintenance cost.

## Decision

Grabby is a **wrapper** over three mature external binaries, embedded in the bundle:
- **yt-dlp** — extraction and downloading.
- **ffmpeg** — muxing and transcoding (MP3).
- **deno** — JS runtime (see [0002](0002-deno-runtime-js-embebido.md)).

The app builds arguments and launches processes; it never touches the YouTube protocol.

## Consequences

- **+** Robustness "for free": when YouTube breaks something, yt-dlp fixes it, not us (and the in-app
  updater, [0006](0006-actualizador-ytdlp-checksum.md), pulls it in without recompiling).
- **−** Larger bundle size (~150 MB of binaries) and a dependency on updating yt-dlp.
- **Rejected:** reimplementing extraction in Swift (endless maintenance); Swift YouTube libraries
  (abandoned, break, and nobody fixes them).

### Note — choice of static arm64 ffmpeg

We use a **static arm64** ffmpeg build from `ffmpeg.martin-riedl.de` (signed and notarized).
- **Rejected evermeet.cx:** it only publishes Intel (x86_64); it would run under Rosetta, or not at all.
- **Rejected Homebrew ffmpeg:** dynamically linked against dylibs in `/opt/homebrew`; not portable
  inside a `.app`.
- The static build has no external dependencies and is native arm64. `fetch-binaries.sh` verifies the
  published SHA256 and that the binary is `arm64` (`file`).

## Tests

- Invariant **I1** (no shell) and **I2** (`--restrict-filenames`) — see `docs/invariantes.md`.

## Code

`fetch-binaries.sh`, `Grabby/Services/YTDLPService.swift`.
