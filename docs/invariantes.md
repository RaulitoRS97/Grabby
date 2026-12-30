# Grabby invariants and effective constants

Source of truth for the **security/robustness defenses** and the **calibrated values**. See
`docs/documentacion.md` (calibrated-constant pattern and drift detection).

> The `archivo:línea` refs are resynced on every batch of changes (from highest to lowest line). Where
> it says `pendiente`, the code did not yet exist when the table was seeded.

## Table 1 — Security/robustness invariants

> Labeled **"do not remove without discussion"**.

| # | Invariant | Location (file) | ADR |
|---|-----------|-----------------|-----|
| I1 | The URL and any user input are passed to yt-dlp as **direct argv** via `Process`, **never** through a shell (`/bin/sh -c`). Prevents command injection. In addition, a **`--`** separator precedes the URL so that a string with a leading `-` is not interpreted as a yt-dlp **option** (e.g. `--exec`). | `Grabby/Services/YTDLPService.swift` | [0001](adr/0001-wrapper-binarios-externos.md) |
| I2 | **Path safety**: the download `-o` is **relative** inside a per-job sandbox (`-P home:`), so a title can't inject an absolute path or escape the destination; yt-dlp's default sanitization handles OS-illegal characters. Filenames are intentionally **not** `--restrict-filenames`'d — readable names (spaces/parens/accents) are kept. | `Grabby/Services/YTDLPService.swift` | [0016](adr/0016-intermedios-en-temporal-aislado.md) · [0018](adr/0018-readable-filenames.md) |
| I3 | All child processes are **terminated** in `applicationWillTerminate` (no zombies). The PID registry (`ChildProcessRegistry`) lets them be killed synchronously, **including descendants** (ffmpeg/deno) via `proc_listchildpids`, with identity verification by *start-time* (`signalIfSame`) so a recycled PID is not signaled, ensuring they do not survive the shutdown. Once teardown begins, the registry **refuses new children**, so a retry can't launch one after the snapshot. | `Grabby/GrabbyApp.swift` (AppDelegate) · `Grabby/Services/ProcessLineStream.swift` | [0001](adr/0001-wrapper-binarios-externos.md) |
| I4 | The yt-dlp asset downloaded by the updater (the **zipapp**, ADR-0015) is **verified against the published SHA256 checksum** **before** being marked active; an unverified asset is never activated. `fetch-binaries.sh` applies the same rule to what it puts in `Vendor/`: a wrong **or missing** checksum stops it. | `Grabby/Services/BinaryUpdater.swift` · `fetch-binaries.sh` | [0006](adr/0006-actualizador-ytdlp-checksum.md) · [0015](adr/0015-ytdlp-zipapp-python-embebido.md) |
| I5 | The downloaded asset is **validated as a yt-dlp zipapp** (shebang `#!` + ZIP magic) before use — rejecting a GitHub error page. (Previously: Mach-O of the one-file; ADR-0015.) | `Grabby/Services/BinaryUpdater.swift` | [0006](adr/0006-actualizador-ytdlp-checksum.md) · [0015](adr/0015-ytdlp-zipapp-python-embebido.md) |
| I6 | The SwiftData library lives in **Grabby's own file** (`Application Support/Grabby/Grabby.store`). The shared `default.store` is only ever **copied**, never opened in place nor deleted: opening it drops the tables of the other programs that use it, and theirs drop ours. | `Grabby/Services/LibraryStore.swift` | [0023](adr/0023-library-in-its-own-store-file.md) |
| I7 | The embedded Python writes its bytecode **outside the app bundle** (`PYTHONPYCACHEPREFIX`). Writing it inside modifies sealed files and invalidates the notarized signature on first use. | `Grabby/Services/BinaryLocator.swift` | [0015](adr/0015-ytdlp-zipapp-python-embebido.md) |
| I8 | A **live recording is never deleted**: while its sandbox is marked, nothing empties it without first saving what was recorded (`LiveRecording.rescue`/`clear`), and it stays there if it can't be moved out. Unlike any other download, it can't be repeated. | `Grabby/Services/LiveRecording.swift` · `Grabby/Services/YTDLPService.swift` · `Grabby/Services/DownloadManager.swift` | [0025](adr/0025-live-recordings-are-never-thrown-away.md) |
| I9 | ffmpeg **checks the HTTPS certificates** of what it downloads, against those of macOS (`SSL_CERT_FILE`). If a connection is refused, never turn the check off. | `Grabby/Services/BinaryLocator.swift` | [0025](adr/0025-live-recordings-are-never-thrown-away.md) |

## Table 2 — Effective constants

> Calibrated values the project assumes. The why/trade-off explains what happens when raising/lowering them.

