# 0006 — yt-dlp override in Application Support + checksum-verified updater

Status: Accepted (2026-06-13)

## Context

YouTube breaks yt-dlp every 2–6 weeks; the binary embedded in the bundle **goes stale**. Recompiling
and re-notarizing the app for every yt-dlp release is not reasonable for personal use.

## Decision

- **Layered resolution** of the yt-dlp binary (`resolvedYTDLPURL`): first an **override** at
  `~/Library/Application Support/Grabby/bin/yt-dlp` if it exists; otherwise the one embedded in the
  bundle.
- **In-app updater** (`BinaryUpdater`): queries the GitHub releases API, and if a newer version is
  available it downloads `yt-dlp_macos` and the `SHA2-256SUMS` file, **verifies the SHA256** against
  the corresponding line, and validates that the binary is a Mach-O executable **before** activating
  it in Application Support. Atomic replacement.

## Consequences

- **+** The app keeps working without recompiling: the user clicks "Actualizar yt-dlp".
- **−** Cost of managing version and verification; additional network surface.
- The override coexists with the embedded binary (which serves as a *fallback* and as the factory
  version).

## Tests

`GrabbyTests` — guardians for invariants **I4** (checksum verified before activation) and **I5**
(executable validation) — see `docs/invariantes.md`.

## Code

`Grabby/Services/YTDLPService.swift` (`resolvedYTDLPURL`), `Grabby/Services/BinaryUpdater.swift`,
`Grabby/Services/YTDLPUpdateChecker.swift`.

## Note (2026-06-14) — Automatic weekly check

`BinaryUpdater` required opening Settings to find out that a new version was available. We add
`YTDLPUpdateChecker` (@MainActor @Observable): at launch, if `updateCheckIntervalDays` have elapsed
since `lastUpdateCheck`, it checks in the background whether a new version exists and lights up an
**indicator in the toolbar** of the main window (which *deep-links* to Settings → yt-dlp). The
**check ≠ install** separation is deliberate: the version check is read-only and does not need a
checksum, but **activating** the binary does — that is why downloading/verifying/installing remains
the user's explicit action in Settings, and **I4/I5 never run in the background**. The
`lastUpdateCheck` stamp is only updated after a successful check (a network failure retries on the
next launch, rather than waiting another week).

## Note (2026-12-29) — the override only wins while it is newer

Preferring Application Support **always** meant that whoever had updated yt-dlp once kept that copy after
installing a newer Grabby, however old it had become. The same order also applied to deno, ffmpeg and Python,
which nothing updates there. Now everything comes from the app, and the updater's yt-dlp goes first only while
its version is higher; Application Support remains as a last resort. The version is read from inside the
zipapp (`YTDLPVersion`, under 1 ms) because running `--version` takes about half a second and the answer is
needed on every launch. If it can't be read, the updater's copy wins, so a future change in yt-dlp's
packaging can't disable updates.
**Discarded — deleting the old copy when the app is updated**: it isn't needed, and it would leave whoever
goes back to an older Grabby without it.

## Note (2026-12-30) — the indicator stays until the update is installed

The stamp was also saved when the check found an update. As the indicator lives in memory, it was gone on the next
launch and didn't return for a week. Now an update that waits leaves the stamp alone, like a failed check: each launch
asks again. An update found from Settings clears the stamp, for the same reason. The check also runs when Grabby comes
to the front, for whoever leaves it open for weeks.
