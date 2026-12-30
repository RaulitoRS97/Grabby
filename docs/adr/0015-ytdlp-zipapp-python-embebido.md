# 0015 — yt-dlp as a zipapp + embedded Python (fast startup, still auto-updatable)

Status: Accepted (2026-06-15). Amends the **binary format** of yt-dlp relative to
[ADR-0006](0006-actualizador-ytdlp-checksum.md) (the updater and its invariants I4/I5 remain in
force, with I5 adapted).

## Context

The embedded yt-dlp was `yt-dlp_macos`, a **PyInstaller "one-file"** binary. Measured on the project's
machine, `yt-dlp --version` (doing nothing) took **~9 s (up to ~21 s cold)** to start, because on EVERY
launch it unpacks its entire Python runtime to a temp directory and macOS (Hardened Runtime) verifies
the signature of those libraries. Since Grabby launches one yt-dlp process per download, that startup
was the slow "Starting…" phase (the multi-fragment download afterwards is fast). For comparison: `deno`
(native, 81 MB) and `ffmpeg` (native, 61 MB) start in ~0.05 s; the slowness is **specific to the
PyInstaller packaging**, not the size.

Hard user constraint: yt-dlp **must be updatable without recompiling the app** (YouTube breaks it every
2-6 weeks; that's the reason for ADR-0006). So the piece downloaded by the updater also has to be fast.

## Decision

**Embed a relocatable Python once + use the yt-dlp zipapp.**

- **Embedded Python**: `python-build-standalone` (CPython 3.12 arm64, `install_only` variant), in
  `Vendor/python/`. Stable, almost never changes. Starts in ~0.4 s.
- **yt-dlp = the zipapp** (`yt-dlp`, ~3 MB, pure Python) in `Vendor/yt-dlp`. Its shebang
  `#!/usr/bin/env python3` resolves the embedded Python via PATH. **`YTDLPService` does not change**:
  `BinaryLocator` adds `python/bin` to the children's PATH (`pythonBinDirectories`) and yt-dlp is still
  treated as an executable.
- **Updater (ADR-0006)**: downloads the **zipapp** (`assetName = "yt-dlp"`, not `yt-dlp_macos`) — 3 MB
  instead of 35 — verifies its **checksum** from the same `SHA2-256SUMS` (**I4 intact**) and installs it
  in the Application Support override, which takes priority. The next download already runs the new,
  fast version, **without recompiling**. The embedded Python runs it all the same.
- **I5 adapted**: from "it's a Mach-O" to "it's a valid zipapp" (`looksLikeZipApp`: a `#!` shebang
  followed by the ZIP magic `PK\x03\x04`). Same role: reject a GitHub error page that doesn't throw an
  exception.

Measured (empirically, not inferred): zipapp + embedded Python starts in **0.38 s** (vs 9-21 s), and the
full chain works — yt-dlp solves the JS challenge with **deno** and ffmpeg extracts the audio.

## Consequences

- **~24× faster startup** per download; a channel batch stops paying ~9 s per song.
- **Size**: +67 MB for the Python tree (24 MB compressed) − 35 MB for the one-file = **+~32 MB** to the
  bundle.
- **Signing/notarization**: `Scripts/sign-helpers.sh` re-signs the interpreter with `helpers.entitlements`
  (the `disable-library-validation` that already existed for the PyInstaller Python lets it load its
  `.so`s); in Release it additionally signs every module/dylib (notarization requires all Mach-O
  hardened), in Debug it skips it for speed. The zipapp is **not** signed (it's a script, not Mach-O; its
  signature would live in an xattr that the Copy Files phase strips). It is run by the signed Python.
- **Split of duties**: the script (`fetch-binaries.sh`) and the code belong to the agent; **the Copy Files
  phase** (including the `Vendor/python` folder) and **notarization** (Apple credentials) belong to the
  human.
- Alternatives **discarded**: (a) **PyInstaller onedir** — faster than one-file, but yt-dlp doesn't
  publish onedir and the updater couldn't swap it → it would lose auto-updating; (b) **just notify /
  remove the updater** — the user requires updating without recompiling; (c) **zipapp + system Python** —
  macOS doesn't guarantee a usable `python3` when distributing.

## The zipapp is "bare": ffprobe + Python deps

The PyInstaller one-file **bundled** ffprobe-via-ffmpeg and yt-dlp's optional Python dependencies; the
zipapp **does not**. Without them, a download with embedding fails. That's why `fetch-binaries.sh` also:
- downloads **ffprobe** (separate zip from the same martin-riedl build as ffmpeg) — yt-dlp needs it for
  `--embed-thumbnail`/`--embed-metadata` (otherwise: *"ffprobe not found"*);
- installs into the embedded Python, via `pip`, yt-dlp's **"default"** set: **mutagen** (cover art —
  without it: *"module mutagen was not found"*), pycryptodomex, websockets, brotli, certifi, requests,
  urllib3.
The `.so`s of those packages (pycryptodomex, brotli) land under `python/` → signed by `sign-helpers.sh`.

## Risk to verify in distribution

Grabby (Hardened Runtime, notarized) runs the zipapp via shebang → `env python3` → embedded Python.
Validated in dev (unsigned). Still to be confirmed on a build **notarized on a clean machine**: if
Gatekeeper were to refuse running the zipapp-script, the fallback is to invoke Python explicitly
(`python3 <zipapp>`, `executableURL` = Python), which avoids running the script directly.

## Tests

`BinaryUpdaterTests`: `detectsZipAppFormat` (shebang+ZIP yes, error page no), `parsesChecksumForTheRightAsset`
(the asset is `yt-dlp`, not `yt-dlp_macos`/`.exe`), I4 (`rejectsChecksumMismatch`) and I5
(`rejectsNonExecutableEvenWhenChecksumMatches`) now over the zipapp. Sabotage: accept without checksum →
I4 fails; accept an error page (no shebang/ZIP) → I5 fails.

## Code

`Grabby/Services/BinaryUpdater.swift` (`assetName`, `looksLikeZipApp`), `Grabby/Services/BinaryLocator.swift`
(`pythonBinDirectories`, PATH), `fetch-binaries.sh` (zipapp + python-build-standalone),
`Scripts/sign-helpers.sh` (signing of the Python tree).

## Note (2026-12-28) — bytecode must stay out of the bundle

By default Python writes `.pyc` files next to its sources, i.e. inside the signed app. The shipped ones are
stale (copying resets the source timestamps), so the first yt-dlp launch rewrote ~400 sealed files and
`codesign`/`spctl` then rejected the notarized app. `BinaryLocator.childEnvironment` now sets
`PYTHONPYCACHEPREFIX` to `~/Library/Caches/com.raul.Grabby/pycache`. Discarded: `PYTHONDONTWRITEBYTECODE=1`,
which also protects the signature but recompiles on every launch (~1 s instead of ~0.5 s). Guarded by
`BinaryLocatorTests`.

## Note (2026-12-30) — only the part of Python that is used

`fetch-binaries.sh` now deletes, after installing the packages, what yt-dlp never uses: pip, Tcl/Tk and IDLE, the C
headers, the interpreter as a library and every `__pycache__` (invariant I7 puts the cache elsewhere). It goes from 95
to 46 MB. The commands that pip leaves in `bin/` also carried the full path of the folder of whoever built the app, up
to 1.0.2. **The rest of the standard library stays**, even what looks unused: a future yt-dlp, which users install
without a new Grabby, may import it.
