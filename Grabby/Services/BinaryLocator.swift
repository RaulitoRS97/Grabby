//
//  BinaryLocator.swift
//  Grabby
//
//  Resolves the three embedded binaries (yt-dlp, ffmpeg, deno) and builds the PATH that lets yt-dlp
//  auto-discover Deno (the JS runtime YouTube now requires) and ffmpeg — see ADR-0002.
//
//  Resolution order (ADR-0006):
//    1. the copy bundled in Contents/Resources/bin,
//    2. a dev directory from the GRABBY_BIN_DIR env var (point it at ./Vendor when running from
//       Xcode before the Copy Files build phase exists),
//    3. Application Support.
//  yt-dlp is the exception (`resolvedYTDLPURL`): the in-app updater writes it to Application Support,
//  and that copy goes first while it is newer than the app's own.
//

import Foundation

nonisolated struct BinaryLocator: Sendable {
    /// `Contents/Resources/bin` inside the app bundle, if present.
    let bundleBinDirectory: URL?
    /// `~/Library/Application Support/Grabby/bin` — where the updater writes its yt-dlp.
    let overrideDirectory: URL
    /// Optional dev directory from `GRABBY_BIN_DIR`.
    let devBinDirectory: URL?

    static let ytdlpName = "yt-dlp"
    static let ffmpegName = "ffmpeg"
    static let denoName = "deno"

    /// Standard locator wired from the main bundle + Application Support + env.
    static func standard(
        bundle: Bundle = .main,
        fileManager: FileManager = .default,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> BinaryLocator {
        let bundleBin = bundle.resourceURL?.appendingPathComponent("bin", isDirectory: true)
        let appSupport = (try? fileManager.url(for: .applicationSupportDirectory,
                                               in: .userDomainMask,
                                               appropriateFor: nil,
                                               create: false))
        let override = (appSupport ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("Grabby/bin", isDirectory: true)
        let dev = environment["GRABBY_BIN_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
        return BinaryLocator(bundleBinDirectory: bundleBin,
                             overrideDirectory: override,
                             devBinDirectory: dev)
    }

    /// Resolve a binary by name: the first of `searchDirectories` that has it and can run it.
    func resolve(_ name: String) -> URL? { Self.resolve(name, in: searchDirectories) }

    private static func resolve(_ name: String, in directories: [URL]) -> URL? {
        directories.map { $0.appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    /// The updater's yt-dlp while it is newer than the app's own. Otherwise, someone who once updated it
    /// would keep that old copy after installing a newer Grabby. If a version can't be read, the
    /// updater's wins: it is a verified download the user asked for.
    var resolvedYTDLPURL: URL? {
        guard let updated = Self.resolve(Self.ytdlpName, in: [overrideDirectory]),
              let own = Self.resolve(Self.ytdlpName, in: ownDirectories)
        else { return resolve(Self.ytdlpName) }
        guard let updatedVersion = YTDLPVersion(zipApp: updated), let ownVersion = YTDLPVersion(zipApp: own)
        else { return updated }
        return updatedVersion > ownVersion ? updated : own
    }
    var resolvedFFmpegURL: URL? { resolve(Self.ffmpegName) }
    var resolvedDenoURL: URL? { resolve(Self.denoName) }

    /// Directories to prepend to PATH so spawned yt-dlp finds deno + ffmpeg without absolute paths.
    /// Application Support goes last: helpers found there are leftovers that nothing updates.
    var searchDirectories: [URL] { ownDirectories + [overrideDirectory] }

    private var ownDirectories: [URL] { [bundleBinDirectory, devBinDirectory].compactMap(\.self) }

    /// `bin/python/bin` for each search dir — the embedded relocatable Python lives there (ADR-0015).
    /// yt-dlp is now the Python *zipapp* (`#!/usr/bin/env python3`), so its `python3` must be on PATH;
    /// the slow PyInstaller one-file is gone (it cost ~9 s to start on every launch). deno/ffmpeg stay
    /// as native binaries directly in `bin/`.
    var pythonBinDirectories: [URL] {
        searchDirectories.map { $0.appendingPathComponent("python/bin", isDirectory: true) }
    }

    /// A PATH value with our binary directories (and the embedded Python's bin) prepended to the
    /// existing one. Order: binaries first (deno/ffmpeg), then the Python bin (for the zipapp shebang).
    func pathValue(base: String = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin") -> String {
        let dirs = (searchDirectories + pythonBinDirectories).map { $0.path(percentEncoded: false) }
        return (dirs + [base]).joined(separator: ":")
    }

    /// Where the embedded Python keeps its compiled bytecode. By default it writes `.pyc` files next to
    /// the sources, i.e. INSIDE the signed app, which invalidates its signature on first use (ADR-0015).
    static var pythonCacheDirectory: URL {
        URL.cachesDirectory.appending(path: "com.raul.Grabby/pycache", directoryHint: .isDirectory)
    }

    /// The certificates of the certificate authorities that macOS trusts. The embedded ffmpeg, which connects by
    /// itself to live streams, checks them but looks for them in a folder of the machine that built it (ADR-0025).
    private static let systemCertificates = "/etc/ssl/cert.pem"

    /// The child-process environment: inherits the current one, prepends our PATH, keeps Python's bytecode out
    /// of the app bundle and tells ffmpeg where the certificates are.
    func childEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["PATH"] = pathValue(base: base["PATH"] ?? "/usr/bin:/bin")
        env["PYTHONPYCACHEPREFIX"] = Self.pythonCacheDirectory.path(percentEncoded: false)
        env["SSL_CERT_FILE"] = base["SSL_CERT_FILE"] ?? Self.systemCertificates
        return env
    }
}
