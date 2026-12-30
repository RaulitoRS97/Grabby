//
//  DownloadManagerConcurrencyTests.swift
//  GrabbyTests
//
//  The full calibrated-constant pattern for `maxConcurrentDownloads`: canonical value, boundary
//  (the cap actually caps), and dynamic binding (the manager reads the injected limit, not a
//  hardcoded number). See docs/pruebas.md and docs/invariantes.md (Tabla 2).
//

import Foundation
import SwiftData
import Testing
@testable import Grabby

/// A YTDLPServicing whose downloads stay "in flight" until the test releases them, so we can observe
/// exactly how many run concurrently.
@MainActor
final class FakeYTDLPService: YTDLPServicing {
    private var continuations: [UUID: AsyncThrowingStream<DownloadEvent, Error>.Continuation] = [:]

    /// Optional canned responses for the metadata/playlist probes (nil ⇒ throw `metadataUnavailable`).
    var stubMetadata: VideoMetadata?
    var stubPlaylist: PlaylistMetadata?
    /// Hooks invoked inside the probe (simulating work happening "during the await"), so tests can
    /// mutate caller state mid-flight.
    var onFetchMetadata: (@MainActor () -> Void)?
    var onFetchPlaylist: (@MainActor () -> Void)?
    /// Per-URL playlist result for the channel-fallback tests (ADR-0013): return a playlist (possibly
    /// empty) for that URL, throw to simulate a missing `/videos` tab, or return nil to fall through to
    /// `stubPlaylist`. Lets a test make `/videos` and the bare root resolve differently.
    var playlistResultFor: ((String) throws -> PlaylistMetadata?)?
    /// URLs passed to `fetchPlaylist`, in order — so tests can assert WHICH URLs were probed and in
    /// what order (e.g. the `/videos`→root fallback sequence).
    private(set) var fetchedPlaylistURLs: [String] = []

    /// Number of downloads currently open.
    var inFlight: Int { continuations.count }
    func isInFlight(_ jobID: UUID) -> Bool { continuations[jobID] != nil }

    /// When true, the first attempt (skipSponsorBlock == false) fails with `.sponsorBlockUnavailable`;
    /// the retry (skipSponsorBlock == true) opens a normal stream. Pins the SponsorBlock retry path.
    var stubSponsorBlockFailure = false
    private(set) var sponsorBlockAttempts = 0
    /// When > 0, the first N `download` calls finish with `.transientDownloadError` (a 403); later calls
    /// open a normal stream. Pins the automatic-retry path (ADR-0021).
    var stubTransientFailures = 0
    /// Total `download` calls across (re-)attempts, so a test can assert a permanent error is NOT retried.
    private(set) var downloadCalls = 0
    /// What each of them asked for.
    private(set) var requests: [DownloadRequest] = []

    func download(_ request: DownloadRequest, jobID: UUID, skipSponsorBlock: Bool) async -> AsyncThrowingStream<DownloadEvent, Error> {
        let (stream, continuation) = AsyncThrowingStream<DownloadEvent, Error>.makeStream()
        downloadCalls += 1
        requests.append(request)
        if stubSponsorBlockFailure && !skipSponsorBlock {
            sponsorBlockAttempts += 1
            continuation.finish(throwing: YTDLPError.sponsorBlockUnavailable)
            return stream
        }
        if downloadCalls <= stubTransientFailures {
            continuation.finish(throwing: YTDLPError.transientDownloadError("HTTP Error 403: Forbidden"))
            return stream
        }
        continuations[jobID] = continuation
        return stream
    }

    /// Test control: push a progress sample (e.g. "finished" then "downloading") into a live download.
    func emitProgress(jobID: UUID, status: String) {
        continuations[jobID]?.yield(.progress(DownloadProgress(
            status: status, downloadedBytes: 1, totalBytes: 2, speedBytesPerSecond: nil, etaSeconds: nil)))
    }

    /// Test control: push any event into a live download.
    func emit(_ event: DownloadEvent, jobID: UUID) { continuations[jobID]?.yield(event) }

    /// When false, a cancel is only a request, like stopping a live recording: the test ends the stream.
    var cancelEndsTheStream = true

    func cancel(jobID: UUID) async {
        guard cancelEndsTheStream else { return }
        continuations[jobID]?.finish(throwing: CancellationError())
        continuations[jobID] = nil
    }

    func terminateAll() async {
        for continuation in continuations.values { continuation.finish(throwing: CancellationError()) }
        continuations.removeAll()
    }

    func fetchMetadata(url: String) async throws -> VideoMetadata {
        onFetchMetadata?()
        if let stubMetadata { return stubMetadata }
        throw YTDLPError.metadataUnavailable
    }

    func fetchPlaylist(url: String) async throws -> PlaylistMetadata {
        onFetchPlaylist?()
        fetchedPlaylistURLs.append(url)
        if let playlistResultFor, let result = try playlistResultFor(url) { return result }
        if let stubPlaylist { return stubPlaylist }
        throw YTDLPError.metadataUnavailable
    }

    func setGlobalArguments(_ arguments: [String]) async {}

    /// Test control: finish a download successfully.
    func complete(jobID: UUID) {
        completeWithPath(jobID: jobID, path: "/tmp/grabby/\(jobID).mp4")
    }

    /// Test control: finish a download successfully with an explicit produced-file path.
    func completeWithPath(jobID: UUID, path: String) {
        continuations[jobID]?.yield(.producedFile(path: path))
        continuations[jobID]?.finish()
        continuations[jobID] = nil
    }

