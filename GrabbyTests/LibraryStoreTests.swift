//
//  LibraryStoreTests.swift
//  GrabbyTests
//
//  ADR-0023 guardians: the library lives in a file of its own, brings over a surviving history once,
//  and never modifies the shared `default.store` other programs use.
//

import Foundation
import SQLite3
import SwiftData
import Testing
@testable import Grabby

@Model final class ForeignNote {
    var text: String
    init(text: String) { self.text = text }
}

@MainActor
struct LibraryStoreTests {

    private let root: URL
    private var directory: URL { root.appending(path: "Grabby", directoryHint: .isDirectory) }
    private var legacy: URL { root.appending(path: "default.store") }

    init() throws {
        root = FileManager.default.temporaryDirectory
            .appending(path: "grabby-store-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    private func addJob(_ title: String, to container: ModelContainer) throws {
        container.mainContext.insert(DownloadJob(
            sourceURL: "https://youtu.be/dQw4w9WgXcQ", title: title,
            kind: .video, qualityHeight: 1080, allowAV1VP9: false, audioBitrateKbps: 192,
            destinationPath: "/tmp/grabby", state: .completed))
        try container.mainContext.save()
    }

    private func titles(_ container: ModelContainer) throws -> [String] {
        try container.mainContext.fetch(FetchDescriptor<DownloadJob>()).map(\.title).sorted()
    }

    private func makeLibrary() throws -> ModelContainer {
        try LibraryStore.makeContainer(directory: directory, legacyStore: legacy)
    }

    @Test func theLibraryDoesNotUseTheSharedFile() throws {
        #expect(LibraryStore.standardDirectory.lastPathComponent == "Grabby")
        #expect(LibraryStore.standardDirectory.appending(path: LibraryStore.fileName) != LibraryStore.legacySharedStore)
        let container = try makeLibrary()
        #expect(container.configurations.first?.url.lastPathComponent == LibraryStore.fileName)
        #expect(!FileManager.default.fileExists(atPath: legacy.path))   // not even created
        try? FileManager.default.removeItem(at: root)
    }

    /// The original bug: another program opening the shared file dropped Grabby's table.
    @Test func anotherProgramOpeningTheSharedFileDoesNotWipeTheHistory() throws {
        try addJob("mine", to: try makeLibrary())
        let foreign = try ModelContainer(for: ForeignNote.self, configurations: ModelConfiguration(url: legacy))
        foreign.mainContext.insert(ForeignNote(text: "theirs"))
        try foreign.mainContext.save()
        #expect(try titles(try makeLibrary()) == ["mine"])
        #expect(try foreign.mainContext.fetchCount(FetchDescriptor<ForeignNote>()) == 1)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aSurvivingHistoryIsImportedOnceAndTheOriginalKept() throws {
        let old = try ModelContainer(for: DownloadJob.self, configurations: ModelConfiguration(url: legacy))
        try addJob("old", to: old)

        let library = try makeLibrary()
        #expect(try titles(library) == ["old"])
        #expect(try titles(old) == ["old"])                     // copied, not moved
        try addJob("new", to: library)
        #expect(try titles(try makeLibrary()) == ["new", "old"])   // no second import over newer data
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
            .filter { $0.hasPrefix(".import") }
        #expect(leftovers.isEmpty)
        try? FileManager.default.removeItem(at: root)
    }

    @Test func aForeignOrCorruptSharedFileIsIgnored() throws {
        let foreign = try ModelContainer(for: ForeignNote.self, configurations: ModelConfiguration(url: legacy))
        foreign.mainContext.insert(ForeignNote(text: "theirs"))
        try foreign.mainContext.save()
        #expect(try titles(try makeLibrary()).isEmpty)
        #expect(try foreign.mainContext.fetchCount(FetchDescriptor<ForeignNote>()) == 1)

        let other = root.appending(path: "corrupt", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        let garbage = other.appending(path: "default.store")
        try Data("not a database".utf8).write(to: garbage)
        let library = try LibraryStore.makeContainer(directory: other.appending(path: "Grabby"), legacyStore: garbage)
        #expect(try titles(library).isEmpty)
        #expect(try Data(contentsOf: garbage) == Data("not a database".utf8))
        try? FileManager.default.removeItem(at: root)
    }

    /// The tests run inside Grabby.app: it must not open (nor use up the import of) the real library.
    @Test func theTestHostStaysAwayFromTheRealLibrary() {
        #expect(LibraryStore.isTestHost)
    }

    /// Deleting only `Grabby.store` leaves its `-wal` behind; that orphan must not block the import.
    @Test func anOrphanLogDoesNotBlockTheImport() throws {
        let old = try ModelContainer(for: DownloadJob.self, configurations: ModelConfiguration(url: legacy))
        try addJob("old", to: old)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data().write(to: directory.appending(path: LibraryStore.fileName + "-wal"))
        #expect(try titles(try makeLibrary()) == ["old"])
        try? FileManager.default.removeItem(at: root)
    }

    /// A shared file with a table of the right name that SwiftData can't open: start empty, don't crash.
    @Test func anUnusableImportStartsEmptyInsteadOfFailingEveryLaunch() throws {
        var database: OpaquePointer?
        #expect(sqlite3_open(legacy.path, &database) == SQLITE_OK)
        #expect(sqlite3_exec(database, "CREATE TABLE ZDOWNLOADJOB(x); INSERT INTO ZDOWNLOADJOB VALUES(1)", nil, nil, nil) == SQLITE_OK)
        sqlite3_close(database)
        #expect(try titles(try makeLibrary()).isEmpty)
        try addJob("new", to: try makeLibrary())
        #expect(try titles(try makeLibrary()) == ["new"])
        try? FileManager.default.removeItem(at: root)
    }
}
