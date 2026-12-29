//
//  QueueHoldTests.swift
//  GrabbyTests
//
//  ADR-0024 guardians: when the network is the problem (YouTube refuses it, or there is none), the queue
//  stops instead of failing video by video. Reuses `FakeYTDLPService` and `RecordingNotifier`.
//

import Foundation
import SwiftData
import Testing
@testable import Grabby

@MainActor
struct QueueHoldTests {

    @MainActor private struct Fixture {
        let manager: DownloadManager
        let fake = FakeYTDLPService()
        let notifier = RecordingNotifier()
        let container: ModelContainer
        /// Kept for the whole run: a download that ends after its test would touch a freed store and crash.
        private static var stores: [ModelContainer] = []

        init(limit: Int = 1) throws {
            container = try ModelContainer(for: DownloadJob.self,
                                           configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            Self.stores.append(container)
            manager = DownloadManager(modelContext: container.mainContext, service: fake, notifier: notifier,
                                      concurrencyLimit: limit, retryBackoff: .zero)
        }

        func enqueue(_ count: Int, url: String = "https://youtu.be/dQw4w9WgXcQ") -> [DownloadJob] {
            (0..<count).map { index in
                manager.enqueue(DownloadRequest(url: url, destinationDirectory: URL(fileURLWithPath: "/tmp/grabby")),
                                title: "Job \(index)")
            }
        }

        /// Fail `job` once it is running and wait until the manager has dealt with it.
        func fail(_ job: DownloadJob, _ error: YTDLPError) async {
            await waitUntil { fake.isInFlight(job.id) }
            fake.failStream(jobID: job.id, error: error)
            await waitUntil { !manager.isActive(job.id) }
        }

        /// Lose the connection for good on `job`: the first run and every automatic retry.
        func failEveryAttempt(_ job: DownloadJob) async {
            for _ in 0...Constants.maxAutomaticRetries {
                await waitUntil { fake.isInFlight(job.id) }
                fake.failStream(jobID: job.id, error: YTDLPError.transientDownloadError("offline"))
            }
            await waitUntil { !manager.isActive(job.id) }
        }
    }

    private static let threshold = Constants.networkFailuresBeforeHold

    // MARK: Refused by YouTube

    @Test func theQueueHoldsAfterSeveralRefusalsInARow() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(Self.threshold + 5)
        for job in jobs.prefix(Self.threshold - 1) { await f.fail(job, .botCheck) }
        #expect(f.manager.hold == nil)                                   // one short of the limit
        await f.fail(jobs[Self.threshold - 1], .botCheck)

        #expect(f.manager.hold == .refused(message: ErrorMessages.botCheck))
        #expect(f.manager.activeCount == 0)
        #expect(jobs.filter { $0.state == .failed }.count == Self.threshold)
        #expect(jobs.filter { $0.state == .queued }.count == 5)          // spared
        await waitUntil { f.notifier.held.count == 1 }
        #expect(f.notifier.held == [ErrorMessages.botCheck])
        #expect(f.notifier.failed.count == Self.threshold - 1)           // the last one is the hold's
    }