    /// Test control: finish the stream successfully with NO produced-file event (exit 0, no output).
    func finishWithoutFile(jobID: UUID) {
        continuations[jobID]?.finish()
        continuations[jobID] = nil
    }

    /// Test control: finish the stream with a (non-cancellation) error, like a non-zero yt-dlp exit.
    func failStream(jobID: UUID, error: Error) {
        continuations[jobID]?.finish(throwing: error)
        continuations[jobID] = nil
    }
}

/// Records notifier calls so tests can assert whether a completion notification fired.
@MainActor
final class RecordingNotifier: DownloadNotifying {
    var completed: [String] = []
    var failed: [String] = []
    func notifyCompleted(title: String) async { completed.append(title) }
    func notifyFailed(title: String, message: String) async { failed.append(message) }
    var batches: [[Int]] = []
    func notifyBatchFinished(completed: Int, failed: Int) async { batches.append([completed, failed]) }
    var held: [String] = []
    func notifyQueueHeld(message: String) async { held.append(message) }
}

@MainActor
struct DownloadManagerConcurrencyTests {

    private func makeManager(limit: Int) throws -> (DownloadManager, FakeYTDLPService, ModelContainer) {
        let container = try ModelContainer(
            for: DownloadJob.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let fake = FakeYTDLPService()
        // .zero backoff so the automatic-retry path runs instantly in tests (ADR-0021).
        let manager = DownloadManager(modelContext: container.mainContext, service: fake,
                                      concurrencyLimit: limit, retryBackoff: .zero)
        return (manager, fake, container)
    }

    private func enqueue(_ manager: DownloadManager, count: Int) -> [DownloadJob] {
        (0..<count).map { i in
            let request = DownloadRequest(url: "https://example.com/v\(i)",
                                          destinationDirectory: URL(fileURLWithPath: "/tmp/grabby"))
            return manager.enqueue(request, title: "Job \(i)")
        }
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool, iterations: Int = 2000) async {
        for _ in 0..<iterations {
            if predicate() { return }
            await Task.yield()
        }
    }

    // MARK: canonical

    @Test func maxConcurrentDownloadsIsSix() {
        #expect(Constants.maxConcurrentDownloads == 6)
        #expect(Constants.defaultConcurrentDownloads == 1)
    }

    // MARK: boundary — with a limit of 3 and 4 jobs, exactly 3 run; finishing one starts the 4th.

    @Test func limitOfThreeRunsExactlyThree() async throws {
        let (manager, fake, container) = try makeManager(limit: 3)
        _ = container
        let jobs = enqueue(manager, count: 4)

        await waitUntil { fake.inFlight == 3 }
        #expect(manager.activeCount == 3)
        #expect(jobs.filter { $0.state == .downloading }.count == 3)
        #expect(jobs.filter { $0.state == .queued }.count == 1)

        let running = jobs.first { $0.state == .downloading }!
        fake.complete(jobID: running.id)

        await waitUntil { running.state == .completed && fake.inFlight == 3 }
        #expect(running.state == .completed)
        #expect(manager.activeCount == 3)                       // the queued 4th took the free slot
        #expect(jobs.filter { $0.state == .downloading }.count == 3)
    }

    // MARK: boundary — the hard cap clamps an over-large user setting.

    @Test func limitIsClampedToHardCap() async throws {
        let cap = Constants.maxConcurrentDownloads
        let (manager, fake, container) = try makeManager(limit: cap + 10)
        _ = container
        #expect(manager.concurrencyLimit == cap)               // clamped to the hard cap

        _ = enqueue(manager, count: cap + 2)
        await waitUntil { fake.inFlight == cap }
        #expect(manager.activeCount == cap)                    // never more than the cap, even asked higher
    }

    // MARK: binding — the manager reads the injected limit, not a hardcoded 3.

    @Test func respectsInjectedLimitOfTwo() async throws {
        let (manager, fake, container) = try makeManager(limit: 2)
        _ = container
        #expect(manager.concurrencyLimit == 2)

        let jobs = enqueue(manager, count: 3)
        await waitUntil { fake.inFlight == 2 }
        #expect(manager.activeCount == 2)
        #expect(jobs.filter { $0.state == .downloading }.count == 2)
        #expect(jobs.filter { $0.state == .queued }.count == 1)
    }

    // MARK: T3 — a cancel that loses the race to a produced file is COMPLETED (file kept), not orphaned.

    @Test func cancelButFileAlreadyProducedIsCompleted() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 1)
        await waitUntil { fake.inFlight == 1 }
        let running = jobs[0]

        manager.cancel(running.id)              // user requests cancel…
        fake.complete(jobID: running.id)        // …but yt-dlp already produced the final file (race)

