# 0003 — No App Sandbox; Developer ID distribution + notarization

Status: Accepted (2026-06-13)

## Context

Grabby runs embedded binaries and writes its results to a downloads folder chosen by the user
(`~/Downloads` by default). The App Sandbox conflicts with both: it restricts running arbitrary
helpers and accessing paths outside the container. On top of that, the **App Store rejects** YouTube
downloaders.

## Decision

- **App Sandbox disabled** (no `com.apple.security.app-sandbox` key).
- **Hardened Runtime enabled** (required by notarization) with two exceptions in
  `Grabby/Grabby.entitlements`:
  - `com.apple.security.cs.disable-library-validation` — to load/run binaries signed by **other
    teams** (yt-dlp, ffmpeg, deno) instead of requiring the same Team ID.
  - `com.apple.security.cs.allow-unsigned-executable-memory` — the binaries that JIT
    (deno → V8; yt-dlp's PyInstaller bootloader) map W+X memory outside of `MAP_JIT`.
  - `com.apple.security.network.client` — network access.
- **Distribution outside the App Store** with **Developer ID** + **notarization** (`notarize.sh`).

## Consequences

- **−** The human manages notarization (developer account, `notarytool`, `stapler`).
- **−** `disable-library-validation` subjects the app to extra Gatekeeper checks.
- **Important:** the Hardened Runtime exceptions of the JIT binaries must live in **their own
  signature**, not just in the `.app`'s. `notarize.sh` signs each helper (inside-out) with
  `--options runtime --timestamp` and the helper entitlements.
- **App Store discarded:** it rejects this kind of app.
- **Sandbox + XPC helper discarded:** disproportionate complexity for personal use.

## Tests

No code test applies; it is covered by `notarize.sh`'s verification (`codesign --verify`, `spctl`,
`stapler validate`).

## Code

`Grabby/Grabby.entitlements` (app), `Scripts/helpers.entitlements` + `Scripts/sign-helpers.sh`
(re-signing of the JIT helpers on every local build — *Code Sign On Copy* does not apply per-binary
entitlements and the helpers would crash), `notarize.sh` (inside-out signing + notarization for
distribution).

> **Note (ADR-0015):** since the migration to the yt-dlp zipapp, the "other teams' helpers" that get
> signed are **deno** (JIT), **ffmpeg/ffprobe** (runtime only) and the **embedded Python tree** (the
> interpreter with `disable-library-validation`, its `.so`/`.dylib` files with runtime). The **yt-dlp
> zipapp is not signed** (it is a script run by that Python). `sign-helpers.sh` and `notarize.sh`
> already reflect this.
