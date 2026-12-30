//
//  BotCheckFallbackTests.swift
//  GrabbyTests
//
//  ADR-0022 guardians: when YouTube bot-checks the network, the service retries with the embedded
//  player, remembers it for a while, and never does so for unrelated errors. A shell script stands in
//  for yt-dlp and logs one line per launch, so the tests see exactly which client ran and in what order.
//

import Foundation
import Testing
@testable import Grabby

@MainActor
struct BotCheckFallbackTests {

    private static let botError = "ERROR: [youtube] x: Sign in to confirm you’re not a bot. Use --cookies"
    private static let video = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"

    /// A fake yt-dlp in its own folder. `standard`/`embedded` are the shell bodies run for each client.
    private struct FakeYTDLP {
        let directory: URL
        var locator: BinaryLocator {
            BinaryLocator(bundleBinDirectory: nil, overrideDirectory: directory, devBinDirectory: nil)
        }

        init(standard: String, embedded: String) throws {
            directory = FileManager.default.temporaryDirectory
                .appending(path: "grabby-bot-\(UUID().uuidString)", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let script = """
            #!/bin/sh
            home=""
            for a in "$@"; do case "$a" in home:*) home="${a#home:}";; esac; done
            case "$*" in
              *player_client=web_embedded*) echo embedded >> "\(directory.path)/log"; \(embedded) ;;
              *) echo standard >> "\(directory.path)/log"; \(standard) ;;
            esac
            """
            let file = directory.appending(path: "yt-dlp")
            try Data(script.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        /// Clients launched so far, in order.
        var launches: [String] {
            let text = (try? String(contentsOf: directory.appending(path: "log"), encoding: .utf8)) ?? ""
            return text.split(separator: "\n").map(String.init)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    }

    private static func fail(_ message: String) -> String { "echo '\(message)' >&2; exit 1" }
    private static let blocked = fail(botError.replacingOccurrences(of: "'", with: ""))
    private static let metadata = #"echo '{"id":"x","title":"from embedded","formats":[]}'"#
    private static let produceFile = #"echo data > "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4""#

    // MARK: Metadata

    @Test func metadataFallsBackToTheEmbeddedPlayer() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.metadata)
        defer { fake.cleanUp() }
        let result = try await YTDLPService(locator: fake.locator).fetchMetadata(url: Self.video)
        #expect(result.title == "from embedded")
        #expect(fake.launches == ["standard", "embedded"])
    }

    @Test func aKnownBlockGoesStraightToTheEmbeddedPlayer() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.metadata)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        _ = try await service.fetchMetadata(url: Self.video)
        _ = try await service.fetchMetadata(url: Self.video)
        #expect(fake.launches == ["standard", "embedded", "embedded"])
    }

