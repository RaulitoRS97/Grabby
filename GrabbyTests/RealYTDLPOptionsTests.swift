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
                var onlyTheAuthors = DownloadRequest(url: url, videoContainer: container, destinationDirectory: destination,
                                                     downloadSubtitles: true)
                onlyTheAuthors.automaticSubtitles = false
                shapes.append(YTDLPService.downloadArguments(request: onlyTheAuthors, ffmpegDirectory: destination, client: client))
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

        // A few at a time: all at once, each takes so long on a busy Mac that it runs out of time.
        for start in stride(from: 0, to: shapes.count, by: 4) {
            await withTaskGroup(of: (String, String).self) { group in
                for shape in shapes[start..<min(start + 4, shapes.count)] {
                    group.addTask { (shape.joined(separator: " "), await Self.stderr(shape)) }
                }
                for await (shape, stderr) in group {
                    #expect(stderr.contains("file://"), "rejected before reaching the URL: \(stderr) — \(shape)")
                }
            }
        }
    }

    /// Grabby reads the version from inside the file; it must be the one yt-dlp itself reports (ADR-0006).
    @Test(.enabled(if: BinaryLocator.standard().resolvedYTDLPURL != nil))
    func versionReadFromTheFileIsTheReportedOne() async throws {
        let locator = BinaryLocator.standard()
        let ytdlp = try #require(locator.resolvedYTDLPURL)
        let process = ProcessLineStream(executableURL: ytdlp, arguments: ["--version"],
                                        environment: locator.childEnvironment())
        let reported = try await process.runCollectingOutput(timeout: .seconds(30), timeoutError: { CancellationError() })
        #expect(YTDLPVersion(zipApp: ytdlp) == YTDLPVersion(reported.trimmingCharacters(in: .whitespacesAndNewlines)))
        #expect(YTDLPVersion(zipApp: ytdlp) != nil)
    }

    /// What the real yt-dlp prints about a saved video description with these sizes, without downloading it.
    private static func answer(about sizes: [(Int, Int)], extra: String = "", _ arguments: [String]) async throws -> String {
        let formats = sizes.map { width, height in
            #"{"format_id":"\#(width)","url":"http://localhost/v","ext":"mp4","vcodec":"avc1.640028","acodec":"none","width":\#(width),"height":\#(height)}"#
        } + [#"{"format_id":"140","url":"http://localhost/a","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2"}"#]
        let info = FileManager.default.temporaryDirectory.appending(path: "grabby-info-\(UUID().uuidString).json")
        try Data(#"{"id":"x","title":"t","extractor":"youtube","_type":"video","webpage_url":"http://localhost/v",\#(extra)"formats":[\#(formats.joined(separator: ","))]}"#.utf8)
            .write(to: info)
        defer { try? FileManager.default.removeItem(at: info) }

        let locator = BinaryLocator.standard()
        let process = ProcessLineStream(
            executableURL: try #require(locator.resolvedYTDLPURL),
            arguments: ["--ignore-config", "--load-info-json", info.path, "--simulate"] + arguments,
            environment: locator.childEnvironment())
        return try await process.runCollectingOutput(timeout: .seconds(30), timeoutError: { CancellationError() })
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The version it picks for the quality Grabby asks for.
    private static func pickedSize(from sizes: [(Int, Int)], quality: VideoQuality, allowAV1VP9: Bool) async throws -> String {
        let request = DownloadRequest(url: "u", quality: quality, allowAV1VP9: allowAV1VP9,
                                      destinationDirectory: FileManager.default.temporaryDirectory)
        return try await answer(about: sizes, ["--print", "%(width)sx%(height)s",
                                               "-f", request.formatSelector, "-S", try #require(request.sortOrder)])
    }

    /// It must work in the very folder Grabby looks at, whatever its name: with another one, it left a stray
    /// folder behind and the recording of a live stream couldn't be saved (ADR-0016).
    @Test(.enabled(if: BinaryLocator.standard().resolvedYTDLPURL != nil),
          arguments: ["100% Live", "50%% off", "%(title)s %d", "Año [x] & 'y'"])
    func worksInTheFolderItIsGiven(name: String) async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: name, directoryHint: .isDirectory)
        let request = DownloadRequest(url: "u", destinationDirectory: folder)
        let file = try await Self.answer(about: [(1920, 1080)], ["--print", "filename"]
            + YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil))
        #expect(file == folder.path(percentEncoded: false) + "t [x].mp4")
    }

    /// Without the automatic subtitles, the author's in Latin American Spanish serve whoever asks for Spanish, and
    /// a language that merely begins with the same letters doesn't (ADR-0027).
    @Test(.enabled(if: BinaryLocator.standard().resolvedYTDLPURL != nil))
    func theAuthorsSubtitlesInAnyVariantAreFound() async throws {
        func track(_ code: String) -> String { #""\#(code)":[{"url":"http://localhost/s","ext":"vtt"}]"# }
        var request = DownloadRequest(url: "u", destinationDirectory: FileManager.default.temporaryDirectory,
                                      downloadSubtitles: true, subtitleLanguage: "es")
        request.automaticSubtitles = false
        let chosen = try await Self.answer(
            about: [(1920, 1080)],
            extra: #""subtitles":{\#(track("es-419")),\#(track("est"))},"automatic_captions":{\#(track("es"))},"#,
            ["--print", "%(requested_subtitles)j"] + YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil))
        #expect(chosen.contains("es-419") && !chosen.contains("est\"") && !chosen.contains("\"es\""))
    }

    /// What the user gets for a quality, decided by yt-dlp itself: a vertical video used to come out at
    /// 480x854 for 1080p, and to fail for 720p (ADR-0004).
    @Test(.enabled(if: BinaryLocator.standard().resolvedYTDLPURL != nil), arguments: [false, true])
    func qualityMeansTheShorterSide(allowAV1VP9: Bool) async throws {
        let horizontal = [(854, 480), (1280, 720), (1920, 1080)]
        let vertical = horizontal.map { ($0.1, $0.0) }
        let widescreen = [(854, 354), (1280, 532), (1920, 798)]
        async let short = Self.pickedSize(from: vertical, quality: .p1080, allowAV1VP9: allowAV1VP9)
        async let lowShort = Self.pickedSize(from: vertical, quality: .p720, allowAV1VP9: allowAV1VP9)
        async let trailer = Self.pickedSize(from: widescreen, quality: .p1080, allowAV1VP9: allowAV1VP9)
        async let limited = Self.pickedSize(from: horizontal, quality: .p720, allowAV1VP9: allowAV1VP9)
        #expect(try await short == "1080x1920")
        #expect(try await lowShort == "720x1280")
        #expect(try await trailer == "1920x798")
        #expect(try await limited == "1280x720")   // still a limit, not just "the best"
    }
}
