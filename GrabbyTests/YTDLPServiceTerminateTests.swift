//
//  YTDLPServiceTerminateTests.swift
//  GrabbyTests
//
//  R8 guardian: `terminateAll()` must stop in-flight metadata/playlist probes, not just downloads.
//  A fake yt-dlp that hangs stands in for a slow probe; tearing the service down kills it well before
//  the 30s metadata timeout would. Sabotage: stop registering probes (so terminateAll skips them) →
//  the probe waits out the full timeout and the elapsed assertion fails.
//

import Foundation
import Testing
@testable import Grabby

@MainActor
struct YTDLPServiceTerminateTests {

    @Test func terminateAllStopsInFlightMetadataProbe() async throws {
        // A fake "yt-dlp" that just hangs, so the probe stays in flight until it is terminated.
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-probe-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeYTDLP = dir.appendingPathComponent("yt-dlp")
        let launched = dir.appendingPathComponent("launched")
        try Data("#!/bin/sh\nsleep 30 & : > '\(launched.path)'; wait\n".utf8).write(to: fakeYTDLP)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYTDLP.path)

        let locator = BinaryLocator(bundleBinDirectory: nil, overrideDirectory: dir, devBinDirectory: nil)
        let service = YTDLPService(locator: locator)

        // The probe blocks on `sleep`; time how long until it returns once we tear the service down.
        let probe = Task { _ = try? await service.fetchMetadata(url: "https://example.com/v") }
        // Wait for the child itself, and for its own child: on a busy Mac that can take longer than any fixed
        // pause, and one being launched at the very moment of the teardown can escape it.
        for _ in 0..<400 where !FileManager.default.fileExists(atPath: launched.path) {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(FileManager.default.fileExists(atPath: launched.path))
        let start = Date()
        await service.terminateAll()

        await probe.value
        let elapsed = Date().timeIntervalSince(start)
        // R8: killed at teardown (~instant); without it, the probe waits out the 30s metadata timeout.
        #expect(elapsed < 5)
    }

    /// V8: a download whose yt-dlp IGNORES SIGINT is force-terminated after the escalation grace, so the
    /// concurrency slot is freed. Without the escalation the stream would run until `sleep 30` exits.
    @Test func cancelEscalatesToTerminateWhenSigintIgnored() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-cancel-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fakeYTDLP = dir.appendingPathComponent("yt-dlp")
        try Data("#!/bin/sh\ntrap '' INT\nsleep 30\n".utf8).write(to: fakeYTDLP)   // ignores SIGINT
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeYTDLP.path)

        let locator = BinaryLocator(bundleBinDirectory: nil, overrideDirectory: dir, devBinDirectory: nil)
        let service = YTDLPService(locator: locator)
        let jobID = UUID()
        let stream = await service.download(DownloadRequest(url: "https://example.com/v", destinationDirectory: dir),
                                            jobID: jobID, skipSponsorBlock: false)
        let start = Date()
        let consumer = Task { () -> TimeInterval in
            do { for try await _ in stream {} } catch { /* cancelled/terminated */ }
            return Date().timeIntervalSince(start)
        }
        try? await Task.sleep(for: .milliseconds(400))            // let the child spawn
        await service.cancel(jobID: jobID, escalateAfter: .milliseconds(300))

        let elapsed = await consumer.value
        #expect(elapsed < 5)   // V8: SIGTERM escalation freed it; without it, ~30s
    }
}
