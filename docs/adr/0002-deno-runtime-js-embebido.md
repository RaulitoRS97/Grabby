# 0002 — Deno as embedded JS runtime

Status: Accepted (2026-06-13)

## Context

As of **yt-dlp 2025.11.12**, full YouTube extraction requires an **external JavaScript runtime** to
solve the JS *challenges* (`nsig` signatures). The EJS scripts already ship inside the `yt-dlp_macos`
executable, but the JS runtime does **not**. yt-dlp autodetects runtimes on the `PATH` by priority
order: `deno`, `node`, `quickjs`, `bun`; **only `deno` is enabled by default**. Without a runtime,
yt-dlp warns "No supported JavaScript runtime could be found", formats are missing, and YouTube may
flag the request as a bot.

## Decision

Embed **Deno** as a third binary and expose it to yt-dlp. The app **injects the binaries folder into
the `PATH`** of the child `Process` environment, so that yt-dlp autodetects `deno` (and `ffmpeg`)
without absolute paths. Verified empirically: with `Vendor/` on the `PATH`, YouTube metadata
extraction works.

## Consequences

- **−** Third embedded binary (~85 MB) and therefore a larger bundle size.
- **−** Deno (V8 engine) uses JIT: signing it requires `com.apple.security.cs.allow-unsigned-executable-memory`
  (see [0003](0003-sin-sandbox-developer-id.md)).
- **Rejected the system Deno:** not portable (may not be installed / incompatible version).
- **Rejected Node:** heavier and less isolated.
- **Rejected the `ytdlp-jsc` plugin with QuickJS:** more of a hassle to package and sign.

## Tests

Runtime coverage: the `fetch-binaries.sh` *smoke test* runs yt-dlp with `Vendor/` on the `PATH`.

## Code

`fetch-binaries.sh`, `Grabby/Services/YTDLPService.swift` (building the environment `PATH`).
