//
//  DownloadManager.swift
//  Grabby
//
//  Orchestrates the download queue: persists jobs to SwiftData, enforces the concurrency limit, and
//  exposes live (ephemeral) progress for the UI. Lives on the main actor; SwiftData is touched only
//  here on the main context. Live progress is kept in memory and is NOT persisted per tick — only
//  state transitions and final results land in SwiftData (no write storm; see CLAUDE.md).
//

import Foundation
import Network
import Observation
import SwiftData

/// Tells the user how the downloads end and why the queue stops. The app uses `UserNotificationNotifier`.
protocol DownloadNotifying: Sendable {
    func notifyCompleted(title: String) async
    func notifyFailed(title: String, message: String) async
    /// Several downloads ended; replaces one notification for each (ADR-0012).
    func notifyBatchFinished(completed: Int, failed: Int) async
    /// The queue stopped by itself. Told at once, without waiting for the batch (ADR-0024).
    func notifyQueueHeld(message: String) async
}

/// No-op default used in tests and before the notifier is wired.
struct NoopNotifier: DownloadNotifying {
    func notifyCompleted(title: String) async {}
    func notifyFailed(title: String, message: String) async {}
    func notifyBatchFinished(completed: Int, failed: Int) async {}
    func notifyQueueHeld(message: String) async {}
}

/// Why the queue stopped starting downloads by itself (ADR-0024).
enum QueueHold: Equatable {
    /// The Mac has no network. Ends by itself when it returns.
    case offline
    /// YouTube is refusing this network, or nothing can be saved in the folder, with the message of the failure
    /// that showed it. Ends when the user resumes the queue.
    case refused(message: String)
}

@MainActor
@Observable
final class DownloadManager {

    /// Live, per-job progress (cleared when the job leaves the running set). UI reads this.
    /// NOTE: `@Observable` tracks at property granularity, so a tick re-renders every *downloading* row's
    /// status line, not just the one that advanced. Left as-is on purpose: downloading rows are capped at
    /// `maxConcurrentDownloads` (≤6) and each row is a couple of cheap nodes, so the cost is bounded and
    /// negligible — not worth boxing progress per job and complicating this hot path (coderreview #15).
    private(set) var liveProgress: [UUID: DownloadProgress] = [:]
    /// Jobs whose network transfer finished and are now in ffmpeg post-processing (no progress).
    private(set) var postProcessing: Set<UUID> = []
    /// Jobs recording a live stream, and since when.
    private(set) var recordingSince: [UUID: Date] = [:]
    /// Completed jobs whose produced file is no longer on disk (moved/deleted in Finder). Recomputed by
    /// `revalidateMissingFiles()`; the UI reads it to show a "moved or deleted" state instead of
    /// offering Open / Show in Finder / Move to Trash on a file that is gone (ADR-0019).
    private(set) var missingFileJobIDs: Set<UUID> = []

    /// Effective max simultaneous downloads — the user's choice clamped to the hard cap
    /// `Constants.maxConcurrentDownloads`. The clamp is the boundary guardian.
    private(set) var concurrencyLimit: Int

    private let modelContext: ModelContext
    private let service: any YTDLPServicing
    private let notifier: any DownloadNotifying
    /// How a file is moved to the Trash. Injected so tests can simulate a trash failure (the
    /// keep-the-row branch of `moveToTrash`). Defaults to the real, recoverable Trash.
    private let trashFile: @MainActor (URL) throws -> Void
    /// Base backoff between automatic retries of a transient download failure (ADR-0021). Injected so
    /// tests run the retry path with no real wait (`.zero`).
    private let retryBackoff: Duration
    /// Told when downloads begin and when none is left, to keep the Mac from going to sleep meanwhile: a live
    /// stream isn't broadcast again, and a cut download starts over. Injected so tests don't keep it awake.
    private let setBusy: @MainActor (Bool) -> Void
    private var activeTasks: [UUID: Task<Void, Never>] = [:] {
        didSet { if oldValue.isEmpty != activeTasks.isEmpty { setBusy(!activeTasks.isEmpty) } }
    }
    /// Jobs the user asked to cancel/remove while running. Used to (a) stop a late progress tick from
    /// re-populating the live maps for a job that's going away (N14) and (b) honour the cancel even if
    /// the child happens to exit 0 before the SIGINT lands (N16).
    private var cancelRequested: Set<UUID> = []
    /// Recordings removed from the list: their row stays until the file is saved, so that a crash meanwhile
    /// doesn't leave it hidden with nothing pointing to it (ADR-0025).
    private var removeWhenFinished: Set<UUID> = []
    /// Active jobs interrupted by a pause. Like `cancelRequested`, but `run()` returns them to the
    /// queue (re-downloaded on resume) instead of marking them cancelled/failed (ADR-0011).
    private var pauseRequested: Set<UUID> = []

    /// When true, the queue is paused: `pump()` starts nothing and the active downloads have been
    /// interrupted back to `.queued`. Persisted by the UI so a pause survives relaunch.
    private(set) var isPaused: Bool

    /// Set while the queue holds itself because every remaining download would fail (ADR-0024). Unlike a
    /// pause it leaves the active downloads alone and isn't persisted: a relaunch tries again.
    private(set) var hold: QueueHold?
    /// YouTube downloads that failed in a row for a reason that may be the network.
    private var networkFailureStreak = 0
    /// Last word from `NWPathMonitor`. Only consulted after a failure, never to forbid a start.
    private var isOnline = true
    /// Drains the network monitor. Non-nil only while watching, like `watchTask`.
    private var networkTask: Task<Void, Never>?

