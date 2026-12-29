//
//  LibraryStore.swift
//  Grabby
//
//  Opens the SwiftData library in a file only Grabby uses (ADR-0023). SwiftData's default location for
//  a non-sandboxed app is `~/Library/Application Support/default.store`, a name every such program
//  shares: each one that opens it migrates the file to ITS schema and drops the others' tables, which
//  silently wiped Grabby's history.
//

import Foundation
import OSLog
import SwiftData
import SQLite3

enum LibraryStore {

    static let fileName = "Grabby.store"

    static var standardDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "Grabby", directoryHint: .isDirectory)
    }

    /// The shared file Grabby used before ADR-0023. It belongs to other programs too: only ever COPIED,
    /// never opened in place (opening it is what wipes the others) and never deleted.
    static var legacySharedStore: URL {
        URL.applicationSupportDirectory.appending(path: "default.store")
    }

    /// Whether this process is hosting the unit tests (they run inside Grabby.app). The app must then
    /// leave the user's real library, queue and settings alone.
    static var isTestHost: Bool { ProcessInfo.processInfo.environment["XCTestBundlePath"] != nil }

    static func makeContainer(directory: URL = standardDirectory,
                              legacyStore: URL = legacySharedStore) throws -> ModelContainer {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return try withExclusiveLock(in: directory) {
            let store = directory.appending(path: fileName)
            guard !FileManager.default.fileExists(atPath: store.path) else { return try open(store) }

            // First launch. Under the lock nobody else has the library open, so any file with its name
            // is a leftover; an orphan `-wal` would otherwise block or corrupt the new library.
            removeStoreFiles(at: store)
            let imported = importLegacyHistory(from: legacyStore, to: store)
            do {
                return try open(store)
            } catch {
                // Leave no half-made file: it would pass for the library on the next launch and the old
                // history would never be imported (e.g. a nearly full disk).
                removeStoreFiles(at: store)
                guard imported else { throw error }
            }
            // The imported copy itself is unusable. The original is untouched; start clean rather than
            // failing on every launch.
            do {
                return try open(store)
            } catch {
                removeStoreFiles(at: store)
                throw error
            }
        }
    }

    private static func open(_ url: URL) throws -> ModelContainer {
        try ModelContainer(for: DownloadJob.self, configurations: ModelConfiguration(url: url))
    }

    /// Serialize opening the library between Grabby processes (the installed app and one run from Xcode):
    /// two first launches at once would otherwise import over each other.
    private static func withExclusiveLock<T>(in directory: URL, _ body: () throws -> T) throws -> T {
        let descriptor = Darwin.open(directory.appending(path: ".library.lock").path, O_CREAT | O_RDWR, 0o600)
        guard descriptor >= 0 else { return try body() }   // unwritable folder: opening reports it better
        defer { close(descriptor) }   // also releases the lock
        flock(descriptor, LOCK_EX)
        return try body()
    }

    /// Bring over a history that still survives in the shared file. Returns whether a copy was put in
    /// place. Caller holds the lock and has cleared the destination.
    private static func importLegacyHistory(from legacy: URL, to store: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: legacy.path) else { return false }

        let staging = store.deletingLastPathComponent().appending(path: ".import-\(UUID().uuidString)",
                                                                  directoryHint: .isDirectory)
        defer { try? fm.removeItem(at: staging) }
        do {
            try fm.createDirectory(at: staging, withIntermediateDirectories: true)
            let copy = staging.appending(path: fileName)
            // The database plus its write-ahead log. `-shm` is only an index SQLite rebuilds.
            for suffix in ["", "-wal"] where fm.fileExists(atPath: legacy.path + suffix) {
                try fm.copyItem(atPath: legacy.path + suffix, toPath: copy.path + suffix)
            }
            guard downloadCount(inStoreAt: copy) > 0 else { return false }
            for suffix in ["-wal", ""] where fm.fileExists(atPath: copy.path + suffix) {
                try fm.moveItem(atPath: copy.path + suffix, toPath: store.path + suffix)
            }
            return true
        } catch {
            Logger(subsystem: "com.raul.Grabby", category: "library")
                .error("Importing the old history failed: \(error.localizedDescription, privacy: .public)")
            removeStoreFiles(at: store)   // never leave half an import behind
            return false
        }
    }

    /// Rows in Grabby's table, or 0 when the file isn't a readable database or has no such table
    /// (another program was the last to migrate it).
    private static func downloadCount(inStoreAt url: URL) -> Int {
        var database: OpaquePointer?
        defer { sqlite3_close(database) }
        guard sqlite3_open_v2(url.path, &database, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return 0 }
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        guard sqlite3_prepare_v2(database, "SELECT COUNT(*) FROM ZDOWNLOADJOB", -1, &statement, nil) == SQLITE_OK,
              sqlite3_step(statement) == SQLITE_ROW else { return 0 }
        return Int(sqlite3_column_int64(statement, 0))
    }

    private static func removeStoreFiles(at store: URL) {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            try? FileManager.default.removeItem(atPath: store.path + suffix)
        }
    }
}
