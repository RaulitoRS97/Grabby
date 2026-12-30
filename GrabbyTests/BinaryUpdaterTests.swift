//
//  BinaryUpdaterTests.swift
//  GrabbyTests
//
//  Guardians for invariants I4 (checksum verified before activation) and I5 (downloaded file is a
//  real executable). The verification is pure, so these run without the network. See docs/pruebas.md
//  and docs/invariantes.md.
//

import Foundation
import Testing
@testable import Grabby

struct BinaryUpdaterTests {

    private func freshDestination() -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-updater-\(UUID().uuidString)", isDirectory: true)
        return dir.appendingPathComponent("yt-dlp")
    }

    private func cleanup(_ destination: URL) {
        try? FileManager.default.removeItem(at: destination.deletingLastPathComponent())
    }

    /// A minimal yt-dlp zipapp: a `#!` shebang followed by the ZIP magic — the shape the updater
    /// accepts (ADR-0015), like the real `yt-dlp` release asset.
    private let zipAppData = Data("#!/usr/bin/env python3\n".utf8) + Data([0x50, 0x4B, 0x03, 0x04, 0x00, 0x00])

    // MARK: helpers

    @Test func detectsZipAppFormat() {
        #expect(BinaryUpdater.looksLikeZipApp(zipAppData))                              // shebang + ZIP
        #expect(!BinaryUpdater.looksLikeZipApp(Data("#!/usr/bin/env python3\n".utf8)))  // shebang, no ZIP
        #expect(!BinaryUpdater.looksLikeZipApp(Data([0x50, 0x4B, 0x03, 0x04])))         // ZIP, no shebang
        #expect(!BinaryUpdater.looksLikeZipApp(Data("ERROR: not a binary".utf8)))       // neither (error page)
        #expect(!BinaryUpdater.looksLikeZipApp(Data([0x23, 0x21])))                     // too short
    }

    @Test func verifiesChecksumCaseInsensitively() {
        let data = Data("hello".utf8)
        let hash = BinaryUpdater.sha256Hex(data)
        #expect(BinaryUpdater.verifyChecksum(data: data, expectedHex: hash))
        #expect(BinaryUpdater.verifyChecksum(data: data, expectedHex: hash.uppercased()))
        #expect(!BinaryUpdater.verifyChecksum(data: data, expectedHex: String(repeating: "0", count: 64)))
    }

    @Test func parsesChecksumForTheRightAsset() {
        let sums = """
        1111111111111111111111111111111111111111111111111111111111111111  yt-dlp
        abcdef0000000000000000000000000000000000000000000000000000000000  yt-dlp_macos
        2222222222222222222222222222222222222222222222222222222222222222  yt-dlp.exe
        """
        // The active asset is the zipapp `yt-dlp` — its exact last-token match must NOT pick up the
        // `yt-dlp_macos` (one-file) or `yt-dlp.exe` lines (ADR-0015).
        #expect(BinaryUpdater.checksum(forAsset: BinaryUpdater.assetName, inSums: sums)
                == "1111111111111111111111111111111111111111111111111111111111111111")
        #expect(BinaryUpdater.assetName == "yt-dlp")
        #expect(BinaryUpdater.checksum(forAsset: "yt-dlp_macos", inSums: sums)
                == "abcdef0000000000000000000000000000000000000000000000000000000000")
        #expect(BinaryUpdater.checksum(forAsset: "missing", inSums: sums) == nil)
    }

    // MARK: I4 — checksum mismatch is refused and nothing is written.

    @Test func rejectsChecksumMismatch() throws {
        let destination = freshDestination()
        defer { cleanup(destination) }
        #expect(throws: UpdateError.checksumMismatch) {
            try BinaryUpdater.installVerifiedBinary(
                data: zipAppData,
                expectedChecksum: String(repeating: "a", count: 64),   // wrong
                into: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))   // never activated
    }

    // MARK: I5 — a non-executable (even with a matching checksum) is refused.

    @Test func rejectsNonExecutableEvenWhenChecksumMatches() throws {
        let destination = freshDestination()
        defer { cleanup(destination) }
        let notABinary = Data("ERROR: not a binary".utf8)
        let correctHash = BinaryUpdater.sha256Hex(notABinary)            // checksum WILL pass
        #expect(throws: UpdateError.notExecutable) {
            try BinaryUpdater.installVerifiedBinary(
                data: notABinary,
                expectedChecksum: correctHash,
                into: destination)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))   // never activated
    }

    // MARK: positive — a verified zipapp installs with the executable bit set.

    @Test func installsVerifiedExecutable() throws {
        let destination = freshDestination()
        defer { cleanup(destination) }
        let hash = BinaryUpdater.sha256Hex(zipAppData)
        try BinaryUpdater.installVerifiedBinary(data: zipAppData, expectedChecksum: hash, into: destination)

        #expect(FileManager.default.fileExists(atPath: destination.path))
        #expect(FileManager.default.isExecutableFile(atPath: destination.path))
        let perms = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int
        #expect(perms == 0o755)
    }

    // MARK: R4 — replacing a stale NON-executable binary still ends up executable.

    @Test func installOverStaleNonExecutableIsExecutable() throws {
        let destination = freshDestination()
        defer { cleanup(destination) }
        // Simulate a previously-installed binary that is NOT executable (mode 0o644).
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: destination)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: destination.path)
        #expect(!FileManager.default.isExecutableFile(atPath: destination.path))

        let hash = BinaryUpdater.sha256Hex(zipAppData)
        try BinaryUpdater.installVerifiedBinary(data: zipAppData, expectedChecksum: hash, into: destination)

        // R4: the replace must not inherit the old 0o644 — the new binary is runnable.
        #expect(FileManager.default.isExecutableFile(atPath: destination.path))
        let perms = try FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int
        #expect(perms == 0o755)
    }

    // MARK: the latest release, asked to GitHub by both update checks

    /// Stands in for GitHub, without the network.
    private final class FakeGitHub: URLProtocol {
        static let answers = [
            "https://api.github.com/repos/RaulitoRS97/Grabby/releases/latest": (200, #"{"tag_name":"v1.0.3"}"#),
            "https://api.github.com/repos/yt-dlp/yt-dlp/releases/latest": (200, #"{"tag_name":"2026.06.10"}"#),
            "https://api.github.com/repos/x/limited/releases/latest": (403, #"{"tag_name":"v9"}"#),
        ]
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {
            let (status, body) = Self.answers[request.url!.absoluteString] ?? (200, "<html>")
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        override func stopLoading() {}
    }

    /// Grabby's notice compares its version with this tag: yt-dlp's, a date, would always look newer (ADR-0026).
    @Test func theLatestReleaseIsTheOneOfTheRepositoryAskedFor() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeGitHub.self]
        let none = BinaryLocator(bundleBinDirectory: nil, overrideDirectory: freshDestination(), devBinDirectory: nil)
        let updater = BinaryUpdater(locator: none, session: URLSession(configuration: configuration))
        #expect(try await updater.latestRelease(of: AppUpdateChecker.repository) == "v1.0.3")
        #expect(try await updater.checkForUpdate() == UpdateStatus(latestVersion: "2026.06.10", currentVersion: nil))
        for repository in ["x/limited", "x/page"] {        // an error page is not a version
            await #expect(throws: UpdateError.self) { try await updater.latestRelease(of: repository) }
        }
    }
}