    /// The current "batch": every job in the run in flight (downloading + queued + the ones already
    /// resolved in this run). Drives the global progress bar so it tracks the WHOLE batch instead of
    /// the bouncing average of the active few, and includes the queue. Cleared when the batch drains
    /// (ADR-0012).
    private var batchJobs: Set<UUID> = []
    /// How many `batchJobs` have reached a terminal state. A counter (not a per-tick fetch) so the bar
    /// stays O(active).
    private var batchResolved = 0
    /// How the downloads of the batch ended, until the user is told about all of them at once.
    private var unannounced: [UUID: Outcome] = [:]
    private enum Outcome {
        case completed(title: String)
        case failed(title: String, message: String)
    }

    /// Watches the folders holding finished downloads and ticks when one changes, so an external
    /// move/delete updates the library live. Ignores the in-flight download sandbox (`.grabby-tmp`,
    /// which sits inside a watched folder) so an active download's fragment churn doesn't trigger a
    /// full re-scan. Dormant until `startFileWatching()` (the app) wires it — tests never start it, so
    /// they exercise the pure `revalidateMissingFiles()` path (ADR-0019).
    private let folderWatcher = FolderWatcher(ignoring: YTDLPService.intermediateDirName)
    /// The long-lived task draining `folderWatcher.changes`. Non-nil only while watching (also the
    /// idempotency guard against a second window starting a duplicate watcher, mirroring `start()`/M1).
    private var watchTask: Task<Void, Never>?

    init(
        modelContext: ModelContext,
        service: any YTDLPServicing = YTDLPService(),
        notifier: any DownloadNotifying = NoopNotifier(),
        concurrencyLimit: Int = Constants.defaultConcurrentDownloads,
        paused: Bool = false,
        trashFile: @escaping @MainActor (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        },
        retryBackoff: Duration = .seconds(Constants.automaticRetryBackoffSeconds),
        setBusy: @escaping @MainActor (Bool) -> Void = { _ in }
    ) {
        self.modelContext = modelContext
        self.service = service
        self.notifier = notifier
        self.concurrencyLimit = max(1, min(concurrencyLimit, Constants.maxConcurrentDownloads))
        self.isPaused = paused
        self.trashFile = trashFile
        self.retryBackoff = retryBackoff
        self.setBusy = setBusy
    }

    // MARK: Queries used by the UI / tests

    /// Number of downloads currently running.
    var activeCount: Int { activeTasks.count }

    /// Progress over the current batch for the global bar (Dock + footer): resolved jobs count as 1,
    /// active downloads add their live fraction, queued jobs count as 0 — so finishing one pushes the
    /// bar UP (never back) and the queue is included. nil when no batch is in flight (ADR-0012), and while only
    /// live streams are being recorded: nobody knows how long they last, and the bar would stay at 0%.
    var overallFraction: Double? {
        guard !batchJobs.isEmpty,
              activeTasks.isEmpty || !activeTasks.keys.allSatisfy({ recordingSince[$0] != nil }) else { return nil }
        var partials = 0.0
        for id in activeTasks.keys where batchJobs.contains(id) {
            partials += postProcessing.contains(id) ? 0.99 : (liveProgress[id]?.fractionCompleted ?? 0)
        }
        return (Double(batchResolved) + partials) / Double(batchJobs.count)
    }

    /// (resolved, total) of the current batch, for the "X/N" label next to the bar. nil when idle.
    var batchProgress: (done: Int, total: Int)? {
        batchJobs.isEmpty ? nil : (batchResolved, batchJobs.count)
    }

    func progress(for id: UUID) -> DownloadProgress? { liveProgress[id] }
    func isPostProcessing(_ id: UUID) -> Bool { postProcessing.contains(id) }
    func isActive(_ id: UUID) -> Bool { activeTasks[id] != nil }
    /// Whether a live recording is over, by the user's choice or the stream's, and its file is being
    /// finished, which can take minutes (ADR-0025).
    func isFinishingRecording(_ id: UUID) -> Bool {
        recordingSince[id] != nil
            && (cancelRequested.contains(id) || pauseRequested.contains(id) || postProcessing.contains(id))
    }
    /// Whether a completed job's produced file has gone missing from disk (ADR-0019).
    func isFileMissing(_ id: UUID) -> Bool { missingFileJobIDs.contains(id) }

    /// Probe a URL for its metadata (delegates to the service).
    func fetchMetadata(url: String) async throws -> VideoMetadata {
        try await service.fetchMetadata(url: url)
    }

    /// Apply app-wide yt-dlp options (rate limit / SponsorBlock) to the service (fire-and-forget;
    /// fine for in-app settings changes).
    func setGlobalArguments(_ arguments: [String]) {
        Task { await service.setGlobalArguments(arguments) }
    }

    /// Awaitable variant — use at launch so the options are installed BEFORE any job resumes.
    func applyGlobalArguments(_ arguments: [String]) async {
        await service.setGlobalArguments(arguments)
    }

    /// Update the live concurrency limit (clamped to the cap). Raising it starts queued jobs.
    func setConcurrencyLimit(_ value: Int) {
        let clamped = max(1, min(value, Constants.maxConcurrentDownloads))
        let increased = clamped > concurrencyLimit
        concurrencyLimit = clamped
        if increased { pump() }
    }

    // MARK: Enqueue

    /// Create a queued job from a request and start it if there's a free slot.
    @discardableResult
    func enqueue(_ request: DownloadRequest, title: String, thumbnailURL: String? = nil) -> DownloadJob {
        let job = makeJob(request, title: title, thumbnailURL: thumbnailURL)
        modelContext.insert(job)
        try? modelContext.save()
        batchJobs.insert(job.id)
        pump()
        return job
    }

