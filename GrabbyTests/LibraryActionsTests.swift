//
//  LibraryActionsTests.swift
//  GrabbyTests
//
//  Guardians for the library-management round:
//   - moveToTrash actually removes the downloaded file from disk (to the Trash) AND from the list —
//     the fix for "delete only removed it from Grabby, not from the folder".
//   - remove leaves the file on disk untouched — the non-destructive half of the two-action design.
//   - analyze caches metadata per URL, so re-analyzing the same link doesn't probe yt-dlp again
//     (perceived-speed cache).
//
//  Reuses FakeYTDLPService (defined in DownloadManagerConcurrencyTests.swift).
//

import Foundation
import SwiftData
import Testing
@testable import Grabby

@MainActor
struct LibraryActionsTests {

    private func makeManager(
        limit: Int = 1,
        trashFile: @escaping @MainActor (URL) throws -> Void = {
            try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
        }
    ) throws -> (DownloadManager, FakeYTDLPService, ModelContainer) {
        let container = try ModelContainer(
            for: DownloadJob.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let fake = FakeYTDLPService()
        let manager = DownloadManager(modelContext: container.mainContext, service: fake,
                                      concurrencyLimit: limit, trashFile: trashFile)
        return (manager, fake, container)
    }

    private struct TrashFailure: Error {}

    private func completedJob(outputPath: String, in container: ModelContainer) throws -> DownloadJob {
        let job = DownloadJob(
            sourceURL: "https://youtu.be/dQw4w9WgXcQ", title: "T",
            kind: .video, qualityHeight: 1080, allowAV1VP9: false, audioBitrateKbps: 192,
            destinationPath: "/tmp/grabby", state: .completed)
        job.outputPath = outputPath
        container.mainContext.insert(job)
        try container.mainContext.save()
        return job
    }

    private func meta(height: Int) -> VideoMetadata {
        let json = "{\"id\":\"x\",\"title\":\"t\",\"formats\":[{\"format_id\":\"f\",\"vcodec\":\"avc1\",\"height\":\(height)}]}"
        return try! YTDLPService.decodeMetadata(from: json)
    }

    // MARK: ADR-0016 — removing a job also sweeps any orphaned intermediate dir (crash leftover)

    @Test func removeSweepsLeftoverIntermediateDir() throws {
        let (manager, _, container) = try makeManager()
        // A destination holding a leftover intermediate dir, as a CRASHED download would leave behind.
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-dest-\(UUID().uuidString)", isDirectory: true)
        let job = DownloadJob(sourceURL: "u", title: "T", kind: .video, qualityHeight: 1080,
                              allowAV1VP9: false, audioBitrateKbps: 192,
                              destinationPath: dest.path, state: .failed)
        container.mainContext.insert(job)
        let temp = YTDLPService.intermediateDirectory(for: job.id, in: dest)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: temp.appendingPathComponent("x.f140.part"))
        #expect(FileManager.default.fileExists(atPath: temp.path))

        manager.remove(job.id)

        #expect(!FileManager.default.fileExists(atPath: temp.path))   // swept — no orphaned junk left
        try? FileManager.default.removeItem(at: dest)
    }

    // MARK: ADR-0016 — remove must NOT destroy a finished file a promote-failure kept INSIDE the sandbox

    @Test func removeKeepsFinishedFileStrandedInsideSandbox() throws {
        let (manager, _, container) = try makeManager()
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-dest-\(UUID().uuidString)", isDirectory: true)
        let job = DownloadJob(sourceURL: "u", title: "T", kind: .video, qualityHeight: 1080,
                              allowAV1VP9: false, audioBitrateKbps: 192,
                              destinationPath: dest.path, state: .completed)
        container.mainContext.insert(job)
        // Pathological promote failure: the FINISHED file is the user's only copy, stranded in the sandbox.
        let sandbox = YTDLPService.intermediateDirectory(for: job.id, in: dest)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        let stranded = sandbox.appendingPathComponent("Song.mp4")
        try Data("final".utf8).write(to: stranded)
        job.outputPath = stranded.path

        manager.remove(job.id)   // non-destructive: must NOT sweep the sandbox here

        #expect(FileManager.default.fileExists(atPath: stranded.path))  // user's only copy preserved
        try? FileManager.default.removeItem(at: dest)
    }