    @Test func theBlockIsForgottenOnceItsMemoryExpires() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.metadata)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator, botCheckMemory: .zero)
        _ = try await service.fetchMetadata(url: Self.video)
        _ = try await service.fetchMetadata(url: Self.video)
        #expect(fake.launches == ["standard", "embedded", "standard", "embedded"])
    }

    /// While gated, a video the embedded player can't serve still gets one try with the standard
    /// clients, and their success proves the block is over.
    @Test func aStandardSuccessClearsTheBlock() async throws {
        let flag = FileManager.default.temporaryDirectory.appending(path: "grabby-flag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: flag) }
        let recovered = "if [ -e '\(flag.path)' ]; then \(Self.metadata); else \(Self.blocked); fi"
        let fake = try FakeYTDLP(standard: recovered, embedded: Self.blocked)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        await #expect(throws: YTDLPError.botCheck) { try await service.fetchMetadata(url: Self.video) }
        try Data().write(to: flag)
        _ = try await service.fetchMetadata(url: Self.video)
        _ = try await service.fetchMetadata(url: Self.video)
        #expect(fake.launches == ["standard", "embedded", "embedded", "standard", "standard"])
    }

    /// Once the block lifts, a video that can't be embedded must not stay stuck on the embedded
    /// player's own refusal, which carries no bot text.
    @Test func aVideoThatCannotBeEmbeddedRecoversWithTheNetwork() async throws {
        let flag = FileManager.default.temporaryDirectory.appending(path: "grabby-flag-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: flag) }
        let notEmbeddable = Self.fail("ERROR: Video unavailable. Playback on other websites has been disabled")
        let fake = try FakeYTDLP(
            standard: "if [ -e '\(flag.path)' ]; then \(Self.metadata); else \(Self.blocked); fi",
            embedded: "if [ -e '\(flag.path)' ]; then \(notEmbeddable); else \(Self.blocked); fi")
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        await #expect(throws: YTDLPError.botCheck) { try await service.fetchMetadata(url: Self.video) }
        try Data().write(to: flag)
        #expect(try await service.fetchMetadata(url: Self.video).isFromEmbeddedPlayer == false)
        #expect(fake.launches == ["standard", "embedded", "embedded", "standard"])
    }

    /// While still blocked, the embedded player's specific error wins over the generic bot message.
    @Test func whileBlockedTheEmbeddedErrorIsTheOneReported() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.fail("ERROR: Private video"))
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        let expected = YTDLPError.metadataFailed(String(localized: "This is a private video and can't be downloaded."))
        await #expect(throws: expected) { try await service.fetchMetadata(url: Self.video) }
        await #expect(throws: expected) { try await service.fetchMetadata(url: Self.video) }
        #expect(fake.launches == ["standard", "embedded", "embedded", "standard"])
    }

    /// A long standard download that began before the block must not erase it when it finishes.
    @Test func anOlderSuccessDoesNotClearANewerBlock() async throws {
        let slowDownload = "case \"$*\" in *home:*) sleep 1; \(Self.produceFile) ;; *) \(Self.blocked) ;; esac"
        let fake = try FakeYTDLP(standard: slowDownload, embedded: Self.metadata)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        let stream = await service.download(
            DownloadRequest(url: Self.video, destinationDirectory: fake.directory.appending(path: "out")),
            jobID: UUID(), skipSponsorBlock: false)
        for _ in 0..<100 where fake.launches.isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        _ = try await service.fetchMetadata(url: Self.video)      // refused while the download runs
        #expect(try await consume(stream).count == 1)
        _ = try await service.fetchMetadata(url: Self.video)
        #expect(fake.launches == ["standard", "standard", "embedded", "embedded"])
    }

    /// A run that delivered its file and then failed must not be repeated with the other client.
    @Test func aDeliveredFileIsNeverDownloadedTwice() async throws {
        let deliverThenFail = "\(Self.produceFile); \(Self.fail("ERROR: Conversion failed!"))"
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: deliverThenFail)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        let request = DownloadRequest(url: Self.video, destinationDirectory: fake.directory.appending(path: "out"))
        for _ in 0..<2 {
            let stream = await service.download(request, jobID: UUID(), skipSponsorBlock: false)
            await #expect(throws: (any Error).self) { try await consume(stream) }
        }
        #expect(fake.launches == ["standard", "embedded", "embedded"])
    }

    @Test func bothClientsBlockedGivesTheBotMessageAfterTwoRuns() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.blocked)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        await #expect(throws: YTDLPError.botCheck) { try await service.fetchMetadata(url: Self.video) }
        #expect(fake.launches == ["standard", "embedded"])
        #expect(YTDLPError.botCheck.errorDescription == ErrorMessages.botCheck)
    }

    @Test func unrelatedFailuresNeverTryTheOtherClient() async throws {
        let fake = try FakeYTDLP(standard: Self.fail("ERROR: Private video"), embedded: Self.metadata)
        defer { fake.cleanUp() }
        _ = try? await YTDLPService(locator: fake.locator).fetchMetadata(url: Self.video)
        #expect(fake.launches == ["standard"])
    }

    @Test func otherSitesNeverUseTheEmbeddedPlayer() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.metadata)
        defer { fake.cleanUp() }
        _ = try? await YTDLPService(locator: fake.locator).fetchMetadata(url: "https://example.com/v")
        #expect(fake.launches == ["standard"])
    }

    // MARK: Download

    private func consume(_ stream: AsyncThrowingStream<DownloadEvent, Error>) async throws -> [String] {
        var paths: [String] = []
        for try await event in stream { if case .producedFile(let path) = event { paths.append(path) } }
        return paths
    }

    @Test func downloadFallsBackAndDeliversTheFile() async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.produceFile)
        defer { fake.cleanUp() }
        let destination = fake.directory.appending(path: "out", directoryHint: .isDirectory)
        let jobID = UUID()
        let stream = await YTDLPService(locator: fake.locator).download(
            DownloadRequest(url: Self.video, destinationDirectory: destination), jobID: jobID, skipSponsorBlock: false)
        let paths = try await consume(stream)
        #expect(paths == [destination.appending(path: "v.mp4").path])
        #expect(FileManager.default.fileExists(atPath: paths.first ?? ""))
        #expect(fake.launches == ["standard", "embedded"])
        let sandbox = YTDLPService.intermediateDirectory(for: jobID, in: destination)
        #expect(!FileManager.default.fileExists(atPath: sandbox.path))
    }

    /// The user cancels while the first run is dying with the bot check: the second must not start.
    @Test func cancelDuringTheFirstRunPreventsTheSecond() async throws {
        let slow = "trap \"\(Self.blocked)\" INT; sleep 20 >/dev/null 2>&1 & wait"
        let fake = try FakeYTDLP(standard: slow, embedded: Self.produceFile)
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator)
        let jobID = UUID()
        let stream = await service.download(
            DownloadRequest(url: Self.video, destinationDirectory: fake.directory), jobID: jobID, skipSponsorBlock: false)
        for _ in 0..<100 where fake.launches.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        try await Task.sleep(for: .milliseconds(200))   // let the shell install its trap
        await service.cancel(jobID: jobID)
        await #expect(throws: (any Error).self) { try await consume(stream) }
        #expect(fake.launches == ["standard"])
    }

    /// Neither a full disk nor a refused subtitle depends on the client: the manager deals with them, and another run
    /// would only fetch the video again.
    @Test(arguments: [("ERROR: Conversion failed!", YTDLPError.diskFull),
                      ("ERROR: Unable to download video subtitles for es: HTTP Error 429", .subtitlesUnavailable)])
    func whatTheOtherClientCannotFixIsNotTriedWithIt(message: String, error: YTDLPError) async throws {
        let fake = try FakeYTDLP(standard: Self.blocked, embedded: Self.fail(message))
        defer { fake.cleanUp() }
        let service = YTDLPService(locator: fake.locator, fullDiskBytes: .max)
        let request = DownloadRequest(url: Self.video, destinationDirectory: fake.directory.appending(path: "out"))
        for _ in 0..<2 {
            let stream = await service.download(request, jobID: UUID(), skipSponsorBlock: false)
            await #expect(throws: error) { try await consume(stream) }
        }
        #expect(fake.launches == ["standard", "embedded", "embedded"])
    }

    // MARK: Classification and arguments

    @Test func botCheckIsRecognizedWithEitherApostropheAndBeatsTransient() {
        for text in ["Sign in to confirm you’re not a bot", "Sign in to confirm you're not a bot"] {
            let error = ProcessError.terminated(code: 1, stderr: "WARNING: HTTP Error 429\nERROR: \(text)")
            #expect(YTDLPService.mapDownloadError(error) == .botCheck)
            #expect(YTDLPService.mapMetadataError(error) == .botCheck)
        }
        let age = ProcessError.terminated(code: 1, stderr: "ERROR: Sign in to confirm your age")
        #expect(YTDLPService.mapDownloadError(age) != .botCheck)
    }

    @Test func embeddedAudioPrefersASmallMuxedStreamOverFullVideo() {
        for format in AudioFormat.allCases {
            let request = DownloadRequest(url: Self.video, kind: .audio, audioFormat: format,
                                          destinationDirectory: URL(fileURLWithPath: "/tmp"))
            #expect(request.formatSelector(for: .embedded).hasSuffix("ba/93/18/b"))
            #expect(request.formatSelector(for: .standard) == request.formatSelector)
        }
    }

    /// The picker's promise must match what yt-dlp does with each kind of format list.
    @Test func copyLabelMatchesTheStreamsTheVideoHas() throws {
        func metadata(_ formats: String) throws -> VideoMetadata {
            try YTDLPService.decodeMetadata(from: #"{"id":"x","title":"t","formats":[\#(formats)]}"#)
        }
        let muxed = #"{"format_id":"18","vcodec":"avc1.42","acodec":"mp4a.40.2"}"#
        let opus = #"{"format_id":"251","vcodec":"none","acodec":"opus"}"#
        let aac = #"{"format_id":"140","vcodec":"none","acodec":"mp4a.40.2"}"#

        let standard = try metadata([muxed, opus, aac].joined(separator: ","))
        #expect(standard.canCopyAudio(as: .opus) == true && standard.canCopyAudio(as: .m4a) == true)
        let embedded = try metadata(muxed)
        #expect(embedded.canCopyAudio(as: .opus) == false && embedded.canCopyAudio(as: .m4a) == true)
        // yt-dlp picks the audio-only Opus stream here and re-encodes it, ignoring the muxed AAC.
        #expect(try metadata([muxed, opus].joined(separator: ",")).canCopyAudio(as: .m4a) == false)
        // A site that doesn't name its codecs: unknown, not "re-encoded".
        #expect(try metadata(#"{"format_id":"0","ext":"mp4"}"#).canCopyAudio(as: .m4a) == nil)
    }
}