    /// Enqueue many downloads at once (e.g. a whole playlist) with a single save + pump.
    func enqueueBatch(_ items: [(request: DownloadRequest, title: String, thumbnailURL: String?)]) {
        guard !items.isEmpty else { return }
        for item in items {
            let job = makeJob(item.request, title: item.title, thumbnailURL: item.thumbnailURL)
            modelContext.insert(job)
            batchJobs.insert(job.id)
        }
        try? modelContext.save()
        pump()
    }

    /// Enqueue many URLs at once (batch paste) with placeholder titles, then resolve the real
    /// titles/thumbnails in the background so the queue starts immediately.
    func enqueueURLs(_ items: [(request: DownloadRequest, fallbackTitle: String)]) {
        guard !items.isEmpty else { return }
        var jobs: [DownloadJob] = []
        for item in items {
            let job = makeJob(item.request, title: item.fallbackTitle, thumbnailURL: nil)
            modelContext.insert(job)
            jobs.append(job)
        }
        try? modelContext.save()
        batchJobs.formUnion(jobs.map(\.id))
        pump()
        resolveTitles(for: jobs)
    }

    private func resolveTitles(for jobs: [DownloadJob]) {
        let ids = jobs.map(\.id)
        Task { [weak self] in
            for id in ids {
                guard let self, let job = self.job(for: id), !job.state.isTerminal else { continue }
                // `!isTerminal` deliberately still includes a `.downloading` job: resolving the bare
                // video-id placeholder to the real title mid-download is desirable — skipping it would
                // leave that row showing the id forever (resolveTitles runs once). All MainActor-
                // serialized, so writing a live job's title is safe.
                if let metadata = try? await self.service.fetchMetadata(url: job.sourceURL),
                   let liveJob = self.job(for: id), !liveJob.state.isTerminal {
                    liveJob.title = metadata.title
                    liveJob.thumbnailURL = metadata.thumbnailURL
                    try? self.modelContext.save()
                }
            }
        }
    }

    private func makeJob(_ request: DownloadRequest, title: String, thumbnailURL: String?) -> DownloadJob {
        DownloadJob(
            sourceURL: request.url,
            title: title,
            thumbnailURL: thumbnailURL,
            kind: request.kind,
            qualityHeight: request.quality.maxHeight,
            allowAV1VP9: request.allowAV1VP9,
            audioBitrateKbps: request.audioBitrateKbps,
            audioFormat: request.audioFormat,
            videoContainer: request.videoContainer,
            destinationPath: request.destinationDirectory.path(percentEncoded: false),
            filenameScheme: request.filenameScheme,
            embedThumbnail: request.embedThumbnail,
            embedMetadata: request.embedMetadata,
            downloadSubtitles: request.downloadSubtitles,
            subtitleLanguage: request.subtitleLanguage,
            albumOverride: request.albumOverride,
            state: .queued
        )
    }

    /// Enumerate a playlist/channel (flat) for the UI to offer "download all".
    func fetchPlaylist(url: String) async throws -> PlaylistMetadata {
        try await service.fetchPlaylist(url: url)
    }

    /// Enumerate a playlist or channel from a raw pasted URL. For channels it tries the `/videos` tab
    /// but FALLS BACK to the bare channel root when that tab doesn't exist (some channels lack it) or
    /// filters to empty — so the whole channel still enumerates (ADR-0013).
    func fetchPlaylistOrChannel(rawURL: String) async throws -> PlaylistMetadata {
        let primary = YouTubeURL.channelVideosURL(from: rawURL)
        guard YouTubeURL.isChannel(from: rawURL) else { return try await fetchPlaylist(url: primary) }
        let root = YouTubeURL.channelRootURL(from: rawURL)
        if root != primary, let viaVideos = try? await fetchPlaylist(url: primary), !viaVideos.entries.isEmpty {
            return viaVideos
        }
        return try await fetchPlaylist(url: root)
    }

    // MARK: Controls

    /// Cancel a running (or queued) job. SIGINT lets yt-dlp clean up its partial files.
    func cancel(_ jobID: UUID) {
        if activeTasks[jobID] != nil {
            cancelRequested.insert(jobID)
            // Immediate feedback: drop the now-frozen progress / "Processing…" so the row doesn't sit
            // stuck while yt-dlp cleans up (T4). A late tick is then ignored (the N14 guard in run()).
            liveProgress[jobID] = nil
            postProcessing.remove(jobID)
            Task { await service.cancel(jobID: jobID) }
        } else if let job = job(for: jobID), job.state == .queued {
            // Not running yet — just mark cancelled.
            finish(jobID: jobID, state: .cancelled, outputPath: nil, error: nil)
        }
    }

    /// Re-queue a terminal job.
    func retry(_ jobID: UUID) { retry([jobID]) }

    /// Re-queue several terminal jobs with a single save (the others are ignored).
    func retry(_ ids: [UUID]) {
        for jobID in ids {
            guard let job = job(for: jobID), job.state.isTerminal else { continue }
            job.state = .queued
            job.errorMessage = nil
            job.outputPath = nil
            job.completedAt = nil
            missingFileJobIDs.remove(jobID)   // re-queued: no longer a "missing" completed file (ADR-0019)
            unannounced[jobID] = nil
            batchDidUnresolve(jobID)   // terminal → queued: un-resolve it in the batch, or start a new one
        }
        try? modelContext.save()
        pump()
    }

