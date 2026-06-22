# 0005 — Progress parsing with `--progress-template`

Status: Accepted (2026-06-13)

## Context

We need to show real-time progress (%, speed, ETA). yt-dlp's **normal output** (the ANSI progress
bar) changes between versions and mixes `\r`, colors, and human-oriented fields: parsing it with a
regex is brittle and breaks on every update (and the in-app updater,
[0006](0006-actualizador-ytdlp-checksum.md), pulls in new versions constantly).

## Decision

Ask yt-dlp for a **fixed progress format defined by us** via `--progress-template`, emitted line by
line (`--newline`, `--color never`). Each line carries our own **marker** plus the **raw** fields
(not the localized `_str` ones, which are sometimes `N/A`):

```
--progress-template "download:[GRABBY]|%(progress.status)s|%(progress.downloaded_bytes)d|%(progress.total_bytes)d|%(progress.total_bytes_estimate)d|%(progress.speed)f|%(progress.eta)d"
```

The parser only looks at lines starting with `[GRABBY]|`, splits on the `|` character, and derives the
state: `status == "finished"` → `[DONE]` (completion milestone); everything else → `[PROG]`. When
`total_bytes` comes through as `NA`, `total_bytes_estimate` is used.

## Consequences

- **+** Robust against version changes: we fix the format ourselves, so it doesn't depend on the
  human-facing bar.
- **−** Coupled to the format we define: if the template changes, the parser (and its guardian test)
  must change too. That's why the parser is a pure, testable function.

## Tests

`GrabbyTests` — parser guardian: a canonical `[GRABBY]` line produces the expected `DownloadProgress`;
sabotage (changing the separator or the marker) → it trips.

## Code

`Grabby/Services/YTDLPService.swift` (template + `parseProgressLine`).
