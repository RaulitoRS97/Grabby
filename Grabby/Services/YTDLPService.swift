//
//  YTDLPService.swift
//  Grabby
//
//  Actor that owns every interaction with the yt-dlp child process. Process/Pipe are non-Sendable,
//  so all process handling is isolated here; the streams it vends emit only Sendable types.
//
//  Invariants enforced here:
//   - I1: arguments are built as a `[String]` argv and handed straight to `Process` — never a shell
//         string. The user's URL travels as one literal element.
//   - I2: path safety — the download `-o` is RELATIVE inside a per-job sandbox (ADR-0016), so a title
//         can't inject an absolute path or escape the destination. Filenames are intentionally NOT
//         `--restrict-filenames`'d, so they stay readable (spaces/parens/accents) — ADR-0018.
//
//  The pure helpers (argument building, progress parsing) are `nonisolated static` so they run off
//  the actor and are unit-testable without an instance.
//

import Foundation

// MARK: - Protocol

/// The surface DownloadManager depends on (so it can be faked in tests).
protocol YTDLPServicing: Sendable {
    func fetchMetadata(url: String) async throws -> VideoMetadata
    func fetchPlaylist(url: String) async throws -> PlaylistMetadata
    /// `skipSponsorBlock` drops the SponsorBlock arguments for this run, used by the manager's
    /// retry when the SponsorBlock API is unreachable (graceful degrade).
    func download(_ request: DownloadRequest, jobID: UUID, skipSponsorBlock: Bool) async -> AsyncThrowingStream<DownloadEvent, Error>
    func cancel(jobID: UUID) async
    func terminateAll() async
    /// App-wide yt-dlp options (rate limit, SponsorBlock) prepended to every invocation.
    func setGlobalArguments(_ arguments: [String]) async
}

// MARK: - Errors

/// User-facing errors. The human messages live here; Phase 5 extends the mapping from yt-dlp stderr.
nonisolated enum YTDLPError: LocalizedError, Sendable, Equatable {
    case binariesMissing
    case metadataTimeout
    case metadataUnavailable
    case metadataDecodingFailed(String)
    /// A metadata/playlist probe that exited non-zero with a human-readable yt-dlp message — kept
    /// distinct from `downloadFailed` so code can tell a metadata failure from a download failure (L5).
    case metadataFailed(String)
    /// The download itself succeeded but the SponsorBlock post-processor couldn't reach its API, which
    /// yt-dlp treats as fatal. Distinct case so the manager can retry once WITHOUT SponsorBlock instead
    /// of failing the whole download over an optional, externally-dependent enhancement.
    case sponsorBlockUnavailable
    /// A download that failed with a TRANSIENT error (YouTube 403/429, dropped connection) — distinct
    /// case so the manager can re-run it automatically a few times (a fresh extraction usually clears
    /// it) before surfacing this message (ADR-0021).
    case transientDownloadError(String)
    /// YouTube answered "Sign in to confirm you're not a bot": it distrusts the user's NETWORK, not the
    /// video. Distinct case so the service can try the other player client before giving up (ADR-0022).
    case botCheck
    /// YouTube cut the whole session off for up to an hour (too many videos). Distinct case so the
    /// manager keeps the job and stops the queue instead of failing every video in it (ADR-0024).
    case rateLimited
    /// YouTube refused a subtitle, which yt-dlp makes fatal before even fetching the video. Distinct case so the
    /// manager can go on without it (ADR-0027).
    case subtitlesUnavailable
    /// The downloads folder can't be written: its disk isn't connected, or there is no permission. Like a full
    /// disk, it isn't about this video, so the manager stops the queue (ADR-0024).
    case destinationUnavailable
    case diskFull
    case downloadFailed(String)

    var errorDescription: String? {
        switch self {
        case .binariesMissing:
            return String(localized: "Grabby couldn't find its yt-dlp helper. Reinstall the app or run fetch-binaries.sh.")
        case .metadataTimeout:
            return String(localized: "Timed out reading the video info. Check your connection and try again.")
        case .metadataUnavailable:
            return String(localized: "No info came back for that URL. Make sure it points to a single video.")
        case .metadataDecodingFailed(let detail):
            return String(localized: "Couldn't read the video info (\(detail)).")
        case .metadataFailed(let detail):
            return detail
        case .sponsorBlockUnavailable:
            return String(localized: "Couldn't reach the SponsorBlock API; the download continued without removing sponsors.")
        case .botCheck:
            return ErrorMessages.botCheck
        case .rateLimited:
            return ErrorMessages.rateLimited
        case .subtitlesUnavailable:
            return String(localized: "The download failed.")
        case .destinationUnavailable:
            return String(localized: "Grabby can't write to the downloads folder. If it's on an external disk, connect it.")
        case .diskFull:
            return String(localized: "There's no space left on the disk of the downloads folder. Free up some space.")
        case .transientDownloadError(let detail), .downloadFailed(let detail):
            return detail
        }
    }
}