        await waitUntil { running.state.isTerminal }
        #expect(running.state == .completed)    // T3: not orphaned as cancelled
        #expect(running.outputPath != nil)
    }

    // MARK: N16 — a cancel with no produced output is cancelled.

    @Test func cancelWithNoOutputIsCancelled() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 1)
        await waitUntil { fake.inFlight == 1 }
        let running = jobs[0]

        manager.cancel(running.id)
        fake.finishWithoutFile(jobID: running.id)   // exit 0, no file produced
        await waitUntil { running.state.isTerminal }
        #expect(running.state == .cancelled)
    }

    /// The user's last word is that they don't want it: a pause around it must not bring it back. yt-dlp usually ends an
    /// interrupted run with an error of its own (T2).
    @Test(arguments: [true, false], [true, false])
    func aCancelWinsOverAPause(pausedFirst: Bool, exitsWithError: Bool) async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        fake.cancelEndsTheStream = false
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }
        if pausedFirst { manager.setPaused(true) }
        manager.cancel(job.id)
        if !pausedFirst { manager.setPaused(true) }
        fake.failStream(jobID: job.id, error: exitsWithError ? YTDLPError.downloadFailed("interrupted") : CancellationError())
        await waitUntil { !manager.isActive(job.id) }
        #expect(job.state == .cancelled)
    }

    // MARK: V3 — a cancel that completes (file produced) does NOT post a completion notification.

    @Test(arguments: [false, true])
    func cancelCompletedRaceDoesNotNotify(byPausing: Bool) async throws {
        let container = try ModelContainer(for: DownloadJob.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let fake = FakeYTDLPService()
        let notifier = RecordingNotifier()
        let manager = DownloadManager(modelContext: container.mainContext, service: fake,
                                      notifier: notifier, concurrencyLimit: 1)
        let job = manager.enqueue(DownloadRequest(url: "https://x", destinationDirectory: URL(fileURLWithPath: "/tmp/grabby")),
                                  title: "Job")
        await waitUntil { fake.inFlight == 1 }

        if byPausing { manager.setPaused(true) } else { manager.cancel(job.id) }
        fake.complete(jobID: job.id)            // file produced → .completed (T3)
        await waitUntil { job.state.isTerminal }
        for _ in 0..<30 { await Task.yield() }   // let any notifier Task run
        #expect(job.state == .completed)
        #expect(notifier.completed.isEmpty)      // V3: no "complete" notification after a cancel or a pause
    }

    @Test func normalCompletionNotifies() async throws {
        let container = try ModelContainer(for: DownloadJob.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let fake = FakeYTDLPService()
        let notifier = RecordingNotifier()
        let manager = DownloadManager(modelContext: container.mainContext, service: fake,
                                      notifier: notifier, concurrencyLimit: 1)
        let job = manager.enqueue(DownloadRequest(url: "https://x", destinationDirectory: URL(fileURLWithPath: "/tmp/grabby")),
                                  title: "Job")
        await waitUntil { fake.inFlight == 1 }

        fake.complete(jobID: job.id)             // normal completion
        await waitUntil { !notifier.completed.isEmpty }
        #expect(notifier.completed == ["Job"])
    }

    // MARK: ADR-0012 — a batch is announced once, when it ends, and not download by download.

    private func makeNotified(limit: Int = 1) throws -> (DownloadManager, FakeYTDLPService, RecordingNotifier) {
        let container = try ModelContainer(for: DownloadJob.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.stores.append(container)
        let fake = FakeYTDLPService(), notifier = RecordingNotifier()
        fake.cancelEndsTheStream = false
        return (DownloadManager(modelContext: container.mainContext, service: fake, notifier: notifier,
                                concurrencyLimit: limit), fake, notifier)
    }
    /// Kept for the whole run, so that a download that ends after its test doesn't touch a freed store.
    private static var stores: [ModelContainer] = []

    @Test func aBatchIsAnnouncedOnceWhenItEnds() async throws {
        let (manager, fake, notifier) = try makeNotified()
        let jobs = enqueue(manager, count: 4)
        for (index, job) in jobs.enumerated() {
            await waitUntil { fake.isInFlight(job.id) }
            #expect(notifier.batches.isEmpty)
            if index == 1 { fake.failStream(jobID: job.id, error: YTDLPError.downloadFailed("private")) }
            else if index == 2 { manager.cancel(job.id); fake.failStream(jobID: job.id, error: CancellationError()) }
            else { fake.complete(jobID: job.id) }
        }
        await waitUntil { !notifier.batches.isEmpty }
        #expect(notifier.batches == [[2, 1]])                   // the cancelled one isn't news
        #expect(notifier.completed.isEmpty && notifier.failed.isEmpty)
    }

    /// Whatever ends the wait: removing the last one, or that only a recording, which can take hours, is left.
    @Test(arguments: [true, false])
    func theRestOfTheBatchIsAnnouncedWithoutWaiting(byRemoving: Bool) async throws {
        let (manager, fake, notifier) = try makeNotified()
        let jobs = enqueue(manager, count: 3)
        for job in jobs.prefix(2) {
            await waitUntil { fake.isInFlight(job.id) }
            fake.complete(jobID: job.id)
        }
        await waitUntil { fake.isInFlight(jobs[2].id) }
        #expect(notifier.batches.isEmpty)
        let last = jobs[2].id
        if byRemoving { manager.remove(last) } else { fake.emit(.recordingStarted, jobID: last) }
        await waitUntil { !notifier.batches.isEmpty }
        #expect(notifier.batches == [[2, 0]])

        fake.complete(jobID: last)
        await waitUntil { !manager.isActive(last) && (byRemoving || !notifier.completed.isEmpty) }
        for _ in 0..<30 { await Task.yield() }                       // time for one that shouldn't come
        #expect(notifier.completed.count == (byRemoving ? 0 : 1))    // the recording has its own
    }

    /// One download on its own is told by name, and a failure with its reason.
    @Test func aFailureOnItsOwnIsAnnouncedWithItsMessage() async throws {
        let (manager, fake, notifier) = try makeNotified()
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.isInFlight(job.id) }
        fake.failStream(jobID: job.id, error: YTDLPError.downloadFailed("private"))
        await waitUntil { !notifier.failed.isEmpty }
        #expect(notifier.failed == ["private"])
        #expect(notifier.completed.isEmpty && notifier.batches.isEmpty)
    }

    /// A recording that was already going on when the others ended: they don't wait for it either.
    @Test func aRecordingThatBeganFirstDoesNotDelayTheRest() async throws {
        let (manager, fake, notifier) = try makeNotified(limit: 2)
        let jobs = enqueue(manager, count: 3)
        await waitUntil { fake.inFlight == 2 }
        fake.emit(.recordingStarted, jobID: jobs[0].id)
        await waitUntil { manager.recordingSince[jobs[0].id] != nil }
        for job in jobs.dropFirst() {
            await waitUntil { fake.isInFlight(job.id) }
            fake.complete(jobID: job.id)
        }
        await waitUntil { !notifier.batches.isEmpty }
        #expect(notifier.batches == [[2, 0]] && manager.isActive(jobs[0].id))
    }

    /// Cancelling the one that was left ends the batch too.
    @Test func cancellingTheLastOneAnnouncesTheRest() async throws {
        let (manager, fake, notifier) = try makeNotified()
        let jobs = enqueue(manager, count: 3)
        for job in jobs.prefix(2) {
            await waitUntil { fake.isInFlight(job.id) }
            fake.complete(jobID: job.id)
        }
        await waitUntil { fake.isInFlight(jobs[2].id) }
        manager.cancel(jobs[2].id)
        fake.failStream(jobID: jobs[2].id, error: CancellationError())
        await waitUntil { !notifier.batches.isEmpty }
        #expect(notifier.batches == [[2, 0]])
    }

    /// Tried again before the batch ended, a failure is no longer one.
    @Test func aRetriedFailureCountsOnce() async throws {
        let (manager, fake, notifier) = try makeNotified()
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.isInFlight(jobs[0].id) }
        fake.failStream(jobID: jobs[0].id, error: YTDLPError.downloadFailed("x"))
        await waitUntil { fake.isInFlight(jobs[1].id) }
        manager.retry(jobs[0].id)
        fake.complete(jobID: jobs[1].id)
        await waitUntil { fake.isInFlight(jobs[0].id) }
        fake.complete(jobID: jobs[0].id)
        await waitUntil { !notifier.batches.isEmpty }
        #expect(notifier.batches == [[2, 0]])
    }

    @Test func aRetriedFailureThatIsCancelledDoesNotCount() async throws {
        let (manager, fake, notifier) = try makeNotified()
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.isInFlight(jobs[0].id) }
        fake.failStream(jobID: jobs[0].id, error: YTDLPError.downloadFailed("x"))
        await waitUntil { fake.isInFlight(jobs[1].id) }
        manager.retry(jobs[0].id)
        manager.cancel(jobs[0].id)
        fake.complete(jobID: jobs[1].id)
        await waitUntil { !notifier.completed.isEmpty || !notifier.batches.isEmpty }
        #expect(notifier.completed.count == 1 && notifier.batches.isEmpty)
    }

    // MARK: The Mac stays awake while something downloads, and only then.

    @Test func theMacIsKeptAwakeWhileDownloading() async throws {
        let container = try ModelContainer(for: DownloadJob.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        Self.stores.append(container)
        let fake = FakeYTDLPService()
        var changes: [Bool] = []
        let manager = DownloadManager(modelContext: container.mainContext, service: fake, concurrencyLimit: 2,
                                      setBusy: { changes.append($0) })
        #expect(changes.isEmpty)
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 2 }
        #expect(changes == [true])                              // once, not per download
        fake.complete(jobID: jobs[0].id)
        await waitUntil { !manager.isActive(jobs[0].id) }
        #expect(changes == [true])
        manager.setPaused(true)                                 // nothing runs while paused
        await waitUntil { manager.activeCount == 0 }
        #expect(changes == [true, false])
    }

    // MARK: T2 — a cancel where yt-dlp exits non-zero is cancelled, not failed.

    @Test func cancelThenNonZeroExitIsCancelledNotFailed() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 1)
        await waitUntil { fake.inFlight == 1 }
        let running = jobs[0]

        manager.cancel(running.id)
        fake.failStream(jobID: running.id, error: YTDLPError.downloadFailed("interrupted"))
        await waitUntil { running.state.isTerminal }
        #expect(running.state == .cancelled)    // T2: not .failed
        #expect(running.errorMessage == nil)
    }

    // MARK: N12 — an empty produced-file path is not stored as the output path.

    @Test func emptyProducedPathIsIgnored() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 1)
        await waitUntil { fake.inFlight == 1 }
        let job = jobs[0]

        fake.completeWithPath(jobID: job.id, path: "")   // yt-dlp edge: empty %(filepath)s
        await waitUntil { job.state.isTerminal }
        #expect(job.state == .completed)
        #expect(job.outputPath == nil)                   // N12: "" not stored as a path
    }

    // MARK: N14 — removing a running job stops late progress ticks from re-populating its maps.

    @Test func removeStopsProgressRepopulation() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 1)
        await waitUntil { fake.inFlight == 1 }
        let id = jobs[0].id

        manager.remove(id)                               // deletes + cancels (sets cancelRequested)
        fake.emitProgress(jobID: id, status: "downloading")   // a late tick before SIGINT lands
        for _ in 0..<20 { await Task.yield() }
        #expect(manager.progress(for: id) == nil)        // N14: not re-populated for a removed job
    }

    // MARK: cancellation marks the job cancelled and frees the slot.

    @Test func cancellingARunningJobFreesItsSlot() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }

        let running = jobs.first { $0.state == .downloading }!
        manager.cancel(running.id)

        await waitUntil { running.state == .cancelled && fake.inFlight == 1 }
        #expect(running.state == .cancelled)
        #expect(manager.activeCount == 1)                       // the second job started
    }

    // MARK: M5 — retry re-queues a terminal job, clears its stale error/output, and starts it.

    @Test func retryRequeuesFailedJobAndClearsError() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }
        fake.failStream(jobID: job.id, error: YTDLPError.downloadFailed("boom"))
        await waitUntil { job.state == .failed }
        #expect(job.errorMessage != nil)

        manager.retry(job.id)
        await waitUntil { fake.inFlight == 1 }
        #expect(job.state == .downloading)        // re-queued and restarted on the free slot
        #expect(job.errorMessage == nil)          // stale error cleared
        #expect(job.outputPath == nil)
    }

    @Test func retryOnRunningJobIsNoOp() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }
        manager.retry(job.id)                     // not terminal → the isTerminal guard rejects it
        for _ in 0..<20 { await Task.yield() }
        #expect(job.state == .downloading)
        #expect(fake.inFlight == 1)               // no second start
    }

    @Test func retryRequeuesCancelledJob() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }
        manager.cancel(job.id)
        await waitUntil { job.state == .cancelled }
        manager.retry(job.id)
        await waitUntil { fake.inFlight == 1 }
        #expect(job.state == .downloading)
    }

    // MARK: L15 — launch recovery resets only genuinely-interrupted .downloading jobs.

    @Test func resumeResetsOnlyInterruptedDownloadingJobs() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        func insert(_ state: DownloadState) -> DownloadJob {
            let job = DownloadJob(sourceURL: "u", title: state.rawValue, kind: .video, qualityHeight: 1080,
                                  allowAV1VP9: false, audioBitrateKbps: 192,
                                  destinationPath: "/tmp/grabby", state: state)
            container.mainContext.insert(job)
            return job
        }
        let interrupted = insert(.downloading)   // crashed mid-download: state .downloading, NO live task
        let completed = insert(.completed)
        let failed = insert(.failed)
        try container.mainContext.save()

        manager.resumeInterruptedJobs()
        await waitUntil { fake.inFlight == 1 }
        #expect(interrupted.state == .downloading)   // re-queued then restarted on the free slot
        #expect(completed.state == .completed)        // untouched
        #expect(failed.state == .failed)              // untouched
        #expect(fake.inFlight == 1)
    }

    // MARK: M1 — resume must NOT duplicate a job that is actually running.

    @Test func resumeDoesNotDuplicateALiveDownload() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]   // running: in activeTasks, state .downloading
        await waitUntil { fake.inFlight == 1 }

        manager.resumeInterruptedJobs()           // would re-queue+restart it without the guard (M1/L1)
        for _ in 0..<30 { await Task.yield() }
        #expect(job.state == .downloading)         // not reset to queued
        #expect(fake.inFlight == 1)                // no duplicate process
        #expect(manager.activeCount == 1)          // no duplicate task
    }

    // MARK: SponsorBlock API outage → retry WITHOUT SponsorBlock so the download still succeeds.

    @Test func sponsorBlockApiFailureRetriesWithoutItAndCompletes() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        fake.stubSponsorBlockFailure = true
        let job = enqueue(manager, count: 1)[0]

        // First attempt fails with .sponsorBlockUnavailable; the manager re-runs with skipSponsorBlock,
        // which opens a normal stream.
        await waitUntil { fake.inFlight == 1 }
        #expect(fake.sponsorBlockAttempts == 1)    // it DID try with SponsorBlock first
        #expect(job.state == .downloading)         // not failed — degraded, still going

        fake.complete(jobID: job.id)
        await waitUntil { job.state == .completed }
        #expect(job.state == .completed)           // graceful degrade: the file downloaded anyway
        #expect(job.errorMessage == nil)
    }

    /// yt-dlp delivers the file and only then reports that API as an error: running again would leave a second copy.
    @Test func sponsorBlockApiFailureAfterTheFileKeepsIt() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }
        fake.emit(.producedFile(path: "/tmp/grabby/v.mp4"), jobID: job.id)
        fake.failStream(jobID: job.id, error: YTDLPError.sponsorBlockUnavailable)
        await waitUntil { job.state.isTerminal }
        #expect(job.state == .completed && job.outputPath == "/tmp/grabby/v.mp4")
        #expect(fake.downloadCalls == 1)
    }

    /// The same with any other error, like that of a subtitle whose download was cut, when the link is one video. With
    /// the disk almost full by then, that error arrives as a full disk.
    @Test(arguments: [YTDLPError.transientDownloadError("x"), .downloadFailed("x"), .diskFull])
    func anErrorAfterTheVideoWasDeliveredKeepsIt(error: YTDLPError) async throws {
        let (manager, fake, notifier) = try makeNotified()
        let job = manager.enqueue(DownloadRequest(url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
                                                  destinationDirectory: URL(fileURLWithPath: "/tmp/grabby")), title: "Job")
        await waitUntil { fake.inFlight == 1 }
        fake.emit(.producedFile(path: "/tmp/grabby/v.mp4"), jobID: job.id)
        fake.failStream(jobID: job.id, error: error)
        await waitUntil { job.state.isTerminal }
        #expect(job.state == .completed && job.outputPath == "/tmp/grabby/v.mp4" && job.errorMessage == nil)
        #expect(fake.downloadCalls == 1)
        await waitUntil { !notifier.completed.isEmpty }
        #expect(notifier.completed == ["Job"] && notifier.failed.isEmpty)
    }

    /// But a page of another site may hold several videos: one delivered says nothing about the one that failed.
    @Test func anErrorOnAPageWithSeveralVideosIsStillAFailure() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }
        fake.emit(.producedFile(path: "/tmp/grabby/v.mp4"), jobID: job.id)
        fake.failStream(jobID: job.id, error: YTDLPError.downloadFailed("x"))
        await waitUntil { job.state.isTerminal }
        #expect(job.state == .failed && job.errorMessage == "x")
    }

    // MARK: ADR-0027 — a subtitle that YouTube refuses doesn't cost the video.

    /// First without the automatic ones, which are those that YouTube refuses, and then without any.
    @Test func aRefusedSubtitleDoesNotCostTheVideo() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = manager.enqueue(DownloadRequest(url: "https://x", destinationDirectory: URL(fileURLWithPath: "/tmp/grabby"),
                                                  downloadSubtitles: true, subtitleLanguage: "es"), title: "Job")
        for attempt in 1...2 {
            await waitUntil { fake.downloadCalls == attempt && fake.inFlight == 1 }
            fake.failStream(jobID: job.id, error: YTDLPError.subtitlesUnavailable)
        }
        await waitUntil { fake.downloadCalls == 3 && fake.inFlight == 1 }
        #expect(fake.requests.map(\.downloadSubtitles) == [true, true, false])
        #expect(fake.requests.map(\.automaticSubtitles) == [true, false, false])

        fake.complete(jobID: job.id)
        await waitUntil { job.state.isTerminal }
        #expect(job.state == .completed)
        #expect(job.downloadSubtitles)                // downloading it again asks for them again
    }

    private func enqueueWithSubtitles(_ manager: DownloadManager) -> DownloadJob {
        manager.enqueue(DownloadRequest(url: "https://x", destinationDirectory: URL(fileURLWithPath: "/tmp/grabby"),
                                        downloadSubtitles: true, subtitleLanguage: "es"), title: "Job")
    }

    /// The runs that a refused subtitle costs neither use up the automatic retries of the video nor renew them. And no
    /// run asks again for what was refused, nor for a SponsorBlock whose API is down.
    @Test func theRunsWithoutSubtitlesAreNotAutomaticRetries() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        fake.stubSponsorBlockFailure = true               // costs the first run, which isn't a retry either
        let job = enqueueWithSubtitles(manager)
        let blocked = YTDLPError.transientDownloadError("403")
        let errors = [blocked, .subtitlesUnavailable, blocked, .subtitlesUnavailable]
            + Array(repeating: blocked, count: Constants.maxAutomaticRetries - 1)
        for (index, error) in errors.enumerated() {
            await waitUntil { fake.downloadCalls == index + 2 && fake.inFlight == 1 }
            #expect(fake.downloadCalls == index + 2 && job.state == .downloading)
            fake.failStream(jobID: job.id, error: error)
        }
        await waitUntil { job.state.isTerminal || fake.inFlight == 1 }
        #expect(job.state == .failed && fake.downloadCalls == errors.count + 1 && fake.sponsorBlockAttempts == 1)
        #expect(fake.requests.prefix(5).map(\.automaticSubtitles) == [true, true, true, false, false])
        #expect(fake.requests.dropFirst(5).allSatisfy { !$0.downloadSubtitles })
    }

    /// Until the new run reports something, its row can't go on with the "Processing…" of the previous one, left by a
    /// subtitle that did arrive.
    @Test(arguments: [YTDLPError.subtitlesUnavailable, .transientDownloadError("403")])
    func aNewRunDoesNotShowTheProgressOfThePreviousOne(error: YTDLPError) async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueueWithSubtitles(manager)
        await waitUntil { fake.inFlight == 1 }
        fake.emitProgress(jobID: job.id, status: "finished")
        await waitUntil { manager.isPostProcessing(job.id) }
        #expect(manager.isPostProcessing(job.id) && manager.progress(for: job.id) != nil)
        fake.failStream(jobID: job.id, error: error)
        await waitUntil { fake.downloadCalls == 2 && fake.inFlight == 1 }
        #expect(fake.downloadCalls == 2)
        #expect(!manager.isPostProcessing(job.id) && manager.progress(for: job.id) == nil)
    }

    // MARK: ADR-0021 — transient (403/429/network) failures are auto-retried; permanent ones aren't.

    @Test func transientFailureIsAutoRetriedThenCompletes() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        fake.stubTransientFailures = 2           // first two attempts 403; the third opens a stream
        let job = enqueue(manager, count: 1)[0]

        await waitUntil { fake.inFlight == 1 }    // it kept retrying until a live stream opened
        #expect(fake.downloadCalls == 3)          // initial + 2 automatic retries
        #expect(job.state == .downloading)        // never surfaced as failed in between
        #expect(job.errorMessage == nil)

        fake.complete(jobID: job.id)
        await waitUntil { job.state == .completed }
        #expect(job.state == .completed)          // ends up downloaded, transparently
    }

    @Test func transientFailureGivesUpAfterMaxRetries() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        fake.stubTransientFailures = .max         // every attempt 403
        let job = enqueue(manager, count: 1)[0]

        await waitUntil { job.state == .failed }
        #expect(fake.downloadCalls == Constants.maxAutomaticRetries + 1)   // bounded: initial + N retries
        #expect(job.errorMessage != nil)
    }

    /// Nor is one about the subtitles when none were asked for: there is nothing left to go on without.
    @Test(arguments: [YTDLPError.downloadFailed("This is a private video"), .subtitlesUnavailable])
    func permanentFailureIsNotRetried(error: YTDLPError) async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }

        fake.failStream(jobID: job.id, error: error)
        await waitUntil { job.state == .failed }
        #expect(job.state == .failed)
        #expect(fake.downloadCalls == 1)          // a permanent error is surfaced at once, no re-run
    }

    // MARK: Pause/resume (ADR-0011)

    @Test func pauseRequeuesActiveAndStopsDispatch() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }
        let active = jobs.first { $0.state == .downloading }!

        manager.setPaused(true)
        await waitUntil { manager.activeCount == 0 }
        #expect(manager.isPaused)
        #expect(fake.inFlight == 0)                        // the active download was interrupted
        #expect(active.state == .queued)                   // returned to the queue (not cancelled/failed)
        #expect(active.errorMessage == nil)
        #expect(jobs.allSatisfy { $0.state == .queued })   // nothing dispatched while paused
    }

    @Test func pauseStopsNewDispatch() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        manager.setPaused(true)
        let jobs = enqueue(manager, count: 2)
        for _ in 0..<30 { await Task.yield() }
        #expect(fake.inFlight == 0)                        // paused → nothing starts
        #expect(jobs.allSatisfy { $0.state == .queued })
    }

    @Test func resumeRestartsDispatch() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        manager.setPaused(true)
        let jobs = enqueue(manager, count: 2)
        for _ in 0..<20 { await Task.yield() }
        #expect(fake.inFlight == 0)

        manager.setPaused(false)
        await waitUntil { fake.inFlight == 1 }
        #expect(!manager.isPaused)
        #expect(manager.activeCount == 1)                  // dispatch resumed (limit 1)
        #expect(jobs.filter { $0.state == .downloading }.count == 1)
    }

    // A download interrupted by pause must re-download (not stay stuck) once resumed — covers requeue → pump.
    @Test func pausedActiveRedownloadsOnResume() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }

        manager.setPaused(true)
        await waitUntil { manager.activeCount == 0 && jobs.allSatisfy { $0.state == .queued } }
        #expect(fake.inFlight == 0)

        manager.setPaused(false)
        await waitUntil { fake.inFlight == 1 }
        #expect(manager.activeCount == 1)                  // the requeued job is re-dispatched
        #expect(jobs.filter { $0.state == .downloading }.count == 1)
    }

    // MARK: Batch progress bar (ADR-0012)

    @Test func batchBarIncludesQueueAndAdvancesOnFinish() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 3)
        await waitUntil { fake.inFlight == 1 }

        #expect(manager.batchProgress?.total == 3)        // queue is included (3, not just the 1 active)
        #expect(manager.batchProgress?.done == 0)

        fake.emitProgress(jobID: jobs[0].id, status: "downloading")   // job0 to ~50%
        await waitUntil { (manager.overallFraction ?? 0) > 0 }
        let mid = manager.overallFraction ?? 0                        // ≈ (0 + 0.5)/3

        fake.complete(jobID: jobs[0].id)                              // job0 done → job1 starts at 0%
        await waitUntil { manager.batchProgress?.done == 1 }
        #expect(manager.batchProgress?.done == 1)
        #expect(manager.batchProgress?.total == 3)
        // Resolved counts as 1.0, so finishing pushed the bar UP — it did NOT drop when job0 left and
        // job1 entered at 0% (the bouncing the bar used to do).
        #expect((manager.overallFraction ?? 0) > mid)
    }

    @Test func addingToBatchGrowsTheTotal() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        _ = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }
        #expect(manager.batchProgress?.total == 2)

        _ = enqueue(manager, count: 3)                    // add more while the batch is in flight
        #expect(manager.batchProgress?.total == 5)        // grows (single growing batch)
    }

    @Test func batchDrainsAndBarHidesWhenAllDone() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }
        #expect(manager.overallFraction != nil)

        fake.complete(jobID: jobs[0].id)
        await waitUntil { fake.inFlight == 1 }            // job1 started
        fake.complete(jobID: jobs[1].id)
        await waitUntil { manager.overallFraction == nil }   // all done → batch drained → bar hides
        #expect(manager.batchProgress == nil)
    }

    @Test func removingQueuedJobShrinksBatch() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 3)
        await waitUntil { fake.inFlight == 1 }
        #expect(manager.batchProgress?.total == 3)

        manager.remove(jobs[2].id)                        // remove a queued one
        #expect(manager.batchProgress?.total == 2)
    }

    @Test func resumeSeedsTheBatchWithRestoredQueue() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        func insert(_ state: DownloadState) -> DownloadJob {
            let job = DownloadJob(sourceURL: "u", title: state.rawValue, kind: .video, qualityHeight: 1080,
                                  allowAV1VP9: false, audioBitrateKbps: 192,
                                  destinationPath: "/tmp/grabby", state: state)
            container.mainContext.insert(job); return job
        }
        _ = insert(.queued); _ = insert(.queued); _ = insert(.completed)   // 2 pending + 1 history
        try container.mainContext.save()

        manager.resumeInterruptedJobs()
        await waitUntil { fake.inFlight == 1 }
        // The batch covers the 2 restored pending jobs (not the completed history one), and the bar shows.
        #expect(manager.batchProgress?.total == 2)
        #expect(manager.batchProgress?.done == 0)
        #expect(manager.overallFraction != nil)
    }

    @Test func retryUnresolvesInTheBatch() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }
        fake.failStream(jobID: jobs[0].id, error: YTDLPError.downloadFailed("x"))
        await waitUntil { manager.batchProgress?.done == 1 }   // job0 failed → resolved

        manager.retry(jobs[0].id)                              // back to the queue → un-resolved
        #expect(manager.batchProgress?.done == 0)
        #expect(manager.batchProgress?.total == 2)             // same batch, not a new one
    }

    @Test func removingResolvedJobShrinksBatchAndDone() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }
        fake.complete(jobID: jobs[0].id)
        await waitUntil { manager.batchProgress?.done == 1 }

        manager.remove(jobs[0].id)                             // remove the resolved one (wasTerminal)
        #expect(manager.batchProgress?.done == 0)
        #expect(manager.batchProgress?.total == 1)
    }

    @Test func secondResumeDoesNotClobberActiveBatch() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        _ = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }
        #expect(manager.batchProgress?.total == 2)

        manager.resumeInterruptedJobs()                        // a 2nd window's per-view .task fires
        #expect(manager.batchProgress?.total == 2)             // batch NOT re-seeded (active kept, progress intact)
        #expect(fake.inFlight == 1)
    }

    // setPaused is idempotent: pausing again doesn't re-interrupt, unpausing when not paused is a no-op.
    @Test func setPausedIsIdempotent() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let jobs = enqueue(manager, count: 2)
        await waitUntil { fake.inFlight == 1 }

        manager.setPaused(true)
        await waitUntil { manager.activeCount == 0 }
        manager.setPaused(true)                            // no-op (already paused)
        for _ in 0..<10 { await Task.yield() }
        #expect(manager.isPaused)
        #expect(jobs.allSatisfy { $0.state == .queued })   // still cleanly paused, nothing dispatched
    }

    // ADR-0016: removing an ACTIVE download must NOT sweep its live sandbox out from under yt-dlp — the
    // cancel + the YTDLPService task's own on-exit cleanup own it. Only a non-active (crash) leftover is swept.
    @Test func removeOfActiveDownloadDoesNotSweepLiveSandbox() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let job = enqueue(manager, count: 1)[0]
        await waitUntil { fake.inFlight == 1 }                    // the job is now active
        let sandbox = YTDLPService.intermediateDirectory(for: job.id,
                                                          in: URL(fileURLWithPath: "/tmp/grabby", isDirectory: true))
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)

        manager.remove(job.id)                                    // active → cancels; does NOT sweep
        await waitUntil { manager.activeCount == 0 }              // let the cancel drain (no dangling task)

        #expect(FileManager.default.fileExists(atPath: sandbox.path))   // live dir was untouched by remove
        try? FileManager.default.removeItem(at: sandbox)
    }

    // MARK: ADR-0013 — channel enumeration falls back to the bare root when /videos has no tab

    /// A one-video flat playlist stub for the channel-fallback tests.
    private func oneVideoPlaylist() throws -> PlaylistMetadata {
        try YTDLPService.decodePlaylist(from: """
        {"_type":"playlist","title":"Chan","entries":[
          {"id":"DveYH4fQL4w","title":"V","url":"https://www.youtube.com/watch?v=DveYH4fQL4w"}]}
        """)
    }

    @Test func channelFallsBackToRootWhenVideosTabFails() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let full = try oneVideoPlaylist()
        // A channel with no /videos tab: the /videos probe throws, the bare root succeeds.
        fake.playlistResultFor = { url in
            if url.contains("/videos") { throw YTDLPError.metadataUnavailable }
            return full
        }

        let result = try await manager.fetchPlaylistOrChannel(rawURL: "https://www.youtube.com/channel/UCiY3z8HAGD6BlSNKVn2kSvQ")
        #expect(result.count == 1)   // fell back to the root and still enumerated the channel
        // Probed /videos FIRST, then the bare root — the order is the fallback's contract.
        #expect(fake.fetchedPlaylistURLs == [
            "https://www.youtube.com/channel/UCiY3z8HAGD6BlSNKVn2kSvQ/videos",
            "https://www.youtube.com/channel/UCiY3z8HAGD6BlSNKVn2kSvQ",
        ])
    }

    @Test func channelFallsBackToRootWhenVideosTabEmpty() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let empty = try YTDLPService.decodePlaylist(from: #"{"_type":"playlist","title":"E","entries":[]}"#)
        let full = try oneVideoPlaylist()
        // /videos resolves but yt-dlp filtered it to zero entries → fall back to the root (which has videos).
        fake.playlistResultFor = { url in url.contains("/videos") ? empty : full }

        let result = try await manager.fetchPlaylistOrChannel(rawURL: "https://www.youtube.com/@Chan")
        #expect(result.count == 1)   // used the root's entries, not the empty /videos result
        #expect(fake.fetchedPlaylistURLs == [
            "https://www.youtube.com/@Chan/videos",
            "https://www.youtube.com/@Chan",
        ])
    }

    @Test func channelUsesVideosTabWhenItSucceeds() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        let full = try oneVideoPlaylist()
        // /videos has videos → prefer it; do NOT also probe the root (more specific, avoids mixing tabs).
        fake.playlistResultFor = { _ in full }

        let result = try await manager.fetchPlaylistOrChannel(rawURL: "https://www.youtube.com/@Chan")
        #expect(result.count == 1)
        #expect(fake.fetchedPlaylistURLs == ["https://www.youtube.com/@Chan/videos"])   // no root fallback
    }

    @Test func nonChannelPlaylistDoesNotTriggerRootFallback() async throws {
        let (manager, fake, container) = try makeManager(limit: 1)
        _ = container
        // A list= URL is not a channel: a failing fetch must surface, never silently retry a "root".
        fake.playlistResultFor = { _ in throw YTDLPError.metadataUnavailable }
        await #expect(throws: (any Error).self) {
            try await manager.fetchPlaylistOrChannel(rawURL: "https://www.youtube.com/playlist?list=PLabc")
        }
        #expect(fake.fetchedPlaylistURLs.count == 1)   // single probe, no root retry
    }
}
