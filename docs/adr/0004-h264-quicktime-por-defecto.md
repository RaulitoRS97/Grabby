# 0004 — H.264/QuickTime by default, with a toggle for 4K

Status: Accepted (2026-06-13)

## Context

QuickTime Player (and many Apple apps: Photos, Final Cut, Messages) **does not play AV1 or VP9**
natively. YouTube increasingly serves AV1/VP9, and the higher resolutions (1440p, 2160p/4K) often
exist **only** in AV1/VP9: forcing H.264 (`avc1`) caps the maximum downloadable resolution (4K in
H.264 is rare).

Verified empirically with a 4K video: `avc1` tops out at 1080p; 1440p and 2160p are only available
in VP9/AV1.

## Decision

By default we download **H.264 (`avc1`) + m4a audio, muxed to MP4** → plays in QuickTime without
friction. The UI exposes a **"Allow 4K (AV1/VP9)" toggle** that switches the selector to "best
quality" with no codec filter.

- Compat (default): `-f "bv*[vcodec^=avc1]+ba[ext=m4a]/b[ext=mp4]/b" -S "vcodec:h264,res,acodec:m4a"`.
- 4K/AV1: `-f "bv*+ba/b" -S "res,fps,vcodec,hdr,acodec"`.

## Consequences

- **Compatibility vs. resolution trade-off**, exposed explicitly as a toggle instead of decided
  on the user's behalf.
- With the toggle on, the resulting MP4 may not open in QuickTime (unsupported codec); this is an
  informed choice by the user.

## Tests

The format selector is built in a pure, testable function in `YTDLPService`/`DownloadRequest`.

## Code

`Grabby/Models/DownloadRequest.swift` (or equivalent), `Grabby/Services/YTDLPService.swift`.