nonisolated extension YTDLPError {
    /// Whether a run with a different YouTube client could turn out differently. Not for a timeout or a
    /// missing binary, a problem with the folder, nor for the errors the manager already re-runs by itself.
    var mayBeClientSpecific: Bool {
        switch self {
        case .botCheck, .metadataFailed, .metadataUnavailable, .downloadFailed: return true
        case .binariesMissing, .metadataTimeout, .metadataDecodingFailed, .sponsorBlockUnavailable,
             .transientDownloadError, .rateLimited, .subtitlesUnavailable, .destinationUnavailable,
             .diskFull: return false
        }
    }

    /// Whether losing the network or filling the disk mid-download can surface as this error. Wider than the
    /// transient one: yt-dlp words either of them differently at each stage.
    var mayHaveAnotherCause: Bool {
        switch self {
        case .transientDownloadError, .downloadFailed: return true
        default: return false
        }
    }

    /// Whether the failure may be about the network rather than about the video, so that several in a
    /// row mean the rest of the queue would fail too (ADR-0024).
    var mayAffectWholeQueue: Bool {
        switch self {
        case .botCheck, .rateLimited, .transientDownloadError: return true
        case .binariesMissing, .metadataTimeout, .metadataUnavailable, .metadataDecodingFailed,
             .metadataFailed, .sponsorBlockUnavailable, .subtitlesUnavailable, .destinationUnavailable,
             .diskFull, .downloadFailed: return false
        }
    }

    /// Whether it is about the folder of the download, and not about the rest of the queue if it goes elsewhere.
    var isAboutTheFolder: Bool { self == .destinationUnavailable || self == .diskFull }

    /// Whether every other video would fail too, for sure: one is enough to stop the queue (ADR-0024).
    var stopsTheQueue: Bool {
        switch self {
        case .rateLimited, .destinationUnavailable, .diskFull: return true
        default: return false
        }
    }
}

// MARK: - Service

