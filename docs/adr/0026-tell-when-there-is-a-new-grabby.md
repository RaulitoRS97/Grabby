# 0026 — Grabby tells when there is a new version, but doesn't install it

Status: Accepted (2026-12-30)

## Context

The in-app updater ([0006](0006-actualizador-ytdlp-checksum.md)) replaces yt-dlp alone. Everything else arrives only
with a new Grabby, and nobody was told that there was one: 1.0.1 fixed downloads that no longer worked in 1.0, and
1.0.2 live streams that couldn't be recorded, while whoever had the previous one kept the fault without knowing.

## Decision

- `AppUpdateChecker` asks GitHub for the tag of the latest release every `updateCheckIntervalDays`, at launch or when
  Grabby comes to the front, and compares it as numbers with `CFBundleShortVersionString`. If it is newer, a toolbar
  button opens the download page.
- **While a version waits, the date of the check isn't saved**, so every launch shows the button until the user
  updates. The yt-dlp check does the same now: its button used to vanish with the first launch.
- It has a date of its own. With a shared one, a yt-dlp update done by hand would delay this notice for a week.
- Only a **newer** version counts, not a different one: a build under test is ahead of the published one.

## Consequences

- One more anonymous request a week to a site that Grabby already asks; one per launch while a version waits.
- Copies up to 1.0.2 can't be told.
- Releases must be tagged `vX.Y.Z` with the same number as the app.
- **Discarded — installing it (Sparkle or similar)**: it needs another signing key to look after, a feed to publish
  and a helper that replaces the app, to save dragging an icon a few times a year.

## Tests

`AppUpdateCheckerTests`, `YTDLPUpdateCheckerTests`. Sabotage: see `docs/pruebas.md`.

## Code

`Grabby/Services/AppUpdateChecker.swift`, `Grabby/Services/YTDLPUpdateChecker.swift`, `Grabby/GrabbyApp.swift`,
`Grabby/ContentView.swift` (toolbar).
