//
//  Constants.swift
//  Grabby
//
//  Calibrated constants — the source of truth is docs/invariantes.md (Tabla 2).
//  Each value encodes a decision; the docstring states the trade-off of raising/lowering it.
//  Never inline these as literals (see docs/documentacion.md, "constante calibrada").
//

import Foundation

/// Project-wide calibrated constants. Mirrored in docs/invariantes.md (Tabla 2) and pinned by
/// `ConstantsDriftTests`.
nonisolated enum Constants {

    /// Hard cap on simultaneous downloads. Each download also opens `concurrentFragments` parallel
    /// connections, so the ceiling governs ~`maxConcurrentDownloads × concurrentFragments` sockets
    /// (≈24 at 6×4) plus that many ffmpeg muxing pipelines. 6 suits a fast link; raising it further
    /// risks thrashing a slow disk/link and YouTube rate-limiting. The user-facing concurrency setting
    /// is clamped to `1...maxConcurrentDownloads`.
    static let maxConcurrentDownloads = 6

    /// Default concurrency — conservative (one at a time). The user may raise it up to the cap.
    static let defaultConcurrentDownloads = 1

    /// Maximum title length, in **bytes**, inside the output filename. APFS caps a filename at 255
    /// bytes; 200 leaves room for `" [id].ext"`. Materializes as the `.200B` modifier in yt-dlp's
    /// `-o` template. Bytes (not characters) because a multibyte title could otherwise exceed 255.
    static let outputFilenameMaxTitleBytes = 200

    /// Seconds to wait for a yt-dlp metadata probe before giving up. Balances slow YouTube
    /// responses against hanging the UI indefinitely.
    static let metadataFetchTimeoutSeconds: TimeInterval = 30

    /// Days between automatic checks for a newer yt-dlp, and for a newer Grabby (ADR-0026). YouTube breaks
    /// yt-dlp every 2–6 weeks; weekly keeps it current without hammering the GitHub API.
    static let updateCheckIntervalDays = 7

    /// MP3 bitrate options offered in the UI (kbps).
    static let audioBitratesKbps = [128, 192, 320]

    /// Default MP3 bitrate (kbps) — transparent enough for most listening, half the size of 320.
    static let defaultAudioBitrateKbps = 192

    /// Video resolutions offered in the quality picker (px of the shorter side, ADR-0004).
    static let videoHeights = [480, 720, 1080, 1440, 2160]

    /// Fragments downloaded concurrently per download for DASH/HLS streams (yt-dlp `-N`). Higher is
    /// faster on fragmented streams but opens more connections and uses more CPU; 4 is a good balance
    /// for a single download alongside the `maxConcurrentDownloads` job cap.
    static let concurrentFragments = 4

    /// Per-fragment download retries for DASH/HLS streams (yt-dlp `--fragment-retries`). yt-dlp's default
    /// is 10; on a flaky non-mainstream HLS source a single transient fragment failure aborts the whole
    /// (often multi-GB) download. 50 rides out those blips. Deliberately NOT `infinite`: a permanently-dead
    /// fragment should fail the job cleanly (so it can be retried/abandoned) rather than hang forever. Goes
    /// with `--abort-on-unavailable-fragments`: by default yt-dlp skips the fragment and delivers a gappy file.
    static let fragmentRetries = 50

    /// Maximum number of items enumerated from a playlist/channel (yt-dlp `--playlist-end`). 1000
    /// covers entire channels while still capping a pathological channel of tens of thousands from
    /// flooding the queue/disk and tripping YouTube rate limits. Raise further only if you routinely
    /// grab enormous channels.
    static let maxPlaylistItems = 1000

    /// Upper bound (bytes) on captured stderr kept in memory per child process. stderr is only read
    /// to build the human error message on failure, so we retain just the most recent slice; a long,
    /// chatty download would otherwise grow memory unboundedly. 64 KB comfortably holds the tail that
    /// carries the actual error.
    static let maxCapturedStderrBytes = 64 * 1024

    /// Grace period (ms) between SIGTERM and the SIGKILL escalation at app-quit teardown. Lets a
    /// well-behaved yt-dlp/ffmpeg exit cleanly, then force-kills any straggler so none outlives Grabby
    /// (I3). Blocks the main thread at quit, so keep it short; higher = cleaner shutdown but slower quit.
    static let teardownGraceMilliseconds = 150

    /// Seconds between each tier of the cancel escalation: SIGINT → (this) → SIGTERM → (this) →
    /// SIGKILL. yt-dlp normally exits on SIGINT (cleaning up partial files); if it ignores SIGINT and
    /// SIGTERM, the slot is freed within ~2× this interval when the child is force-killed (a live recording gets
    /// `recordingStallSeconds` first). Lower = snappier recovery, higher = more cleanup time before each escalation.
    static let cancelEscalationSeconds = 5

    /// FSEvents coalescing latency (seconds) for the download-folder watcher (`FolderWatcher`, ADR-0019).
    /// Filesystem changes are batched within this window before Grabby re-checks which finished
    /// downloads still exist on disk, so emptying a folder triggers a single re-scan instead of one per
    /// file. Small enough to feel instant; large enough to debounce a burst. Lower = snappier but
    /// chattier re-scans, higher = laggier "file missing" feedback.
    static let fileWatcherLatencySeconds: CFTimeInterval = 0.5

    /// How many times Grabby automatically re-runs a download that failed with a TRANSIENT error
    /// (YouTube 403/429, a dropped connection) before giving up (ADR-0021). Each re-run re-extracts
    /// fresh stream URLs, which is what clears these — the same thing the user does by hitting Retry.
    /// 3 covers the common flaky case without hammering YouTube (which would invite more rate-limiting);
    /// permanent failures (private/DRM/unavailable) are never retried.
    static let maxAutomaticRetries = 3

    /// Base wait (seconds) between automatic retries (ADR-0021); the delay escalates as base × attempt,
    /// so repeated rate-limiting gets progressively more breathing room. Short enough not to stall the
    /// queue for long, long enough to let a 429 cool down.
    static let automaticRetryBackoffSeconds = 3

    /// How long (seconds) Grabby remembers that YouTube bot-checked this network and goes straight to
    /// the embedded player (ADR-0022). Without the memory every item of a playlist would first send a
    /// request that is known to fail, from an address YouTube already distrusts. Longer = fewer doomed
    /// requests; shorter = back to full quality (above 1080p, native Opus) sooner once the block lifts.
    static let botCheckMemorySeconds = 1800

    /// How many YouTube downloads in a row may fail because of the NETWORK (bot check, 403/429 or no
    /// connection after every retry) before the queue holds itself (ADR-0024). One is not enough: on a
    /// blocked network, a video that merely can't be embedded fails with the same message while the rest
    /// download fine. Lower = fewer lost videos but false stops; higher = more failures before stopping.
    static let networkFailuresBeforeHold = 3

    /// How long (seconds) yt-dlp may go without writing while it finishes a stopped live recording before Grabby
    /// gives up on it and saves the file as it is (ADR-0025). While it writes there is no limit: finishing several
    /// hours of video takes minutes. Lower = a hung yt-dlp frees its slot sooner; higher = more patience with
    /// a slow or sleeping external disk.
    static let recordingStallSeconds = 60

    /// Free space (bytes) below which a failed download is put down to the disk (ADR-0024). yt-dlp doesn't always
    /// say so: when ffmpeg runs out of space, it only reports that the conversion failed. Lower = a disk that
    /// filled up and got a little back isn't recognised; higher = the disk gets the blame for other failures.
    static let fullDiskBytes = 100_000_000
}
