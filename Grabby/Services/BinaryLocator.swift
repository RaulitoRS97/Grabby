//
//  BinaryLocator.swift
//  Grabby
//
//  Resolves the three embedded binaries (yt-dlp, ffmpeg, deno) and builds the PATH that lets yt-dlp
//  auto-discover Deno (the JS runtime YouTube now requires) and ffmpeg — see ADR-0002.
//
//  Resolution order for yt-dlp (ADR-0006, `resolvedYTDLPURL`):
//    1. user override in Application Support (written by the in-app updater),
//    2. the copy bundled in Contents/Resources/bin,
//    3. a dev directory from the GRABBY_BIN_DIR env var (point it at ./Vendor when running from
//       Xcode before the Copy Files build phase exists).
//

import Foundation

nonisolated struct BinaryLocator: Sendable {
    /// `Contents/Resources/bin` inside the app bundle, if present.
    let bundleBinDirectory: URL?
    /// `~/Library/Application Support/Grabby/bin` — where the updater writes overrides.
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

    /// Resolve a binary by name, honouring the override → bundle → dev order. Returns the first that
    /// exists and is executable.
    func resolve(_ name: String, fileManager: FileManager = .default) -> URL? {
        for directory in searchDirectories {
            let candidate = directory.appendingPathComponent(name)
            if fileManager.isExecutableFile(atPath: candidate.path) { return candidate }
        }
        return nil
    }

    var resolvedYTDLPURL: URL? { resolve(Self.ytdlpName) }
    var resolvedFFmpegURL: URL? { resolve(Self.ffmpegName) }
    var resolvedDenoURL: URL? { resolve(Self.denoName) }

    /// Directories to prepend to PATH so spawned yt-dlp finds deno + ffmpeg without absolute paths.
    var searchDirectories: [URL] {
        [overrideDirectory, bundleBinDirectory, devBinDirectory].compactMap { $0 }
    }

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

    /// The child-process environment: inherits the current one, prepends our PATH and keeps Python's
    /// bytecode out of the app bundle.
    func childEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        env["PATH"] = pathValue(base: base["PATH"] ?? "/usr/bin:/bin")
        env["PYTHONPYCACHEPREFIX"] = Self.pythonCacheDirectory.path(percentEncoded: false)
        return env
    }
}