    /// Pause or resume the whole queue (ADR-0011). Pausing stops dispatching new jobs AND interrupts
    /// the active ones (SIGINT, like cancel) so `run()` returns them to `.queued` — they re-download on
    /// resume, except a live recording, which ends and is saved (ADR-0025). Resuming dispatches again. The flag
    /// is persisted by the UI, so a pause survives relaunch. Either way the user has taken over, so a hold ends
    /// too (ADR-0024).
    func setPaused(_ paused: Bool) {
        guard paused != isPaused || hold != nil else { return }
        hold = nil
        networkFailureStreak = 0
        isPaused = paused
        guard paused else { pump(); return }
        for jobID in activeTasks.keys {
            pauseRequested.insert(jobID)
            liveProgress[jobID] = nil          // immediate feedback; a late tick is ignored (N14)
            postProcessing.remove(jobID)
            Task { await service.cancel(jobID: jobID) }
        }
    }

    /// Remove a finished job from history (and optionally cancel if still running). The downloaded
    /// file on disk is left untouched — see `moveToTrash(_:)` for the destructive variant.
    func remove(_ jobID: UUID) {
        if deferRemovalOfRecording(jobID) { return }
        let wasActive = activeTasks[jobID] != nil
        if wasActive { cancel(jobID) }
        var wasTerminal = false
        if let job = job(for: jobID) {
            wasTerminal = job.state.isTerminal
            // Sweep a leftover sandbox only for a NON-active job (a crash leftover). An active one is
            // cancelled above and the YTDLPService task removes its own sandbox when it exits (ADR-0016).
            if !wasActive { sweepIntermediates(job) }
            modelContext.delete(job)
            try? modelContext.save()
        }
        liveProgress[jobID] = nil
        postProcessing.remove(jobID)
        missingFileJobIDs.remove(jobID)
        batchDidRemove(jobID, wasTerminal: wasTerminal)
        announceBatchIfOver()
        endHoldIfQueueIsEmpty()
        refreshWatchedDirectories()   // its folder may no longer hold a watched file (ADR-0019)
    }

    /// Stop a recording that is being removed and leave the removal for when its file is saved.
    private func deferRemovalOfRecording(_ jobID: UUID) -> Bool {
        guard activeTasks[jobID] != nil, recordingSince[jobID] != nil else { return false }
        removeWhenFinished.insert(jobID)
        cancel(jobID)
        return true
    }

    /// Quitting ends a live recording: put it in its folder and complete its job on the way out. Call it
    /// when no child process is left to write to it.
    func saveRecordingsBeforeQuitting() {
        for jobID in recordingSince.keys {
            guard let job = job(for: jobID) else { continue }
            if !completeWithLeftoverRecording(job), cancelRequested.contains(jobID) {
                job.state = .cancelled         // or the next launch would record what the user stopped
                job.completedAt = .now
            }
            if removeWhenFinished.contains(jobID) { modelContext.delete(job) }   // `finish` won't run any more
        }
        try? modelContext.save()
    }

    /// Complete an interrupted job with the recording still in its sandbox. False if there is none.
    @discardableResult
    private func completeWithLeftoverRecording(_ job: DownloadJob) -> Bool {
        let destination = URL(fileURLWithPath: job.destinationPath, isDirectory: true)
        let sandbox = YTDLPService.intermediateDirectory(for: job.id, in: destination)
        guard LiveRecording.isMarked(sandbox),
              let saved = LiveRecording.clear(sandbox, savingTo: destination) else { return false }
        job.state = .completed
        job.outputPath = saved.path
        job.fileSizeBytes = Self.fileSize(atPath: saved.path)
        job.errorMessage = nil
        job.completedAt = .now
        return true
    }

    /// Best-effort removal of a job's intermediate-files dir — typically a leftover from a CRASHED
    /// download (a normally-finished/failed/cancelled one already cleaned its own sandbox on exit,
    /// ADR-0016). So deleting a download from the list also reclaims any orphaned partials.
    private func sweepIntermediates(_ job: DownloadJob) {
        let sandbox = YTDLPService.intermediateDirectory(for: job.id,
                                                         in: URL(fileURLWithPath: job.destinationPath, isDirectory: true))
        // NEVER delete a completed file that a pathological promote-failure kept INSIDE the sandbox —
        // `remove` is the non-destructive action; destroying the user's only copy would break that.
        if let output = job.outputPath, output.hasPrefix(sandbox.path(percentEncoded: false)) { return }
        LiveRecording.clear(sandbox, savingTo: URL(fileURLWithPath: job.destinationPath, isDirectory: true))
    }

    /// Remove several jobs from the list at once (records only; files untouched), with a SINGLE save
    /// — clearing a long history shouldn't fire one write per row (mirrors `enqueueBatch`). Active
    /// downloads among them are cancelled first; their record is then deleted like the single `remove`.
    func remove(_ ids: [UUID]) {
        guard !ids.isEmpty else { return }
        for id in ids where !deferRemovalOfRecording(id) {
            let wasActive = activeTasks[id] != nil
            if wasActive { cancel(id) }
            var wasTerminal = false
            if let job = job(for: id) {
                wasTerminal = job.state.isTerminal
                if !wasActive { sweepIntermediates(job) }
                modelContext.delete(job)
            }
            liveProgress[id] = nil
            postProcessing.remove(id)
            missingFileJobIDs.remove(id)
            batchDidRemove(id, wasTerminal: wasTerminal)
        }
        try? modelContext.save()
        announceBatchIfOver()
        endHoldIfQueueIsEmpty()
        refreshWatchedDirectories()   // re-aim the watcher after a batch removal (ADR-0019)
    }