    /// A video that can't be embedded fails like a block does, while the others download fine.
    @Test func aSuccessInBetweenRestartsTheCount() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(Self.threshold * 2)
        for job in jobs.prefix(Self.threshold - 1) { await f.fail(job, .botCheck) }
        let good = jobs[Self.threshold - 1]
        await waitUntil { f.fake.isInFlight(good.id) }
        f.fake.complete(jobID: good.id)
        await waitUntil { good.state == .completed }
        await f.fail(jobs[Self.threshold], .botCheck)
        #expect(f.manager.hold == nil)
        #expect(f.manager.activeCount == 1)
    }

    @Test func errorsAboutTheVideoOrAboutAnotherSiteDoNotHold() async throws {
        let f = try Fixture()
        for job in f.enqueue(Self.threshold + 1).prefix(Self.threshold) { await f.fail(job, .downloadFailed("private")) }
        #expect(f.manager.hold == nil)

        let other = try Fixture()
        for job in other.enqueue(Self.threshold + 1, url: "https://example.com/v").prefix(Self.threshold) {
            await other.failEveryAttempt(job)
        }
        #expect(other.manager.hold == nil)
    }

    @Test func resumingContinuesAndCountsFromZero() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(Self.threshold + 2)
        for job in jobs.prefix(Self.threshold) { await f.fail(job, .botCheck) }
        #expect(f.manager.hold != nil && !f.manager.isPaused)
        f.manager.setPaused(false)
        #expect(f.manager.hold == nil)
        await f.fail(jobs[Self.threshold], .botCheck)
        #expect(f.manager.hold == nil)                                   // not held again at the first one
        #expect(f.manager.isActive(jobs[Self.threshold + 1].id))
    }

    /// With nothing left to protect there is no hold, or the next download would never start.
    @Test func anEmptyQueueIsNeverLeftOnHold() async throws {
        let f = try Fixture()
        for job in f.enqueue(Self.threshold) { await f.fail(job, .botCheck) }
        #expect(f.manager.hold == nil)
        await waitUntil { f.notifier.failed.count == Self.threshold }
        #expect(f.notifier.failed.count == Self.threshold && f.notifier.held.isEmpty)   // plain failures

        // Nor does the count outlive it: the next list isn't stopped by its first failure.
        let next = f.enqueue(3)
        await f.fail(next[0], .botCheck)
        #expect(f.manager.hold == nil)
        #expect(f.manager.isActive(next[1].id))

        let removed = try Fixture()
        let jobs = removed.enqueue(Self.threshold + 1)
        for job in jobs.prefix(Self.threshold) { await removed.fail(job, .botCheck) }
        #expect(removed.manager.hold != nil)
        removed.manager.remove(jobs[Self.threshold].id)
        #expect(removed.manager.hold == nil)
        #expect(removed.manager.isActive(removed.enqueue(1)[0].id))
    }

    /// The session limit is about no video in particular: stop at the first one, and keep it.
    @Test func aSessionLimitHoldsAtOnceAndKeepsTheVideo() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(3)
        await f.fail(jobs[0], .rateLimited)
        #expect(f.manager.hold == .refused(message: ErrorMessages.rateLimited))
        #expect(jobs.allSatisfy { $0.state == .queued })
        #expect(f.manager.activeCount == 0)
    }

    /// Downloads already running are left to finish.
    @Test func aHoldDoesNotInterruptActiveDownloads() async throws {
        let f = try Fixture(limit: 2)
        let jobs = f.enqueue(4)
        await waitUntil { f.fake.inFlight == 2 }
        await f.fail(jobs[1], .rateLimited)
        #expect(f.manager.hold != nil)
        for _ in 0..<100 { await Task.yield() }                          // time for an interruption to land
        #expect(f.fake.isInFlight(jobs[0].id))
        f.fake.complete(jobID: jobs[0].id)
        await waitUntil { jobs[0].state == .completed }
        #expect(jobs[0].state == .completed)
        #expect(f.manager.activeCount == 0)                              // and nothing replaces it
    }

    /// The hold speaks for YouTube's failures only.
    @Test func anotherSiteFailingDuringAHoldIsStillAnnounced() async throws {
        let f = try Fixture(limit: 2)
        let other = f.enqueue(1, url: "https://example.com/v")[0]
        let youtube = f.enqueue(2)
        await waitUntil { f.fake.inFlight == 2 }
        await f.fail(youtube[0], .rateLimited)
        await f.failEveryAttempt(other)
        #expect(other.state == .failed)
        await waitUntil { !f.notifier.failed.isEmpty }
        #expect(f.notifier.failed == ["offline"])
    }

    /// Pausing is the way to keep a queue stopped that would otherwise continue by itself.
    @Test func pausingDuringAHoldKeepsItStopped() async throws {
        let f = try Fixture(limit: 2)
        let jobs = f.enqueue(3)
        await waitUntil { f.fake.inFlight == 2 }
        f.manager.networkChanged(isOnline: false)
        await f.fail(jobs[0], .transientDownloadError("offline"))
        #expect(f.manager.hold == .offline)
        f.manager.setPaused(true)
        await waitUntil { f.manager.activeCount == 0 }                   // the active one is interrupted too
        f.manager.networkChanged(isOnline: true)
        #expect(f.manager.isPaused && f.manager.activeCount == 0)
        #expect(jobs.allSatisfy { $0.state == .queued })
    }

    // MARK: No network

    @Test func losingTheNetworkKeepsTheQueueAndItsReturnContinues() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(3)
        await waitUntil { f.fake.isInFlight(jobs[0].id) }
        f.manager.networkChanged(isOnline: false)
        #expect(f.manager.hold == nil)                                   // only a failure holds the queue
        await f.fail(jobs[0], .transientDownloadError("offline"))
        #expect(f.manager.hold == .offline)
        #expect(jobs.allSatisfy { $0.state == .queued })
        #expect(f.fake.downloadCalls == 1)                               // no pointless retries
        #expect(f.notifier.failed.isEmpty)

        f.manager.networkChanged(isOnline: true)
        #expect(f.manager.hold == nil)
        #expect(f.manager.isActive(jobs[0].id))
    }

    /// A router without internet still looks like a network to macOS, so there it is the count that stops.
    @Test func aDeadConnectionThatLooksOnlineHoldsAfterSeveralVideos() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(Self.threshold + 2)
        for job in jobs.prefix(Self.threshold) { await f.failEveryAttempt(job) }
        #expect(f.manager.hold == .refused(message: "offline"))
        #expect(jobs.filter { $0.state == .queued }.count == 2)
    }

    @Test func theNetworkReturningDoesNotLiftARefusalNorAPause() async throws {
        let f = try Fixture()
        for job in f.enqueue(Self.threshold + 1).prefix(Self.threshold) { await f.fail(job, .botCheck) }
        f.manager.networkChanged(isOnline: true)
        #expect(f.manager.hold != nil)

        f.manager.setPaused(true)
        #expect(f.manager.hold == nil && f.manager.isPaused)             // the user took over
        f.manager.networkChanged(isOnline: true)
        #expect(f.manager.isPaused && f.manager.activeCount == 0)
    }

    // MARK: Bulk retry

    @Test func retryingSeveralRequeuesOnlyTheFinishedOnes() async throws {
        let f = try Fixture()
        let jobs = f.enqueue(3)
        await f.fail(jobs[0], .downloadFailed("x"))
        await f.fail(jobs[1], .downloadFailed("y"))
        await waitUntil { f.fake.isInFlight(jobs[2].id) }
        f.manager.retry(jobs.map(\.id))
        #expect(jobs[0].state == .queued && jobs[0].errorMessage == nil)
        #expect(jobs[1].state == .queued)
        #expect(jobs[2].state == .downloading)                           // untouched, still running
        #expect(f.manager.batchProgress?.done == 0)
    }
}

@MainActor
private func waitUntil(_ predicate: @MainActor () -> Bool, iterations: Int = 2000) async {
    for _ in 0..<iterations {
        if predicate() { return }
        await Task.yield()
    }
}
