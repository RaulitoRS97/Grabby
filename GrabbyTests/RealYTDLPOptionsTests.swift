//
//  RealYTDLPOptionsTests.swift
//  GrabbyTests
//
//  Hands every argv shape Grabby can build to the REAL yt-dlp option parser. The other argument tests
//  only check that expected flags are present, so an invented one (`--no-keep-subs`) broke every
//  subtitled download unnoticed. Offline: a `file://` URL is rejected right after parsing. Skipped
//  where no yt-dlp is installed.
//

import Foundation
import Testing
@testable import Grabby

struct RealYTDLPOptionsTests {

    /// stderr of a yt-dlp run that is expected to fail (on the URL, not on the options).
    private static func stderr(_ arguments: [String]) async -> String {
        let locator = BinaryLocator.standard()
        guard let ytdlp = locator.resolvedYTDLPURL else { return "" }
        let process = ProcessLineStream(executableURL: ytdlp, arguments: arguments,
                                        environment: locator.childEnvironment())
        do {
            _ = try await process.runCollectingOutput(timeout: .seconds(30), timeoutError: { CancellationError() })
            return ""
        } catch ProcessError.terminated(_, let stderr) {
            return stderr
        } catch {
            return "\(error)"
        }
    }

    @Test(.enabled(if: BinaryLocator.standard().resolvedYTDLPURL != nil))
    func everyArgumentShapeIsAccepted() async {
        let url = "file:///grabby-options-test"
        let destination = FileManager.default.temporaryDirectory
        var shapes: [[String]] = []
        for client in [PlayerClient.standard, .embedded] {
            shapes.append(YTDLPService.metadataArguments(url: url, client: client))
            for container in VideoContainer.allCases {
                shapes.append(YTDLPService.downloadArguments(
                    request: DownloadRequest(url: url, videoContainer: container, destinationDirectory: destination,
                                             downloadSubtitles: true, albumOverride: "A: 100%"),
                    ffmpegDirectory: destination, client: client))
            }
        }
        for format in AudioFormat.allCases {
            shapes.append(YTDLPService.downloadArguments(
                request: DownloadRequest(url: url, kind: .audio, audioFormat: format, destinationDirectory: destination),
                ffmpegDirectory: destination))
        }
        shapes.append(YTDLPService.playlistArguments(url: url))
        shapes.append(YTDLPGlobalOptions.arguments(rateLimitKBps: 512, removeSponsorSegments: true)
                      + YTDLPService.metadataArguments(url: url))

        await withTaskGroup(of: (String, String).self) { group in
            for shape in shapes { group.addTask { (shape.joined(separator: " "), await Self.stderr(shape)) } }
            for await (shape, stderr) in group {
                #expect(stderr.contains("file://"), "rejected before reaching the URL: \(stderr) — \(shape)")
            }
        }
    }
}