    /// Move a job's downloaded file to the Trash (recoverable), then remove the job from the list.
    /// Returns whether a FILE was actually moved to the Trash. Never an unrecoverable delete.
    ///
    /// - File present + trashed → remove the row, return `true`.
    /// - File present but `trashItem` fails (permissions, locked/open file, read-only volume…) → KEEP
    ///   the row and return `false`: the row is the user's only handle on the file, so we never delete
    ///   the record while the file is silently left behind (it would look trashed but wouldn't be).
    /// - No file (job not completed / file already gone) → remove the row (cancelling if running) and
    ///   return `false`: nothing was trashed, so the count never overstates how many files left.
    @discardableResult
    func moveToTrash(_ jobID: UUID) -> Bool {
        var trashedFile = false
        if let job = job(for: jobID), let path = job.outputPath,
           FileManager.default.fileExists(atPath: path) {
            guard (try? trashFile(URL(fileURLWithPath: path))) != nil else { return false }
            trashedFile = true
        }
        remove(jobID)
        return trashedFile
    }

    /// Move several jobs' files to the Trash and remove them. Returns how many files were actually
    /// trashed (entries whose file couldn't be trashed are kept; entries with no file are still removed
    /// but not counted).
    @discardableResult
    func moveToTrash(_ ids: [UUID]) -> Int { ids.reduce(0) { $0 + (moveToTrash($1) ? 1 : 0) } }

    /// Remove every terminal (completed/failed/cancelled) job from the list. Files untouched.
    func clearTerminal() {
        let descriptor = FetchDescriptor<DownloadJob>()
        let terminal = ((try? modelContext.fetch(descriptor)) ?? []).filter { $0.state.isTerminal }
        remove(terminal.map(\.id))
    }

    /// Stop everything (app teardown — invariant I3 is enforced via the service's terminateAll).
    func terminateAll() {
        for task in activeTasks.values { task.cancel() }
        watchTask?.cancel()
        watchTask = nil
        networkTask?.cancel()
        networkTask = nil
        folderWatcher.stop()
        Task { await service.terminateAll() }
    }