    // MARK: ADR-0016 — the inverse of the above: a normally-promoted file (output in the REAL
    //        destination) must STILL let remove sweep an orphaned sandbox. Pins that the strand guard
    //        keys on hasPrefix(sandbox), not merely on "outputPath is set".

    @Test func removeSweepsLeftoverWhenOutputPromotedToRealDestination() throws {
        let (manager, _, container) = try makeManager()
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-dest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
        let job = DownloadJob(sourceURL: "u", title: "T", kind: .video, qualityHeight: 1080,
                              allowAV1VP9: false, audioBitrateKbps: 192,
                              destinationPath: dest.path, state: .completed)
        container.mainContext.insert(job)
        // Happy path: the final file was promoted OUT to the real destination…
        let promoted = dest.appendingPathComponent("Song.mp4")
        try Data("final".utf8).write(to: promoted)
        job.outputPath = promoted.path
        // …but a crash-after-promote left an orphaned sandbox dir behind.
        let sandbox = YTDLPService.intermediateDirectory(for: job.id, in: dest)
        try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
        try Data("partial".utf8).write(to: sandbox.appendingPathComponent("x.f140.part"))

        manager.remove(job.id)

        #expect(!FileManager.default.fileExists(atPath: sandbox.path))   // orphan swept…
        #expect(FileManager.default.fileExists(atPath: promoted.path))   // …promoted file untouched
        try? FileManager.default.removeItem(at: dest)
    }

    // MARK: moveToTrash — the file leaves the disk AND the list

