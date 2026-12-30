//
//  BinaryUpdater.swift
//  Grabby
//
//  Keeps yt-dlp fresh without recompiling the app (ADR-0006, ADR-0015). Downloads the latest yt-dlp
//  *zipapp* (the small pure-Python `yt-dlp` asset, run by the embedded Python — not the slow
//  PyInstaller one-file), then — BEFORE activating it in Application Support — verifies:
//    I4: its SHA-256 matches the published SHA2-256SUMS line, and
//    I5: it is a real yt-dlp zipapp (a `#!` shebang followed by a ZIP), not an error page.
//  Only then is it atomically installed. A file that fails either check is never written/run.
//
//  The verification + install logic is pure/`nonisolated static` so the I4/I5 guardians can exercise
//  it without the network.
//

import Foundation
import CryptoKit

nonisolated enum UpdateError: LocalizedError, Sendable, Equatable {
    case noBinaryFound
    case checksumUnavailable
    case checksumMismatch          // I4
    case notExecutable             // I5
    case network(String)

    var errorDescription: String? {
        switch self {
        case .noBinaryFound: return String(localized: "Couldn't locate yt-dlp to check its version.")
        case .checksumUnavailable: return String(localized: "The published checksum couldn't be found, so the update was refused.")
        case .checksumMismatch: return String(localized: "The downloaded yt-dlp failed its checksum check and was discarded.")
        case .notExecutable: return String(localized: "The downloaded file wasn't a valid executable and was discarded.")
        case .network(let detail): return String(localized: "Update failed: \(detail)")
        }
    }
}

/// Result of an update check.
nonisolated struct UpdateStatus: Sendable, Equatable {
    let latestVersion: String
    let currentVersion: String?
    var updateAvailable: Bool {
        guard let currentVersion else { return true }
        return latestVersion != currentVersion
    }
}