actor YTDLPService: YTDLPServicing {

    private let locator: BinaryLocator
    /// Running downloads, keyed by job id, so they can be cancelled or torn down on quit (I3).
    private var running: [UUID: ProcessLineStream] = [:]
    /// In-flight metadata/playlist probes, so `terminateAll` stops them too (I3). They're normally
    /// short-lived (drained then cancelled), but tracking makes teardown cover them as well.
    private var probes: [UUID: ProcessLineStream] = [:]
    /// App-wide options (rate limit, SponsorBlock) prepended to every yt-dlp call.
    private var globalArguments: [String] = []
    /// Downloads between the call to `download` and the end of their Task. Wider than `running`, which
    /// has no entry before the first launch nor between two attempts (ADR-0022).
    private var openDownloads: Set<UUID> = []
    /// Open downloads asked to stop, so a cancel landing between two attempts prevents the next launch.
    private var stopRequested: Set<UUID> = []
    /// Open downloads whose finished file had to stay in the sandbox (promoting it failed). The sandbox
    /// then holds the only copy and must survive every outcome, a late cancel included.
    private var strandedInSandbox: Set<UUID> = []
    /// Open downloads that already produced a file: running yt-dlp again would duplicate it.
    private var producedFile: Set<UUID> = []
    /// Open downloads whose live recording is under way or being finished. The marker in the sandbox outlives
    /// that when the recording couldn't be moved out.
    private var recording: Set<UUID> = []
    /// Where each open download works.
    private var sandboxes: [UUID: URL] = [:]
    /// While in the future, YouTube is assumed to still be bot-checking this network, so the embedded
    /// player goes first (ADR-0022).
    private var botCheckedUntil: ContinuousClock.Instant?
    private let botCheckMemory: Duration
    /// How long a stopped live recording may go without writing anything before it is considered hung.
    private let recordingStall: Duration
    /// Injectable so tests can simulate the app's teardown.
    private let registry: ChildProcessRegistry
    /// With less free space than this, a failure is put down to the disk. Injectable: tests can't fill one.
    private let fullDiskBytes: Int

    init(locator: BinaryLocator = .standard(),
         botCheckMemory: Duration = .seconds(Constants.botCheckMemorySeconds),
         recordingStall: Duration = .seconds(Constants.recordingStallSeconds),
         registry: ChildProcessRegistry = .shared,
         fullDiskBytes: Int = Constants.fullDiskBytes) {
        self.locator = locator
        self.botCheckMemory = botCheckMemory
        self.recordingStall = recordingStall
        self.registry = registry
        self.fullDiskBytes = fullDiskBytes
    }

    func setGlobalArguments(_ arguments: [String]) {
        globalArguments = arguments
    }

    // MARK: Argument building (pure, testable)

    /// Marker prefix for our machine-readable progress lines (ADR-0005).
    nonisolated static let progressLinePrefix = "[GRABBY]|"
    /// Marker prefix for the produced-file path line (`--print after_move:`).
    nonisolated static let producedFileMarker = "[GRABBYFILE]"
    /// Marker prefix for the line that says whether this is a live stream, and its file (`--print before_dl:`).
    nonisolated static let liveMarker = "[GRABBYLIVE]"
    /// Fixed-format progress template. Raw numeric fields (not the localized `_str` ones, which can
    /// be `N/A`); `--progress` forces it to emit even under `--print`'s implied `--quiet`.
    nonisolated static let progressTemplate =
        "download:[GRABBY]|%(progress.status)s|%(progress.downloaded_bytes)d|"
        + "%(progress.total_bytes)d|%(progress.total_bytes_estimate)d|"
        + "%(progress.speed)f|%(progress.eta)d"

    /// Arguments for a metadata probe (`-J`). The URL is the final, single argv element (I1), behind a
    /// `--` end-of-options marker so a URL starting with `-` can't be parsed as a yt-dlp option (N3).
    nonisolated static func metadataArguments(url: String, client: PlayerClient = .standard) -> [String] {
        ["--ignore-config", "--no-playlist", "--no-warnings"] + client.arguments + ["-J", "--", url]
    }

    /// Arguments to enumerate a playlist/channel cheaply (flat, capped). URL is the last argv (I1),
    /// behind `--` so a leading-dash URL isn't treated as an option (N3).
    nonisolated static func playlistArguments(url: String) -> [String] {
        ["--ignore-config", "--flat-playlist", "--no-warnings",
         "--playlist-end", "\(Constants.maxPlaylistItems)", "-J", "--", url]
    }

    /// Per-download SANDBOX directory: yt-dlp writes EVERYTHING here (intermediates AND the finished
    /// file) via `-P home:`, a hidden subdir of the destination on the SAME volume. Grabby then
    /// promotes the finished file out to the real destination and removes this whole dir on every
    /// outcome — so the user's folder only ever sees completed files and a failed/cancelled download
    /// (even a merge that fails, which yt-dlp would otherwise relocate to `home`) leaves nothing
    /// (ADR-0016). Per-job UUID so concurrent downloads don't collide and each cleans only its own.
    /// Name of the hidden per-destination sandbox root (`<destination>/.grabby-tmp/<uuid>/`, ADR-0016).
    /// Exposed so the folder watcher can ignore the heavy fragment churn an active download produces
    /// inside it — that churn lives under a watched folder but never touches a finished file (ADR-0019).
    nonisolated static let intermediateDirName = ".grabby-tmp"

    nonisolated static func intermediateDirectory(for jobID: UUID, in destination: URL) -> URL {
        destination.appendingPathComponent(intermediateDirName, isDirectory: true)
            .appendingPathComponent(jobID.uuidString, isDirectory: true)
    }

    /// A non-colliding destination URL for `name` in `directory` — appends " (1)", " (2)"… (as yt-dlp
    /// would) so promoting a finished file never overwrites an existing one (e.g. re-downloading a video).
    nonisolated static func uniqueDestination(forName name: String, in directory: URL) -> URL {
        let target = directory.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: target.path) else { return target }
        let ext = (name as NSString).pathExtension
        let stem = (name as NSString).deletingPathExtension
        var n = 1
        var candidate: URL
        repeat {
            candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        } while FileManager.default.fileExists(atPath: candidate.path)
        return candidate
    }

    /// Move the finished file out of the sandbox into the real destination (same volume → instant
    /// rename), avoiding a name collision. Returns where it landed; on a (pathological, same-volume)
    /// move failure returns the original sandbox URL so the file is NOT lost.
    nonisolated static func promoteFinal(from sandboxFile: URL, to destination: URL) -> URL {
        let target = uniqueDestination(forName: sandboxFile.lastPathComponent, in: destination)
        do { try FileManager.default.moveItem(at: sandboxFile, to: target); return target }
        catch { return sandboxFile }
    }

    /// `--parse-metadata` value that forces the embedded `album` tag to a LITERAL title (the playlist/
    /// channel name). Grabby downloads each list entry as a standalone video (`--no-playlist`), so
    /// yt-dlp has no `%(playlist_title)s` to read — we inject the title Grabby already knows (ADR-0020).
    ///
    /// yt-dlp parses the value as `FROM:TO`, evaluates FROM as an output template, then matches the
    /// TO-regex against the result. The escapes + sentinels are verified against yt-dlp's `MetadataParserPP`
    /// (and a round-trip simulation of `to_action`/`field_to_template`/`format_to_regex`):
    ///  - the title is wrapped in `=` **sentinels** on BOTH sides — FROM `=<safe>=`, TO `=%(meta_album)s=`
    ///    (→ regex `\=(?P<meta_album>.+)\=`). The leading `=` forces a literal (a FROM of only `[A-Za-z_]`,
    ///    e.g. "Favorites", is otherwise read as an empty FIELD). The TRAILING `=` guarantees the FROM:TO
    ///    splitter colon is never preceded by a `\`, so a title ENDING in a backslash (e.g. "Mixtape\")
    ///    can't make yt-dlp see the separator as escaped and abort the whole-list download. yt-dlp only
    ///    un-escapes `\:` (never `\\`), so escaping the backslash itself does NOT round-trip — the
    ///    trailing sentinel is the correct fix.
    ///  - `%`→`%%`: a literal percent in an output template.
    ///  - `:`→`\:`: the FROM:TO splitter breaks on the first UNescaped colon.
    nonisolated static func albumParseMetadata(_ album: String) -> String {
        let safe = album
            .replacingOccurrences(of: "%", with: "%%")
            .replacingOccurrences(of: ":", with: "\\:")
        return "=\(safe)=:=%(meta_album)s="
    }

    /// Arguments for a download. Always argv-direct (I1). Filenames stay readable (no
    /// `--restrict-filenames`, ADR-0018); path safety rides on the relative `-o` + sandbox (ADR-0016, I2).
    nonisolated static func downloadArguments(request: DownloadRequest, ffmpegDirectory: URL?,
                                              intermediateDirectory: URL? = nil,
                                              client: PlayerClient = .standard) -> [String] {
        var args: [String] = [
            "--ignore-config",
            "--no-playlist",
            "--newline",
            "--color", "never",
            "--progress",
            "-N", "\(Constants.concurrentFragments)",     // concurrent DASH/HLS fragments
            "--fragment-retries", "\(Constants.fragmentRetries)",  // ride out flaky HLS fragments
            // yt-dlp's default is to skip the ones it can't get and deliver a truncated file as if finished (ADR-0016).
            "--abort-on-unavailable-fragments",
        ]
        if let ffmpegDirectory {
            args += ["--ffmpeg-location", ffmpegDirectory.path(percentEncoded: false)]
        }
        // yt-dlp writes everything into `home`; an isolated download points home at the per-job sandbox
        // so the real destination only gets the file Grabby promotes out (ADR-0016). `-P home:` + a
        // RELATIVE `-o` (below) is mandatory: yt-dlp IGNORES --paths if the -o template is absolute.
        // The path goes as it is: it isn't a template, and a `%` escaped to `%%` names another folder.
        let home = (intermediateDirectory ?? request.destinationDirectory).path(percentEncoded: false)
        args += ["-P", "home:\(home)"]
        args += client.arguments
        args += ["-f", request.formatSelector(for: client)]
        if let sort = request.sortOrder { args += ["-S", sort] }
        args += request.postProcessingArguments

        // Output-quality extras (Round 1): rich metadata, cover art, subtitles.
        if request.embedMetadata {
            args += ["--embed-metadata", "--embed-chapters"]
            // For list downloads, force the embedded `album` tag to the playlist/channel name so a
            // playlist becomes a coherent "album" in music apps (ADR-0020). Only meaningful alongside
            // --embed-metadata, which writes the tag.
            if let album = request.albumOverride, !album.isEmpty {
                args += ["--parse-metadata", Self.albumParseMetadata(album)]
            }
        }
        if request.embedsCoverArt {
            // Convert to JPEG before embedding: YouTube serves WebP thumbnails, which often fail to
            // embed as MP3/MP4 cover art or don't render in players — JPEG is universally compatible.
            args += ["--embed-thumbnail", "--convert-thumbnails", "jpg"]
        }
        if request.kind == .video, request.downloadSubtitles {
            // Without the automatic ones, also the variants of the language: `es-419` for `es` (ADR-0027).
            args += request.automaticSubtitles
                ? ["--write-subs", "--write-auto-subs", "--sub-langs", request.subtitleLanguage]
                : ["--write-subs", "--sub-langs", "\(request.subtitleLanguage)(-.*)?"]
            args += ["--embed-subs", "--convert-subs", "srt"]
            // The leftover .srt needs no flag: it stays in the per-job sandbox, deleted with it (ADR-0016).
        }

        args += ["-o", OutputNaming.filenameTemplate(scheme: request.filenameScheme)]   // relative; see -P home above
        args += ["--progress-template", progressTemplate]
        args += ["--print", "before_dl:\(liveMarker)%(is_live)s|%(filename)s"]
        args += ["--print", "after_move:\(producedFileMarker)%(filepath)s"]
        args.append("--")                                 // end of options — a leading-dash URL is
        args.append(request.url)                          // not an option (N3); single argv elem (I1)
        return args
    }

    // MARK: Progress parsing (pure, testable)

    /// Parse one `[GRABBY]|...` line into a `DownloadProgress`, or `nil` if the line isn't ours.
    /// `NA` fields decode to `nil`. Prefers `total_bytes`, falling back to `total_bytes_estimate`.
    nonisolated static func parseProgressLine(_ line: String) -> DownloadProgress? {
        guard line.hasPrefix(progressLinePrefix) else { return nil }
        let body = line.dropFirst(progressLinePrefix.count)
        let fields = body.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 6 else { return nil }

        let total = parseInt(fields[2])
        let totalEstimate = parseInt(fields[3])
        return DownloadProgress(
            status: fields[0],
            downloadedBytes: parseInt(fields[1]),
            totalBytes: total ?? totalEstimate,
            speedBytesPerSecond: parseDouble(fields[4]),
            etaSeconds: parseInt(fields[5])
        )
    }

    nonisolated private static func parseInt(_ field: String) -> Int? {
        field == "NA" ? nil : Int(field)
    }
    nonisolated private static func parseDouble(_ field: String) -> Double? {
        field == "NA" ? nil : Double(field)
    }

    // MARK: Player-client fallback (ADR-0022)

    /// Run `attempt` with the standard clients and, only if YouTube bot-checks them, once more with the
    /// embedded player. Any other error is final: it is about the video, and another client won't help.
    ///
    /// While the network is known to be bot-checked the embedded player goes first. There, any failure
    /// that could be the embedded player's own limitation ("Playback on other websites has been
    /// disabled…") gets one try with the standard clients, or such a video would keep failing after the
    /// block lifts. `mayRunAgain` vetoes a second run once the first has already delivered something.
    private func withClientFallback<T>(for url: String, mayRunAgain: () -> Bool = { true },
                                       _ attempt: (PlayerClient) async throws -> T) async throws -> T {
        guard YouTubeURL.isLikelyYouTubeURL(url) else { return try await attempt(.standard) }

        guard let botCheckedUntil, ContinuousClock.now < botCheckedUntil else {
            do {
                return try await standardAttempt(attempt)
            } catch YTDLPError.botCheck where mayRunAgain() {
                return try await attempt(.embedded)
            }
        }
        do {
            return try await attempt(.embedded)
        } catch let embeddedError as YTDLPError where embeddedError.mayBeClientSpecific && mayRunAgain() {
            do {
                return try await standardAttempt(attempt)
            } catch YTDLPError.botCheck {
                throw embeddedError   // still blocked: the first error says more about this video
            }
        }
    }

    /// Run `attempt` with the standard clients and record what it says about the NETWORK. (The embedded
    /// player says nothing: it also reports a bot check for a video that merely isn't embeddable.)
    private func standardAttempt<T>(_ attempt: (PlayerClient) async throws -> T) async throws -> T {
        let knownBefore = botCheckedUntil
        do {
            let result = try await attempt(.standard)
            // Only if no other job was refused meanwhile: a long download that began before the block
            // proves nothing about it.
            if botCheckedUntil == knownBefore { botCheckedUntil = nil }
            return result
        } catch YTDLPError.botCheck {
            botCheckedUntil = .now + botCheckMemory
            throw YTDLPError.botCheck
        }
    }

    // MARK: Metadata

    func fetchMetadata(url: String) async throws -> VideoMetadata {
        try await withClientFallback(for: url) { client in
            try Task.checkCancellation()
            var metadata = try Self.decodeMetadata(from: try await collectOutput(
                arguments: Self.metadataArguments(url: url, client: client)))
            metadata.isFromEmbeddedPlayer = client == .embedded
            return metadata
        }
    }

    func fetchPlaylist(url: String) async throws -> PlaylistMetadata {
        try Self.decodePlaylist(from: try await collectOutput(arguments: Self.playlistArguments(url: url)))
    }

    /// Run a `-J`-style probe to completion, collecting stdout, with a timeout. Drains continuously
    /// (no pipe-buffer deadlock) and maps a non-zero exit to a human error.
    private func collectOutput(arguments: [String]) async throws -> String {
        guard let ytdlp = locator.resolvedYTDLPURL else { throw YTDLPError.binariesMissing }
        // A `-J` probe runs yt-dlp's `after_filter` post-processors, including SponsorBlock — so a
        // SponsorBlock-API outage would make a pure metadata probe exit non-zero and surface as a
        // confusing "couldn't read the video info", with no graceful degrade (unlike the download path).
        // SponsorBlock is download-only, so strip it from probe args (the download keeps it).
        let process = ProcessLineStream(executableURL: ytdlp,
                                        arguments: Self.removingSponsorBlock(globalArguments) + arguments,
                                        environment: locator.childEnvironment())
        let token = UUID()
        probes[token] = process
        defer { probes[token] = nil }

        // The timeout abandons the stream (SIGTERM + finish) rather than just SIGINT, so a stalled
        // yt-dlp or a grandchild holding the pipe open can't hang the probe forever (the EOF the
        // stream waits on may never come; a cancelled Task does NOT end an AsyncThrowingStream).
        do {
            return try await process.runCollectingOutput(
                timeout: .seconds(Constants.metadataFetchTimeoutSeconds),
                timeoutError: { YTDLPError.metadataTimeout })
        } catch let error as ProcessError {
            throw Self.mapMetadataError(error)
        }
    }

    nonisolated static func decodeMetadata(from json: String) throws -> VideoMetadata {
        try decode(VideoMetadata.self, from: json)
    }

    nonisolated static func decodePlaylist(from json: String) throws -> PlaylistMetadata {
        try decode(PlaylistMetadata.self, from: json)
    }

    nonisolated private static func decode<T: Decodable>(_ type: T.Type, from json: String) throws -> T {
        let data = Data(json.utf8)
        guard !data.isEmpty else { throw YTDLPError.metadataUnavailable }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw YTDLPError.metadataDecodingFailed(error.localizedDescription)
        }
    }

    // MARK: Download

    func download(_ request: DownloadRequest, jobID: UUID, skipSponsorBlock: Bool) -> AsyncThrowingStream<DownloadEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<DownloadEvent, Error>.makeStream()

        guard let ytdlp = locator.resolvedYTDLPURL else {
            continuation.finish(throwing: YTDLPError.binariesMissing)
            return stream
        }
        let ffmpegDirectory = locator.resolvedFFmpegURL?.deletingLastPathComponent()
        let globals = skipSponsorBlock ? Self.removingSponsorBlock(globalArguments) : globalArguments

        // Intermediate files go to a hidden per-job temp dir (ADR-0016): the destination only ever
        // receives the finished file. It is removed on EVERY outcome below, so a failed/cancelled
        // download leaves nothing behind (a live recording is saved first, ADR-0025).
        let tempDir = Self.intermediateDirectory(for: jobID, in: request.destinationDirectory)

        openDownloads.insert(jobID)
        sandboxes[jobID] = tempDir
        let task = Task {
            var failure: Error?
            do {
                try await withClientFallback(for: request.url,
                                             mayRunAgain: { !producedFile.contains(jobID) }) { client in
                    try await runDownload(
                        jobID: jobID, executable: ytdlp, sandbox: tempDir,
                        arguments: globals + Self.downloadArguments(
                            request: request, ffmpegDirectory: ffmpegDirectory,
                            intermediateDirectory: tempDir, client: client),
                        destination: request.destinationDirectory, continuation: continuation)
                }
            } catch {
                failure = error
            }
            openDownloads.remove(jobID)
            stopRequested.remove(jobID)
            producedFile.remove(jobID)
            recording.remove(jobID)
            sandboxes[jobID] = nil
            // Remove the whole sandbox on EVERY outcome (success / failure / cancellation) so the user's
            // folder is left clean — unless a pathological move failure left the finished file inside it, or
            // Grabby is quitting with a recording that the manager has yet to save (ADR-0025).
            let isLeftToTheManager = registry.isShuttingDown && LiveRecording.isMarked(tempDir)
            if strandedInSandbox.remove(jobID) == nil, !isLeftToTheManager {
                try? FileManager.default.removeItem(at: tempDir)
            }
            continuation.finish(throwing: failure)
        }

        // Cancelling the Task ends the iteration over the child's lines, which interrupts the child.
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// One yt-dlp run of a download, forwarding its events. Throws `YTDLPError` or `CancellationError`.
    private func runDownload(jobID: UUID, executable: URL, sandbox: URL, arguments: [String],
                             destination: URL,
                             continuation: AsyncThrowingStream<DownloadEvent, Error>.Continuation) async throws {
        // A cancel can arrive before the first launch or between two attempts, with no child to signal. And
        // when quitting, a second attempt would take away the recording that the manager is about to save.
        guard !stopRequested.contains(jobID), !Task.isCancelled, !registry.isShuttingDown else { throw CancellationError() }
        if recording.remove(jobID) != nil { continuation.yield(.recordingEnded) }   // the other client recorded nothing

        // Start from an empty sandbox: leftovers of a crashed run or of the previous attempt.
        LiveRecording.clear(sandbox, savingTo: destination)
        do {
            try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        } catch {
            throw isFull(destination) ? YTDLPError.diskFull : .destinationUnavailable
        }

        let process = ProcessLineStream(executableURL: executable, arguments: arguments,
                                        environment: locator.childEnvironment(), registry: registry)
        running[jobID] = process
        defer { running[jobID] = nil }
        process.run()

        var failure: Error?
        var savedRecording = false
        do {
            for try await line in process.lines {
                if let progress = Self.parseProgressLine(line) {
                    continuation.yield(.progress(progress))
                } else if line.hasPrefix(Self.liveMarker) {
                    // A page can hold several videos. A recording still here is one that yt-dlp failed to process.
                    if let saved = LiveRecording.rescue(from: sandbox, to: destination) {
                        deliver(saved, jobID: jobID, sandbox: sandbox, continuation: continuation)
                        savedRecording = true
                    }
                    // After a stop, yt-dlp may go on with the page: `escalateCancel` ends that. Doing it here
                    // would orphan the ffmpeg that is being launched right now.
                    let live = Self.liveMarker + "True|", isLive = line.hasPrefix(live)
                    if isLive, !stopRequested.contains(jobID) {
                        LiveRecording.mark(sandbox, file: String(line.dropFirst(live.count)))
                        recording.insert(jobID)
                        continuation.yield(.recordingStarted)
                    } else if !strandedInSandbox.contains(jobID) {
                        LiveRecording.unmark(sandbox)   // left by a live stream that recorded nothing
                    }
                    if !isLive, !stopRequested.contains(jobID) { continuation.yield(.recordingEnded) }
                } else if line.hasPrefix(Self.producedFileMarker) {
                    // yt-dlp finished a file INSIDE the sandbox — promote it to the real destination.
                    let sandboxFile = URL(fileURLWithPath: String(line.dropFirst(Self.producedFileMarker.count)))
                    let landed = Self.promoteFinal(from: sandboxFile, to: destination)
                    if LiveRecording.isMarked(sandbox) { savedRecording = true }
                    deliver(landed, jobID: jobID, sandbox: sandbox, continuation: continuation)
                }
            }
        } catch let error as ProcessError {
            let mapped = Self.mapDownloadError(error)
            // The message counts too: another download that failed an instant before may have freed its space. Not
            // in the trace ("OSError: …") of a warning: yt-dlp keeps a cache of its own on the Mac's disk.
            let noSpace = if case .terminated(_, let stderr) = error {
                stderr.split(whereSeparator: \.isNewline).contains {
                    !$0.hasPrefix("OSError") && $0.localizedCaseInsensitiveContains("no space left on device")
                }
            } else { false }
            failure = mapped.mayHaveAnotherCause && (noSpace || isFull(destination)) ? YTDLPError.diskFull : mapped
        } catch {
            failure = error
        }
        // However a live recording ended (killed, failed while processing it…), what was recorded is the
        // result: it can't be downloaded again (ADR-0025). When quitting, the manager saves it.
        if !registry.isShuttingDown, let saved = LiveRecording.rescue(from: sandbox, to: destination) {
            return deliver(saved, jobID: jobID, sandbox: sandbox, continuation: continuation)
        }
        // A recording saved is the result, even if the page's next video was stopped or failed.
        if savedRecording { return }
        if let failure { throw failure }
    }

    private func isFull(_ folder: URL) -> Bool {
        let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path(percentEncoded: false))
        return Self.isFull(attributes ?? [:], below: fullDiskBytes)
    }

    /// Whether a disk has no space left. false when it can't be told: some network ones say that they have 0 bytes
    /// free, and also 0 in all.
    nonisolated static func isFull(_ disk: [FileAttributeKey: Any], below limit: Int) -> Bool {
        guard let free = disk[.systemFreeSize] as? Int, let size = disk[.systemSize] as? Int, size > 0 else { return false }
        return free < limit
    }

    private func deliver(_ file: URL, jobID: UUID, sandbox: URL,
                         continuation: AsyncThrowingStream<DownloadEvent, Error>.Continuation) {
        producedFile.insert(jobID)
        recording.remove(jobID)
        if LiveRecording.isInside(file, sandbox) {
            strandedInSandbox.insert(jobID)
        } else if !strandedInSandbox.contains(jobID) {
            LiveRecording.unmark(sandbox)
        }
        continuation.yield(.producedFile(path: file.path))
    }

    func cancel(jobID: UUID) {
        cancel(jobID: jobID, escalateAfter: .seconds(Constants.cancelEscalationSeconds))
    }

    /// SIGINT the child (lets yt-dlp clean up partial files), then escalate if it ignores the signal:
    /// after `escalateAfter` SIGTERM the tree (V8), and after another `escalateAfter` SIGKILL it via
    /// `abandon` — a child that traps BOTH SIGINT and SIGTERM would otherwise wedge its concurrency
    /// slot forever, deadlocking the queue (M3). `escalateAfter` is a parameter so tests can shorten it.
    ///
    /// A SIGINT ends a live stream well, but aborts yt-dlp while it processes the recording. So only the
    /// first request sends it, and only if the stream isn't over yet (ADR-0025).
    func cancel(jobID: UUID, escalateAfter: Duration) {
        guard openDownloads.contains(jobID), stopRequested.insert(jobID).inserted,
              let process = running[jobID] else { return }
        let isBeingFinished = recording.contains(jobID) && sandboxes[jobID].map(LiveRecording.hasEnded) == true
        if !isBeingFinished { process.cancel() }
        Task { [weak self] in
            try? await Task.sleep(for: escalateAfter)
            await self?.escalateCancel(jobID: jobID, process: process, escalateAfter: escalateAfter)
        }
    }

    private func escalateCancel(jobID: UUID, process: ProcessLineStream, escalateAfter: Duration) async {
        await waitWhileFinishingRecording(jobID: jobID, process: process, checkEvery: escalateAfter)
        guard running[jobID] === process, process.isRunning else { return }
        process.terminate()   // SIGTERM the tree
        Task { [weak self] in
            try? await Task.sleep(for: escalateAfter)
            await self?.forceKillIfStillRunning(jobID: jobID, process: process)
        }
    }

    /// yt-dlp takes a stop as the normal end of a live stream and then rewrites the whole recording, which
    /// for several hours of video takes minutes. Give it as long as it keeps writing (ADR-0025). If instead it
    /// is still recording, it missed the stop, and what it writes doesn't count.
    private func waitWhileFinishingRecording(jobID: UUID, process: ProcessLineStream, checkEvery: Duration) async {
        guard let sandbox = sandboxes[jobID], LiveRecording.hasRecording(in: sandbox) else { return }
        var last = LiveRecording.activity(in: sandbox)
        var lastChange = SuspendingClock.now   // the time the Mac sleeps is not a hang
        while running[jobID] === process, process.isRunning, recording.contains(jobID),
              .now - lastChange < recordingStall {
            try? await Task.sleep(for: checkEvery)
            let current = LiveRecording.activity(in: sandbox)
            if current != last, LiveRecording.hasEnded(in: sandbox) { (last, lastChange) = (current, .now) }
        }
    }

    /// Last resort: a child still alive after SIGINT+SIGTERM is SIGKILLed and its stream finished, so
    /// the consuming Task ends and the concurrency slot is freed deterministically (M3).
    private func forceKillIfStillRunning(jobID: UUID, process: ProcessLineStream) {
        guard running[jobID] === process, process.isRunning else { return }
        process.abandon(throwing: CancellationError())
        running[jobID] = nil
    }

    /// Forcefully stop every running child — downloads AND in-flight metadata/playlist probes —
    /// called from app teardown (invariant I3). This sends SIGTERM only; the SIGKILL escalation that
    /// makes I3 a hard guarantee against a SIGTERM-trapping child is delivered by
    /// `ChildProcessRegistry.terminateAll()` from `applicationWillTerminate` (see `terminate()`) (N1).
    func terminateAll() {
        stopRequested.formUnion(openDownloads)
        for process in running.values { process.terminate() }
        running.removeAll()
        for probe in probes.values { probe.terminate() }
        probes.removeAll()
    }

    // MARK: stderr → human error

    /// Translate a non-zero-exit `ProcessError` into a `YTDLPError` with a human message. The full
    /// stderr-pattern table lives in Phase 5; this is the baseline.
    /// Map a download's non-zero exit. What the manager or this service can do something about gets its own case
    /// (ADR-0010, 0021, 0022, 0024, 0027); everything else maps to `.downloadFailed`.
    nonisolated static func mapDownloadError(_ error: ProcessError) -> YTDLPError {
        if case .terminated(_, let stderr) = error {
            if stderr.localizedCaseInsensitiveContains("sponsorblock api") {
                return .sponsorBlockUnavailable
            }
            // Before every other test: it usually travels with a 429 that is about the subtitle alone (ADR-0027).
            if stderr.localizedCaseInsensitiveContains("unable to download video subtitles") {
                return .subtitlesUnavailable
            }
            // Before the transient test: a bot check often travels with a 429, and re-running the same
            // client three more times would only confirm YouTube's suspicion (ADR-0022).
            if ErrorMessages.isBotCheck(stderr) { return .botCheck }
            // Also before it, and before "video unavailable", which YouTube puts in the same sentence.
            if ErrorMessages.isRateLimited(stderr) { return .rateLimited }
            if isTransientDownloadFailure(stderr) {
                return .transientDownloadError(ErrorMessages.humanMessage(forStderr: stderr)
                                               ?? String(localized: "The download failed."))
            }
        }
        return mapProcessError(error) { .downloadFailed($0 ?? String(localized: "The download failed.")) }
    }

    /// Map a metadata/playlist probe's non-zero exit.
    nonisolated static func mapMetadataError(_ error: ProcessError) -> YTDLPError {
        if case .terminated(_, let stderr) = error {
            if ErrorMessages.isBotCheck(stderr) { return .botCheck }
            if ErrorMessages.isRateLimited(stderr) { return .rateLimited }
        }
        return mapProcessError(error) { $0.map(YTDLPError.metadataFailed) ?? .metadataUnavailable }
    }

    /// Whether a download stderr is a TRANSIENT failure (YouTube 403/429, dropped connection, timeout)
    /// that a fresh attempt usually clears — as opposed to a PERMANENT one (unavailable/private/DRM/
    /// geo/format). Drives the manager's automatic retry (ADR-0021). A clearly-permanent signal always
    /// wins, so a transient phrase co-occurring with one (e.g. "video unavailable") never triggers
    /// pointless retries.
    nonisolated static func isTransientDownloadFailure(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        let permanent = ["video unavailable", "this video is not available", "private video",
                         "members-only", "drm protected", "removed by the uploader",
                         "available in your country", "requires payment", "no video formats",
                         "requested format is not available", "sign in to confirm your age"]
        if permanent.contains(where: { lower.contains($0) }) { return false }
        let transient = ["http error 403", "forbidden", "http error 429", "too many requests",
                         "unable to download video data", "unable to download webpage", "urlopen error",
                         "connection reset", "connection aborted", "connection refused", "timed out",
                         "timeout", "temporary failure", "name resolution", "network is unreachable",
                         "remote end closed", "read operation timed out",
                         // An HLS/DASH fragment that failed after every one of its own retries.
                         "not found, unable to continue"]
        return transient.contains(where: { lower.contains($0) })
    }

    /// Drop `--sponsorblock-remove <value>` from an argument list (the manager's no-SponsorBlock retry).
    nonisolated static func removingSponsorBlock(_ args: [String]) -> [String] {
        var result: [String] = []
        var i = 0
        while i < args.count {
            if args[i] == "--sponsorblock-remove" { i += 2; continue }   // skip the flag AND its value
            result.append(args[i]); i += 1
        }
        return result
    }

    /// Map a non-zero exit to a `YTDLPError`. The caller supplies how to wrap a `.terminated`'s human
    /// message into the RIGHT case for its context (a metadata probe vs a download), so a metadata
    /// failure is no longer mislabelled as `.downloadFailed` (L5).
    nonisolated static func mapProcessError(_ error: ProcessError,
                                            terminated: (_ humanMessage: String?) -> YTDLPError) -> YTDLPError {
        switch error {
        case .launchFailed:
            return .binariesMissing
        case .terminated(_, let stderr):
            return terminated(ErrorMessages.humanMessage(forStderr: stderr))
        }
    }
}