    /// On launch, any job left mid-flight by a crash/quit is reset to queued so it can resume. Only
    /// jobs that are NOT actually running are reset: a live download also has `state == .downloading`,
    /// so without the `activeTasks[job.id] == nil` guard a second call (e.g. opening a New Window,
    /// which re-runs the per-window launch `.task`) would re-queue a live job and `start()` would spawn
    /// a duplicate process for it (M1).
    func resumeInterruptedJobs() {
        let downloadingRaw = DownloadState.downloading.rawValue
        let descriptor = FetchDescriptor<DownloadJob>(
            predicate: #Predicate { $0.stateRaw == downloadingRaw })
        for job in (try? modelContext.fetch(descriptor)) ?? [] where activeTasks[job.id] == nil {
            // A recording cut short by a crash is over: starting it again would record, unattended, a stream
            // the user may have already stopped (ADR-0025).
            if !completeWithLeftoverRecording(job) { job.state = .queued }
        }
        try? modelContext.save()
        // Seed the batch with the jobs we're about to run so the global bar reflects a queue restored
        // at launch, not only what's enqueued this session (ADR-0012). Everything pending is .queued
        // now. Only when there's no batch yet: this runs per-window (`.task`), and a SECOND window
        // mid-batch must NOT clobber the live batch (it would drop the active downloads and reset
        // progress) — guard like the M1 duplicate-Task fix.
        if batchJobs.isEmpty {
            let queuedRaw = DownloadState.queued.rawValue
            let pending = (try? modelContext.fetch(
                FetchDescriptor<DownloadJob>(predicate: #Predicate { $0.stateRaw == queuedRaw }))) ?? []
            batchJobs = Set(pending.map(\.id))
            batchResolved = 0
        }
        pump()
    }

    // MARK: External file changes (ADR-0019)

    /// Begin watching the download folders so an externally moved/deleted file updates the library in
    /// real time. Idempotent and app-only: a second window must not spin up a duplicate watcher (M1),
    /// and unit tests never call this — they drive `revalidateMissingFiles()` directly. Runs an initial
    /// re-scan so deletions that happened while Grabby was closed are caught at launch too.
    func startFileWatching() {
        guard watchTask == nil else { return }
        watchTask = Task { [weak self] in
            guard let changes = self?.folderWatcher.changes else { return }
            for await _ in changes { self?.revalidateMissingFiles() }
        }
        revalidateMissingFiles()   // watchTask is set, so this also points the watcher at the folders
    }

    /// Recompute which completed downloads have lost their file on disk, and keep the FS watcher aimed
    /// at the folders that currently hold finished files. Cheap — one `stat` per completed job — and
    /// safe to call often (launch, app-foreground, every FSEvents tick). Pure with respect to the
    /// watcher in tests: `refreshWatchedDirectories()` no-ops until `startFileWatching()` ran.
    func revalidateMissingFiles() {
        let completed = completedJobsWithOutput()
        let missing = Set(completed.filter { !FileManager.default.fileExists(atPath: $0.path) }
                                   .map(\.id))
        if missing != missingFileJobIDs { missingFileJobIDs = missing }
        refreshWatchedDirectories(from: completed)
    }

    /// All completed jobs that recorded an output path, paired with that path.
    private func completedJobsWithOutput() -> [(id: UUID, path: String)] {
        let completedRaw = DownloadState.completed.rawValue
        let descriptor = FetchDescriptor<DownloadJob>(predicate: #Predicate { $0.stateRaw == completedRaw })
        return ((try? modelContext.fetch(descriptor)) ?? []).compactMap { job in
            job.outputPath.map { (job.id, $0) }
        }
    }

    /// Point the watcher at the distinct parent folders of the finished files. No-op while the watcher
    /// is dormant (before `startFileWatching()` — e.g. in unit tests), so the FSEvents machinery never
    /// spins up where it isn't wanted.
    private func refreshWatchedDirectories(from completed: [(id: UUID, path: String)]? = nil) {
        guard watchTask != nil else { return }
        let jobs = completed ?? completedJobsWithOutput()
        let dirs = Set(jobs.map { ($0.path as NSString).deletingLastPathComponent })
        folderWatcher.setDirectories(dirs)
    }

    /// Of `ids`, the jobs whose downloaded file is actually on disk — the ones a bulk "Move to Trash"
    /// really sends to the Trash (the rest are only removed from the list). Drives the bulk bar's count
    /// and visibility so the confirmation is honest. A missing / non-completed / no-output row is never
    /// trashable (ADR-0019).
    func trashableJobs(among ids: Set<UUID>) -> [UUID] {
        guard !ids.isEmpty else { return [] }
        return completedJobsWithOutput()
            .filter { ids.contains($0.id) && !missingFileJobIDs.contains($0.id) }
            .map(\.id)
    }

    // MARK: Holding the queue (ADR-0024)

    /// Begin following the Mac's network state. Idempotent and app-only, like `startFileWatching()`.
    func startNetworkWatching() {
        guard networkTask == nil else { return }
        networkTask = Task { [weak self] in
            for await path in NWPathMonitor() { self?.networkChanged(isOnline: path.status != .unsatisfied) }
        }
    }

    /// The Mac lost or recovered its network. Recovering it resumes a queue held for that reason; a
    /// refusal by YouTube is not lifted by a network event, so that hold waits for the user.
    func networkChanged(isOnline: Bool) {
        self.isOnline = isOnline
        guard isOnline, hold == .offline else { return }
        hold = nil
        pump()
    }

    /// Count a failed job that isn't coming back and hold the queue once enough of them in a row point at
    /// the network, provided something is left to protect. Call before `finish`, which starts the next one.
    private func countNetworkFailure(message: String) {
        networkFailureStreak += 1
        if networkFailureStreak >= Constants.networkFailuresBeforeHold, !queuedJobs().isEmpty {
            beginHold(.refused(message: message))
        }
    }

    private func beginHold(_ reason: QueueHold) {
        guard hold == nil, !isPaused else { return }
        hold = reason
        if case .refused(let message) = reason {
            Task { await notifier.notifyQueueHeld(message: message) }
        }
    }

    /// A hold and its count only make sense while something waits. Left behind on an emptied queue, they
    /// would keep the next download from starting, or stop the next list at its first failure.
    private func endHoldIfQueueIsEmpty() {
        guard queuedJobs().isEmpty else { return }
        hold = nil
        networkFailureStreak = 0
    }

    // MARK: Scheduling

    private func queuedJobs() -> [DownloadJob] {
        let queuedRaw = DownloadState.queued.rawValue
        let descriptor = FetchDescriptor<DownloadJob>(
            predicate: #Predicate { $0.stateRaw == queuedRaw },
            sortBy: [SortDescriptor(\.createdAt)])
        return (try? modelContext.fetch(descriptor)) ?? []
    }

    /// Whether a download added after `jobID`, queued or already running, goes to another folder: the user has chosen
    /// a new one since. Holding the queue for the old folder would then never let the new ones through: the job that
    /// failed is older, and would stop the queue again at every Resume (ADR-0024).
    private func newerJobsGoElsewhere(than jobID: UUID) -> Bool {
        guard let failed = job(for: jobID) else { return false }
        return (queuedJobs() + activeTasks.keys.compactMap { job(for: $0) }).contains {
            $0.destinationPath != failed.destinationPath && $0.createdAt > failed.createdAt
        }
    }

    /// Start as many queued jobs as the concurrency limit allows.
    private func pump() {
        guard !isPaused, hold == nil else { return }   // dispatch nothing until resume (ADR-0011, ADR-0024)
        for job in queuedJobs() where activeTasks.count < concurrencyLimit {
            start(job)
        }
    }

    private func start(_ job: DownloadJob) {
        // Idempotency guard: never spawn a second Task for a job already running. Without this, any
        // path that resets a live job back to .queued would overwrite the live Task handle in
        // activeTasks, orphaning the original process beyond the reach of cancel()/terminateAll() (L1).
        guard activeTasks[job.id] == nil else { return }
        job.state = .downloading
        try? modelContext.save()
        let jobID = job.id
        let request = job.makeRequest()
        activeTasks[jobID] = Task { [weak self] in
            await self?.run(jobID: jobID, request: request)
        }
    }

    private func run(jobID: UUID, request: DownloadRequest, skipSponsorBlock: Bool = false,
                     attempt: Int = 0) async {
        var producedPath: String?
        do {
            let stream = await service.download(request, jobID: jobID, skipSponsorBlock: skipSponsorBlock)
            for try await event in stream {
                switch event {
                case .progress(let progress):
                    // A removed/cancelling job is going away — don't re-populate its live maps (N14).
                    if cancelRequested.contains(jobID) { continue }
                    // Of a live recording, the row says that it records and for how long: it has no end to measure.
                    liveProgress[jobID] = recordingSince[jobID] == nil ? progress : nil
                    // A video+audio download reports the video stream "finished", then starts a fresh
                    // "downloading" pass for the audio. Clear post-processing on any non-finished tick
                    // so the progress bar reappears instead of being stuck on "Processing…" (R3).
                    if progress.isFinished { postProcessing.insert(jobID) } else { postProcessing.remove(jobID) }
                case .recordingStarted:
                    recordingSince[jobID] = .now
                    liveProgress[jobID] = nil      // left by something fetched before it, like subtitles
                    postProcessing.remove(jobID)
                    announceBatchIfOver()
                case .recordingEnded:
                    recordingSince[jobID] = nil
                case .producedFile(let path):
                    let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty { producedPath = trimmed }   // ignore an empty filepath (N12)
                }
            }
            // Exit 0. A real produced file is kept .completed even if a cancel/pause was requested —
            // the download won the race, so the finished file isn't orphaned on disk nor re-downloaded
            // (T3). A cancel with no output is genuinely cancelled (N16); a pause with no output goes
            // back to the queue (ADR-0011). The "completed" notification is suppressed when the user
            // asked to cancel/pause — it would contradict their intent (V3).
            let wasCancelRequested = cancelRequested.contains(jobID)
            let wasPauseRequested = pauseRequested.contains(jobID)
            if producedPath != nil {
                finish(jobID: jobID, state: .completed, outputPath: producedPath, error: nil,
                       notify: !wasCancelRequested && !wasPauseRequested)
            } else if wasCancelRequested {
                finish(jobID: jobID, state: .cancelled, outputPath: nil, error: nil)
            } else if wasPauseRequested {
                requeue(jobID: jobID)
            } else {
                finish(jobID: jobID, state: .completed, outputPath: nil, error: nil)
            }
        } catch is CancellationError {
            if pauseRequested.contains(jobID), !cancelRequested.contains(jobID) { requeue(jobID: jobID) }
            else { finish(jobID: jobID, state: .cancelled, outputPath: nil, error: nil) }
        } catch {
            // Non-zero exit. yt-dlp traps SIGINT and exits non-zero, so a requested cancel surfaces
            // here — record it as cancelled, not as a failure to report to the user (T2). A paused
            // active download surfaces the same way — return it to the queue (ADR-0011).
            if cancelRequested.contains(jobID) {
                finish(jobID: jobID, state: .cancelled, outputPath: nil, error: nil)
            } else if pauseRequested.contains(jobID) {
                requeue(jobID: jobID)
            } else if let producedPath, YouTubeURL.videoID(from: request.url) != nil
                        || (error as? YTDLPError) == .sponsorBlockUnavailable {
                // yt-dlp delivered the video, complete, and ended with an error because of an extra: SponsorBlock's
                // API (ADR-0010), a subtitle whose download was cut (ADR-0027)… This is the result, and running
                // again would leave a second copy. A page of another site may hold more videos, and the error be
                // about the next one.
                finish(jobID: jobID, state: .completed, outputPath: producedPath, error: nil)
            } else if !skipSponsorBlock, case YTDLPError.sponsorBlockUnavailable = error {
                // Only the optional SponsorBlock post-processor failed: it couldn't reach its API. Re-run ONCE
                // without SponsorBlock so the user still gets the file (sponsor removal simply skipped).
                recordingSince[jobID] = nil
                await run(jobID: jobID, request: request, skipSponsorBlock: true, attempt: attempt)
            } else if request.downloadSubtitles, case YTDLPError.subtitlesUnavailable = error {
                // Go on without the automatic subtitles, which are those YouTube refuses, and then without any:
                // they aren't worth the video (ADR-0027).
                var request = request
                liveProgress[jobID] = nil
                postProcessing.remove(jobID)
                recordingSince[jobID] = nil
                if request.automaticSubtitles { request.automaticSubtitles = false } else { request.downloadSubtitles = false }
                await run(jobID: jobID, request: request, skipSponsorBlock: skipSponsorBlock, attempt: attempt)
            } else if !isOnline, (error as? YTDLPError)?.mayHaveAnotherCause == true {
                // The Mac has no network: not the video's fault, and the rest of the queue would fail the
                // same way. Hold BEFORE requeue(), whose pump() would restart this very job (ADR-0024).
                beginHold(.offline)
                requeue(jobID: jobID)
            } else if let error = error as? YTDLPError, error.stopsTheQueue,
                      !(error.isAboutTheFolder && newerJobsGoElsewhere(than: jobID)) {
                // The whole session is cut off, or nothing can be saved, whatever the video: keep the job and
                // stop at once.
                beginHold(.refused(message: error.localizedDescription))
                requeue(jobID: jobID)
            } else if case YTDLPError.transientDownloadError = error, attempt < Constants.maxAutomaticRetries {
                // A transient YouTube failure (403/429, dropped connection). A fresh attempt re-extracts
                // new stream URLs and almost always succeeds — exactly what the user does by hitting
                // Retry. Back off (escalating) to ease any rate-limiting, then re-run (ADR-0021).
                liveProgress[jobID] = nil
                postProcessing.remove(jobID)
                recordingSince[jobID] = nil
                await backoffSleep(jobID: jobID, retryBackoff * (attempt + 1))
                if cancelRequested.contains(jobID) {
                    finish(jobID: jobID, state: .cancelled, outputPath: nil, error: nil)
                } else if pauseRequested.contains(jobID) {
                    requeue(jobID: jobID)
                } else if !Task.isCancelled {   // (cancelled ⇒ app teardown: leave it to resume next launch)
                    await run(jobID: jobID, request: request, skipSponsorBlock: skipSponsorBlock,
                              attempt: attempt + 1)
                }
            } else {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                // Another site's failure only speaks for itself.
                let affectsQueue = (error as? YTDLPError)?.mayAffectWholeQueue == true
                    && YouTubeURL.isLikelyYouTubeURL(request.url)
                if affectsQueue { countNetworkFailure(message: message) }
                finish(jobID: jobID, state: .failed, outputPath: nil, error: message)
            }
        }
    }

    /// Wait the retry backoff, but wake within ~100 ms if the user cancels or pauses the job. Between
    /// attempts there is NO live child process, so `service.cancel` can't interrupt this — and we must
    /// not `Task.cancel()` the run Task either (that would break the SIGINT-cleanup path of a real
    /// in-flight download). So we poll the request sets in short slices instead. `.zero` backoff (tests)
    /// returns at once (ADR-0021).
    private func backoffSleep(jobID: UUID, _ total: Duration) async {
        var remaining = total
        let slice = Duration.milliseconds(100)
        while remaining > .zero {
            if cancelRequested.contains(jobID) || pauseRequested.contains(jobID) || Task.isCancelled { return }
            let step = min(slice, remaining)
            do { try await Task.sleep(for: step) } catch { return }
            remaining -= step
        }
    }

    private func finish(jobID: UUID, state: DownloadState, outputPath: String?, error: String?,
                        notify: Bool = true) {
        activeTasks[jobID] = nil
        liveProgress[jobID] = nil
        postProcessing.remove(jobID)
        recordingSince[jobID] = nil
        cancelRequested.remove(jobID)
        pauseRequested.remove(jobID)   // a paused job that won the race to a produced file ends here too
        missingFileJobIDs.remove(jobID)   // fresh terminal result supersedes any stale "missing" mark

        if let job = job(for: jobID) {
            job.state = state
            job.outputPath = outputPath
            job.errorMessage = error
            job.completedAt = .now
            if let outputPath { job.fileSizeBytes = Self.fileSize(atPath: outputPath) }
            try? modelContext.save()

            switch state {
            case .completed where notify:
                unannounced[jobID] = .completed(title: job.title)
            case .failed where notify:
                unannounced[jobID] = .failed(title: job.title, message: error ?? String(localized: "The download failed."))
            default: break
            }
        }
        if state == .completed {
            networkFailureStreak = 0      // YouTube does serve this network (ADR-0024)
            refreshWatchedDirectories()   // watch the new file's folder (ADR-0019)
        }
        batchDidResolve(jobID)   // count this terminal job toward the batch bar (ADR-0012)
        announceBatchIfOver()
        endHoldIfQueueIsEmpty()
        if removeWhenFinished.remove(jobID) != nil { remove(jobID) }
        pump()
    }

    /// Return a paused active job to the queue (cleared, like a fresh `retry`), so resume re-downloads
    /// it. Unlike `finish` it lands on `.queued` (non-terminal). It still calls `pump()`, which no-ops
    /// while paused but re-dispatches this job if a fast pause→resume un-paused us before this ran
    /// (otherwise the requeued job would sit idle until the next pump) (ADR-0011).
    private func requeue(jobID: UUID) {
        if removeWhenFinished.contains(jobID) {
            return finish(jobID: jobID, state: .cancelled, outputPath: nil, error: nil)
        }
        activeTasks[jobID] = nil
        liveProgress[jobID] = nil
        postProcessing.remove(jobID)
        recordingSince[jobID] = nil
        pauseRequested.remove(jobID)
        cancelRequested.remove(jobID)
        missingFileJobIDs.remove(jobID)
        if let job = job(for: jobID) {
            job.state = .queued
            job.errorMessage = nil
            job.outputPath = nil
            job.completedAt = nil
            try? modelContext.save()
        }
        pump()
    }

    // MARK: Batch progress bookkeeping (ADR-0012)

    /// A batch job reached a terminal state (counts as 1.0 in the bar).
    private func batchDidResolve(_ jobID: UUID) {
        guard batchJobs.contains(jobID) else { return }
        batchResolved += 1
        pruneBatchIfDrained()
    }

    /// A terminal batch job became non-terminal again (retry re-queues it), or a brand-new job started
    /// a/extended the batch.
    private func batchDidUnresolve(_ jobID: UUID) {
        if batchJobs.contains(jobID) { batchResolved -= 1 } else { batchJobs.insert(jobID) }
    }

    /// A batch job was removed from the list.
    private func batchDidRemove(_ jobID: UUID, wasTerminal: Bool) {
        guard batchJobs.remove(jobID) != nil else { return }
        if wasTerminal { batchResolved -= 1 }
        pruneBatchIfDrained()
    }

    /// When every batch job is resolved (nothing left downloading/queued), the batch is done — clear it
    /// so the bar hides and the next enqueue starts a fresh batch.
    private func pruneBatchIfDrained() {
        if !batchJobs.isEmpty, batchResolved >= batchJobs.count {
            batchJobs.removeAll()
            batchResolved = 0
        }
    }

    /// Tell the user how the batch ended, once: a list can have hundreds of videos. A live recording can go on
    /// for hours, so the rest of the batch doesn't wait for it.
    private func announceBatchIfOver() {
        let recordings = recordingSince.keys.count { batchJobs.contains($0) }
        guard batchJobs.count - batchResolved <= recordings, let only = unannounced.values.first else { return }
        let outcomes = unannounced.values
        let completed = outcomes.count { if case .completed = $0 { true } else { false } }
        let failed = outcomes.count - completed
        unannounced = [:]
        Task { [notifier] in
            switch only {
            case _ where completed + failed > 1: await notifier.notifyBatchFinished(completed: completed, failed: failed)
            case .completed(let title): await notifier.notifyCompleted(title: title)
            case .failed(let title, let message): await notifier.notifyFailed(title: title, message: message)
            }
        }
    }

    // MARK: Helpers

    func job(for id: UUID) -> DownloadJob? {
        var descriptor = FetchDescriptor<DownloadJob>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? modelContext.fetch(descriptor).first
    }

    private static func fileSize(atPath path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? Int
    }
}