actor BinaryUpdater {

    private let locator: BinaryLocator
    private let session: URLSession

    /// The pure-Python zipapp asset (run by the embedded Python). NOT `yt-dlp_macos` (the slow
    /// PyInstaller one-file). Its SHA-256 is published in the same SHA2-256SUMS file (ADR-0015).
    static let assetName = "yt-dlp"
    private static let repository = "yt-dlp/yt-dlp"
    private static let binaryURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/\(assetName)")!
    private static let checksumsURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS")!

    init(locator: BinaryLocator = .standard(), session: URLSession = .shared) {
        self.locator = locator
        self.session = session
    }

    // MARK: Public

    /// Compare the active yt-dlp's version with the latest GitHub release.
    func checkForUpdate() async throws -> UpdateStatus {
        let latest = try await latestRelease(of: Self.repository)
        let current = await currentVersion()
        return UpdateStatus(latestVersion: latest, currentVersion: current)
    }

    /// Download, verify (I4 + I5) and atomically install the latest yt-dlp into Application Support.
    /// Returns the latest version string on success.
    @discardableResult
    func performUpdate() async throws -> String {
        let version = try await latestRelease(of: Self.repository)
        let (data, _) = try await get(Self.binaryURL)
        let (sumsData, _) = try await get(Self.checksumsURL)
        let sumsText = String(decoding: sumsData, as: UTF8.self)

        guard let expected = Self.checksum(forAsset: Self.assetName, inSums: sumsText) else {
            throw UpdateError.checksumUnavailable
        }
        try Self.installVerifiedBinary(data: data,
                                       expectedChecksum: expected,
                                       into: locator.overrideDirectory.appendingPathComponent(BinaryLocator.ytdlpName))
        return version
    }

    // MARK: Network

    /// The tag of the latest release of a GitHub repository.
    func latestRelease(of repository: String) async throws -> String {
        let (data, _) = try await get(URL(string: "https://api.github.com/repos/\(repository)/releases/latest")!)
        struct Release: Decodable { let tag_name: String }
        do {
            return try JSONDecoder().decode(Release.self, from: data).tag_name
        } catch {
            throw UpdateError.network(String(localized: "couldn't read the latest release."))
        }
    }

    private func get(_ url: URL) async throws -> (Data, URLResponse) {
        do {
            var request = URLRequest(url: url)
            request.setValue("Grabby", forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            // Validate the HTTP status: a 403 rate-limit / 404 / 503 returns a non-empty error-page
            // body that URLSession does NOT throw on. Without this check that body flows downstream and
            // gets hashed/decoded, surfacing a misleading "checksum failed" instead of "GitHub is
            // unreachable". I4/I5 still prevent installing it, but the diagnostic would be wrong (L3).
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw UpdateError.network(String(localized: "GitHub responded with HTTP \(http.statusCode)."))
            }
            return (data, response)
        } catch let error as UpdateError {
            throw error
        } catch {
            throw UpdateError.network(error.localizedDescription)
        }
    }

    private func currentVersion() async -> String? {
        guard let ytdlp = locator.resolvedYTDLPURL else { return nil }
        let process = ProcessLineStream(executableURL: ytdlp,
                                        arguments: ["--version"],
                                        environment: locator.childEnvironment())
        // Bounded by the same timeout as a metadata probe — a hung `--version` must never wedge the
        // Settings "Check for Updates" flow (N4). `try?` intentionally collapses EVERY failure
        // (timeout, non-zero exit, launch failure) to nil = "version unknown": a binary that can't
        // report its version is shown as "unknown" and the updater offers to (re)install it, which is
        // the right remedy whether it's merely stale or actually broken (T9).
        let output = try? await process.runCollectingOutput(
            timeout: .seconds(Constants.metadataFetchTimeoutSeconds),
            timeoutError: { CancellationError() })
        let trimmed = (output ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // MARK: Pure verification + install (nonisolated, testable)

    /// SHA-256 of `data` as lowercase hex.
    nonisolated static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// I4: does `data` hash to `expectedHex` (case-insensitive)?
    nonisolated static func verifyChecksum(data: Data, expectedHex: String) -> Bool {
        sha256Hex(data).caseInsensitiveCompare(expectedHex.trimmingCharacters(in: .whitespaces)) == .orderedSame
    }

    /// I5: does `data` look like the yt-dlp Python *zipapp* — a `#!` shebang line followed by a ZIP
    /// (local-file-header magic `PK\x03\x04`)? This rejects a GitHub error page (HTML/JSON) that
    /// URLSession won't throw on, the same role the Mach-O check played for the old one-file binary.
    nonisolated static func looksLikeZipApp(_ data: Data) -> Bool {
        let bytes = [UInt8](data.prefix(256))
        guard bytes.count >= 4, bytes[0] == 0x23, bytes[1] == 0x21 else { return false }   // "#!"
        let zip: [UInt8] = [0x50, 0x4B, 0x03, 0x04]                                          // "PK\x03\x04"
        for i in 0...(bytes.count - 4) where Array(bytes[i..<i + 4]) == zip { return true }
        return false
    }

    /// Extract the hash for `asset` from a SHA2-256SUMS body (`<hex>  yt-dlp`).
    nonisolated static func checksum(forAsset asset: String, inSums sums: String) -> String? {
        for line in sums.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count >= 2 else { continue }
            if parts.last.map(String.init) == asset {
                return String(parts[0])
            }
        }
        return nil
    }

    /// Verify (I4 + I5) then atomically install. Throws — and writes nothing — if either check fails.
    nonisolated static func installVerifiedBinary(
        data: Data,
        expectedChecksum: String,
        into destination: URL,
        fileManager: FileManager = .default
    ) throws {
        guard verifyChecksum(data: data, expectedHex: expectedChecksum) else { throw UpdateError.checksumMismatch }
        guard looksLikeZipApp(data) else { throw UpdateError.notExecutable }

        let directory = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        let temp = directory.appendingPathComponent(".yt-dlp.\(UUID().uuidString).tmp")
        // Clean up the temp on ANY failure after this point: a replaceItemAt/moveItem that throws
        // (permissions, cross-volume, disk full mid-rename) would otherwise leave a ~30 MB executable
        // .tmp orphaned in Application Support, accumulating across failed updates (L9). A successful
        // install consumes the temp, so this remove is then a harmless no-op.
        defer { try? fileManager.removeItem(at: temp) }
        try data.write(to: temp, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: temp.path)

        let finalURL: URL
        if fileManager.fileExists(atPath: destination.path) {
            // `replaceItemAt` can preserve the OLD destination's attributes (e.g. a stale 0o644),
            // leaving the new binary non-executable. Re-apply the mode on the resulting path below.
            finalURL = (try fileManager.replaceItemAt(destination, withItemAt: temp)) ?? destination
        } else {
            try fileManager.moveItem(at: temp, to: destination)
            finalURL = destination
        }
        try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: finalURL.path)
    }
}