    @Test func moveToTrashRemovesFileFromDiskAndList() async throws {
        let (manager, _, container) = try makeManager()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-trash-\(UUID().uuidString).mp4")
        try Data("x".utf8).write(to: fileURL)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))

        let job = try completedJob(outputPath: fileURL.path, in: container)
        let id = job.id

        let trashed = manager.moveToTrash(id)
        #expect(trashed)                                              // a real file was trashed
        #expect(!FileManager.default.fileExists(atPath: fileURL.path)) // gone from its original location
        #expect(manager.job(for: id) == nil)                          // and removed from the list
    }

    // MARK: remove — the file is left on disk (non-destructive)

    @Test func removeKeepsFileOnDisk() async throws {
        let (manager, _, container) = try makeManager()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-keep-\(UUID().uuidString).mp4")
        try Data("x".utf8).write(to: fileURL)

        let job = try completedJob(outputPath: fileURL.path, in: container)
        let id = job.id

        manager.remove(id)
        #expect(FileManager.default.fileExists(atPath: fileURL.path))  // untouched on disk
        #expect(manager.job(for: id) == nil)                           // but removed from the list
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: metadata cache — a second analyze of the same URL doesn't re-probe

    @Test func analyzeCachesMetadataAndSkipsSecondProbe() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        var probes = 0
        fake.onFetchMetadata = { probes += 1 }
        fake.stubMetadata = meta(height: 1080)

        let composer = Composer()
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)
        #expect(probes == 1)
        #expect(composer.metadata != nil)

        await composer.analyze(using: manager)   // same URL → served from cache
        #expect(probes == 1)                      // still 1: no second network probe
    }

    @Test func reducedMetadataFromABlockedNetworkIsNotCached() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        var reduced = meta(height: 1080)
        reduced.isFromEmbeddedPlayer = true
        fake.stubMetadata = reduced
        let composer = Composer()
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)

        fake.stubMetadata = meta(height: 2160)   // the block lifted
        await composer.analyze(using: manager)
        #expect(composer.metadata?.maxAvailableResolution == 2160)
    }

    // MARK: M4 — moveToTrash failure path: file present but un-trashable → KEEP the row

    @Test func moveToTrashKeepsRowWhenTrashFails() async throws {
        let (manager, _, container) = try makeManager(trashFile: { _ in throw TrashFailure() })
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-fail-\(UUID().uuidString).mp4")
        try Data("x".utf8).write(to: fileURL)
        let id = try completedJob(outputPath: fileURL.path, in: container).id

        let trashed = manager.moveToTrash(id)
        #expect(!trashed)                                              // nothing was trashed
        #expect(FileManager.default.fileExists(atPath: fileURL.path))  // file left intact
        #expect(manager.job(for: id) != nil)                           // row KEPT (not orphaned)
        try? FileManager.default.removeItem(at: fileURL)
    }

    // MARK: M4 — file already gone → remove the row but report nothing trashed

    @Test func moveToTrashRemovesRowButReturnsFalseWhenFileAbsent() async throws {
        let (manager, _, container) = try makeManager()
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-missing-\(UUID().uuidString).mp4").path
        let id = try completedJob(outputPath: missing, in: container).id

        let trashed = manager.moveToTrash(id)
        #expect(!trashed)                     // no file to trash
        #expect(manager.job(for: id) == nil)  // row still removed (list shouldn't point at a gone file)
    }

    // MARK: L16 — clearTerminal removes only terminal jobs

    @Test func clearTerminalRemovesOnlyTerminalJobs() async throws {
        let (manager, _, container) = try makeManager()
        func insert(_ state: DownloadState) -> DownloadJob {
            let job = DownloadJob(sourceURL: "u", title: state.rawValue, kind: .video, qualityHeight: 1080,
                                  allowAV1VP9: false, audioBitrateKbps: 192,
                                  destinationPath: "/tmp/grabby", state: state)
            container.mainContext.insert(job); return job
        }
        let completed = insert(.completed), failed = insert(.failed), cancelled = insert(.cancelled)
        let queued = insert(.queued), downloading = insert(.downloading)
        try container.mainContext.save()

        manager.clearTerminal()
        #expect(manager.job(for: completed.id) == nil)
        #expect(manager.job(for: failed.id) == nil)
        #expect(manager.job(for: cancelled.id) == nil)
        #expect(manager.job(for: queued.id) != nil)        // non-terminal kept
        #expect(manager.job(for: downloading.id) != nil)
    }

    // MARK: L16 — batch remove deletes exactly the given ids

    @Test func removeBatchDeletesGivenIds() async throws {
        let (manager, _, container) = try makeManager()
        let a = try completedJob(outputPath: "/tmp/a.mp4", in: container)
        let b = try completedJob(outputPath: "/tmp/b.mp4", in: container)
        let c = try completedJob(outputPath: "/tmp/c.mp4", in: container)

        manager.remove([a.id, b.id])
        #expect(manager.job(for: a.id) == nil)
        #expect(manager.job(for: b.id) == nil)
        #expect(manager.job(for: c.id) != nil)
    }

    // MARK: L16 — batch moveToTrash returns the count of files actually trashed

    @Test func moveToTrashBatchReturnsTrashedCount() async throws {
        // No-op trasher: "succeeds" without touching the real Trash, so the count reflects how many
        // jobs HAD a present file, independent of where it would land.
        let (manager, _, container) = try makeManager(trashFile: { _ in })
        let f1 = FileManager.default.temporaryDirectory.appendingPathComponent("g1-\(UUID().uuidString).mp4")
        let f2 = FileManager.default.temporaryDirectory.appendingPathComponent("g2-\(UUID().uuidString).mp4")
        try Data("x".utf8).write(to: f1); try Data("x".utf8).write(to: f2)
        let withFile1 = try completedJob(outputPath: f1.path, in: container).id
        let withFile2 = try completedJob(outputPath: f2.path, in: container).id
        let noFile = try completedJob(outputPath: "/tmp/grabby-gone-\(UUID().uuidString).mp4", in: container).id

        let count = manager.moveToTrash([withFile1, withFile2, noFile])
        #expect(count == 2)                                  // only the two with a present file
        #expect(manager.job(for: withFile1) == nil)
        #expect(manager.job(for: withFile2) == nil)
        #expect(manager.job(for: noFile) == nil)             // still removed, just not counted
        try? FileManager.default.removeItem(at: f1); try? FileManager.default.removeItem(at: f2)
    }

    // MARK: ADR-0019 — a finished file vanishing from disk flips the row to "missing"

    @Test func revalidateFlagsCompletedFileGoneFromDisk() throws {
        let (manager, _, container) = try makeManager()
        let fileURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-vanish-\(UUID().uuidString).mp4")
        try Data("x".utf8).write(to: fileURL)
        let id = try completedJob(outputPath: fileURL.path, in: container).id

        manager.revalidateMissingFiles()
        #expect(!manager.isFileMissing(id))            // file on disk → normal completed row

        try FileManager.default.removeItem(at: fileURL)  // user deletes it in Finder
        manager.revalidateMissingFiles()
        #expect(manager.isFileMissing(id))             // now flagged "moved or deleted"
    }

    // MARK: ADR-0019 — only COMPLETED jobs are ever "missing on disk" (a failed/cancelled job that
    //        happens to carry a stale outputPath must not be flagged)

    @Test func revalidateOnlyConsidersCompletedJobs() throws {
        let (manager, _, container) = try makeManager()
        let gone = "/tmp/grabby-never-\(UUID().uuidString).mp4"   // path that does not exist
        func insert(_ state: DownloadState) -> UUID {
            let job = DownloadJob(sourceURL: "u", title: "T", kind: .video, qualityHeight: 1080,
                                  allowAV1VP9: false, audioBitrateKbps: 192,
                                  destinationPath: "/tmp/grabby", state: state)
            job.outputPath = gone
            container.mainContext.insert(job)
            return job.id
        }
        let failed = insert(.failed), cancelled = insert(.cancelled)
        try container.mainContext.save()

        manager.revalidateMissingFiles()
        #expect(!manager.isFileMissing(failed))        // non-completed → never "missing on disk"
        #expect(!manager.isFileMissing(cancelled))
    }

    // MARK: ADR-0019 — re-queuing (Download again) a missing job clears the flag

    @Test func retryClearsMissingFlag() throws {
        let (manager, _, container) = try makeManager()
        let gone = "/tmp/grabby-retry-\(UUID().uuidString).mp4"
        let id = try completedJob(outputPath: gone, in: container).id   // file never existed → missing
        manager.revalidateMissingFiles()
        #expect(manager.isFileMissing(id))

        manager.retry(id)
        #expect(!manager.isFileMissing(id))            // re-queued → no longer a missing completed file
        #expect(manager.job(for: id)?.state.isTerminal == false)   // re-activated (queued/downloading)
    }

    // MARK: ADR-0019 — the bulk "Move to Trash" count includes only files actually on disk

    @Test func trashableJobsExcludesMissingAndNonCompleted() throws {
        let (manager, _, container) = try makeManager()
        // A completed download whose file is present on disk → trashable.
        let present = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-present-\(UUID().uuidString).mp4")
        try Data("x".utf8).write(to: present)
        let presentID = try completedJob(outputPath: present.path, in: container).id
        // A completed download whose file is gone → not trashable (only removable).
        let missingID = try completedJob(outputPath: "/tmp/grabby-gone-\(UUID().uuidString).mp4",
                                         in: container).id
        // A failed job carrying a stale outputPath → never trashable.
        let failed = DownloadJob(sourceURL: "u", title: "T", kind: .video, qualityHeight: 1080,
                                 allowAV1VP9: false, audioBitrateKbps: 192,
                                 destinationPath: "/tmp/grabby", state: .failed)
        failed.outputPath = "/tmp/grabby-stale.mp4"
        container.mainContext.insert(failed)
        try container.mainContext.save()

        manager.revalidateMissingFiles()   // flags missingID as gone

        let trashable = manager.trashableJobs(among: [presentID, missingID, failed.id])
        #expect(trashable == [presentID])                       // only the present completed file
        #expect(manager.trashableJobs(among: []).isEmpty)        // empty selection → nothing to trash
        try? FileManager.default.removeItem(at: present)
    }

    // MARK: ADR-0019 — removing a missing job drops it from the set along with the row

    @Test func removeClearsMissingFlag() throws {
        let (manager, _, container) = try makeManager()
        let gone = "/tmp/grabby-rm-\(UUID().uuidString).mp4"
        let id = try completedJob(outputPath: gone, in: container).id
        manager.revalidateMissingFiles()
        #expect(manager.isFileMissing(id))

        manager.remove(id)
        #expect(!manager.isFileMissing(id))            // dropped from the set with the row
        #expect(manager.job(for: id) == nil)
    }
}
