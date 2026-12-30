//
//  DestinationProblemTests.swift
//  GrabbyTests
//
//  ADR-0024 guardians: a folder that can't be written and a full disk are recognised as such, so that the queue
//  stops instead of failing video by video. A shell script stands in for yt-dlp.
//

import Foundation
import Testing
@testable import Grabby

@MainActor
struct DestinationProblemTests {

    /// Run a download with `script` as yt-dlp and return the error it ends with. `launched` says whether it ran.
    private func run(_ script: String, folder: String = "Downloads", fullBelow: Int = Constants.fullDiskBytes)
        async throws -> (error: YTDLPError?, launched: Bool) {
        let root = FileManager.default.temporaryDirectory.appending(path: "grabby-destination-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ytdlp = root.appending(path: "yt-dlp"), log = root.appending(path: "launched")
        try Data("#!/bin/sh\n: > '\(log.path)'\n\(script)".utf8).write(to: ytdlp)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: ytdlp.path)

        let service = YTDLPService(locator: BinaryLocator(bundleBinDirectory: nil, overrideDirectory: root, devBinDirectory: nil),
                                   fullDiskBytes: fullBelow)
        let request = DownloadRequest(url: "https://example.com/v", destinationDirectory: root.appending(path: folder))
        var failure: YTDLPError?
        do {
            for try await _ in await service.download(request, jobID: UUID(), skipSponsorBlock: false) {}
        } catch { failure = error as? YTDLPError }
        return (failure, FileManager.default.fileExists(atPath: log.path))
    }

    /// The disk isn't connected, or the folder is read-only. (Here, its path goes through a file.)
    @Test func aFolderThatCannotBeWrittenIsNotBlamedOnTheVideo() async throws {
        let result = try await run("exit 0", folder: "yt-dlp/Downloads")
        #expect(result.error == .destinationUnavailable && !result.launched)
    }

    /// Without room even for the sandbox, the advice is to free up space, not to connect the disk. (Here, the folder
    /// is a file.)
    @Test func aDiskTooFullToBeginIsNotAnUnwritableFolder() async throws {
        #expect(try await run("exit 0", folder: "yt-dlp", fullBelow: .max).error == .diskFull)
        #expect(try await run("exit 0", folder: "yt-dlp").error == .destinationUnavailable)
    }

    /// When it is ffmpeg that runs out of space, yt-dlp only says that the conversion failed.
    @Test func aFullDiskIsRecognisedWhateverTheMessage() async throws {
        #expect(try await run("echo 'ERROR: Postprocessing: Conversion failed!' >&2; exit 1", fullBelow: .max).error == .diskFull)
    }

    /// The disk is asked about by the real path of the folder: external ones often have spaces in their name.
    @Test func aFullDiskIsRecognisedWhateverTheNameOfTheFolder() async throws {
        #expect(try await run("echo 'ERROR: Conversion failed!' >&2; exit 1", folder: "Mi disco 100%", fullBelow: .max).error == .diskFull)
    }

    /// Without injecting the limit, as the app does. `/dev` is a disk that macOS always reports as full.
    @Test func theCalibratedLimitIsTheOneInUse() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "grabby-destination-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        #expect(FileManager.default.createFile(atPath: root.appending(path: "yt-dlp").path, contents: Data("#!/bin/sh\n".utf8),
                                               attributes: [.posixPermissions: 0o755]))
        let service = YTDLPService(locator: BinaryLocator(bundleBinDirectory: nil, overrideDirectory: root, devBinDirectory: nil))
        let request = DownloadRequest(url: "https://example.com/v", destinationDirectory: URL(filePath: "/dev"))
        await #expect(throws: YTDLPError.diskFull) {
            for try await _ in await service.download(request, jobID: UUID(), skipSponsorBlock: false) {}
        }
    }

    /// With several downloads at once, the first to fail gives its space back before the others are looked at.
    @Test func aFullDiskIsRecognisedByTheMessageToo() async throws {
        #expect(try await run("echo 'ERROR: unable to write data: [Errno 28] No space left on device' >&2; exit 1").error == .diskFull)
    }

    /// yt-dlp keeps a cache on the Mac's disk, and only warns when it can't: the downloads folder may be elsewhere.
    @Test func aWarningAboutTheCacheIsNotAFullDisk() async throws {
        let error = try await run("""
            echo "WARNING: Writing cache to '/x/y.json' failed: Traceback (most recent call last):" >&2
            echo "OSError: [Errno 28] No space left on device: '/x/y.json'" >&2
            echo "ERROR: unable to download video data: HTTP Error 403: Forbidden" >&2; exit 1
            """).error
        guard case .transientDownloadError = error else { Issue.record("\(String(describing: error))"); return }
    }

    /// Some network disks don't tell their size: 0 bytes free, and 0 in all.
    @Test func aDiskThatDoesNotTellItsSizeIsNotFull() {
        #expect(!YTDLPService.isFull([.systemFreeSize: 0, .systemSize: 0], below: 100))
        #expect(YTDLPService.isFull([.systemFreeSize: 0, .systemSize: 1000], below: 100))
        #expect(!YTDLPService.isFull([.systemFreeSize: 100, .systemSize: 1000], below: 100))
    }

    /// With space left, or with a cause of its own, an error stays as it is.
    @Test func otherErrorsStayAsTheyAre() async throws {
        #expect(try await run("echo 'ERROR: boom' >&2; exit 1").error == .downloadFailed("boom"))
        #expect(try await run("echo 'ERROR: rate-limited by YouTube' >&2; exit 1", fullBelow: .max).error == .rateLimited)
    }
}