| Constant (+ why/trade-off) | Value | archivo:línea |
|----------------------------|-------|---------------|
| `maxConcurrentDownloads` — hard cap on in-flight downloads. Each download additionally opens `concurrentFragments` connections, so the ceiling governs ~`max×fragments` sockets (≈24 at 6×4) plus those ffmpeg pipelines; 6 works well on a fast connection, going higher risks thrashing and YouTube rate-limiting. | 6 | `Grabby/Models/Constants.swift:21` |
| `defaultConcurrentDownloads` — default concurrency, conservative. | 1 | `Grabby/Models/Constants.swift:24` |
| `outputFilenameMaxTitleBytes` — APFS caps names at 255 bytes; leaves headroom for `[id]` and the extension. It is the `.200B` of the output template. | 200 | `Grabby/Models/Constants.swift:29` |
| `metadataFetchTimeoutSeconds` — balances waiting for YouTube vs hanging. | 30 | `Grabby/Models/Constants.swift:33` |
| `updateCheckIntervalDays` — how often a newer yt-dlp, and a newer Grabby (ADR-0026), are looked for. YouTube breaks every 2–6 weeks; checks without being aggressive. | 7 | `Grabby/Models/Constants.swift:37` |
| `audioBitratesKbps` / `defaultAudioBitrateKbps` — MP3 options / default. | [128, 192, 320] / 192 | `Grabby/Models/Constants.swift:40` / `:43` |
| `videoHeights` — resolutions offered in the quality picker, measured on the shorter side (ADR-0004). | [480, 720, 1080, 1440, 2160] | `Grabby/Models/Constants.swift:46` |
| `concurrentFragments` — DASH/HLS fragments downloaded in parallel per download (`-N`). More = faster but more connections/CPU. | 4 | `Grabby/Models/Constants.swift:51` |
| `fragmentRetries` — per-fragment retries for DASH/HLS (`--fragment-retries`); yt-dlp's default 10 aborts a whole multi-GB download on one flaky fragment. 50 rides out blips; not `infinite` (a dead fragment should fail cleanly). Goes with `--abort-on-unavailable-fragments`: yt-dlp's default skips the fragment and yields a gappy "completed" file (ADR-0016). | 50 | `Grabby/Models/Constants.swift:58` |
| `maxPlaylistItems` — cap on videos enumerated from a playlist/channel (`--playlist-end`); 1000 covers entire channels without flooding the queue/disk with a channel of tens of thousands. | 1000 | `Grabby/Models/Constants.swift:64` |
| `maxCapturedStderrBytes` — cap on stderr retained in memory per child process (read only for the error message). Prevents unbounded growth on long downloads; 64 KB covers the tail with the real error. | 65536 | `Grabby/Models/Constants.swift:70` |
| `teardownGraceMilliseconds` — grace period between SIGTERM and the escalation to SIGKILL on shutdown (I3). Blocks the main thread on exit; short = fast exit, high = cleaner shutdown. | 150 | `Grabby/Models/Constants.swift:75` |
| `cancelEscalationSeconds` — seconds between each level of the cancellation escalation (SIGINT→SIGTERM→SIGKILL). Bounds how long a yt-dlp that ignores signals holds the slot (a live recording gets `recordingStallSeconds` first); low = faster recovery, high = more cleanup headroom. | 5 | `Grabby/Models/Constants.swift:81` |
| `fileWatcherLatencySeconds` — FSEvents coalescing window for the download-folder watcher (ADR-0019); filesystem changes are batched before Grabby re-stats finished downloads, so emptying a folder triggers one re-scan, not one per file. Low = snappier but chattier, high = laggier "file missing" feedback. | 0.5 | `Grabby/Models/Constants.swift:88` |
| `maxAutomaticRetries` — automatic re-runs of a TRANSIENT download failure (403/429/dropped connection) before giving up (ADR-0021); each re-run re-extracts fresh stream URLs. 3 clears the common flaky case without hammering YouTube; permanent failures aren't retried. | 3 | `Grabby/Models/Constants.swift:95` |
| `automaticRetryBackoffSeconds` — base wait between automatic retries (ADR-0021); escalates as base × attempt (3/6/9 s). Short enough not to stall the queue long, long enough to let a 429 cool down. | 3 | `Grabby/Models/Constants.swift:100` |
| `botCheckMemorySeconds` — how long a YouTube bot check on this network is remembered, going straight to the embedded player (ADR-0022). Longer = fewer doomed requests from a distrusted address; shorter = full quality back sooner once the block lifts. | 1800 | `Grabby/Models/Constants.swift:106` |
| `networkFailuresBeforeHold` — YouTube downloads failing in a row because of the network (bot check, or 403/429/no connection after every retry) before the queue holds itself (ADR-0024). Lower = fewer lost videos but false stops from videos that merely can't be embedded; higher = more failures and requests before stopping. | 3 | `Grabby/Models/Constants.swift:112` |
| `recordingStallSeconds` — how long yt-dlp may go without writing while it finishes a stopped live recording before it is killed and the file saved as it is (ADR-0025). While it writes there is no limit; recording on doesn't count. Lower = a hung yt-dlp frees its slot sooner; higher = more patience with a slow external disk. | 60 | `Grabby/Models/Constants.swift:118` |
| `fullDiskBytes` — free space below which a failed download is put down to a full disk and holds the queue (ADR-0024). Lower = a disk that filled up and got a little back isn't recognised; higher = the disk gets the blame for other failures. | 100,000,000 | `Grabby/Models/Constants.swift:123` |
