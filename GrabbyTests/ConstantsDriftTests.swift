//
//  ConstantsDriftTests.swift
//  GrabbyTests
//
//  Pins every value in docs/invariantes.md (Tabla 2) to its constant. This is the *violation*
//  detector for drift: if a calibrated value changes in code without the table being updated (or
//  vice-versa), this test fails and forces a deliberate decision. The complementary *line drift*
//  (a correct value whose cited file:line moved) is handled by re-syncing refs each phase.
//
//  See docs/documentacion.md § "Detección de drift".
//

import Foundation
import Testing
@testable import Grabby

struct ConstantsDriftTests {

    @Test func tabla2ValuesMatchTheTable() {
        #expect(Constants.maxConcurrentDownloads == 6)
        #expect(Constants.defaultConcurrentDownloads == 1)
        #expect(Constants.outputFilenameMaxTitleBytes == 200)
        #expect(Constants.metadataFetchTimeoutSeconds == 30)
        #expect(Constants.updateCheckIntervalDays == 7)
        #expect(Constants.audioBitratesKbps == [128, 192, 320])
        #expect(Constants.defaultAudioBitrateKbps == 192)
        #expect(Constants.videoHeights == [480, 720, 1080, 1440, 2160])
        #expect(Constants.concurrentFragments == 4)
        #expect(Constants.fragmentRetries == 50)
        #expect(Constants.maxPlaylistItems == 1000)
        #expect(Constants.maxCapturedStderrBytes == 64 * 1024)
        #expect(Constants.teardownGraceMilliseconds == 150)
        #expect(Constants.cancelEscalationSeconds == 5)
        #expect(Constants.fileWatcherLatencySeconds == 0.5)
        #expect(Constants.maxAutomaticRetries == 3)
        #expect(Constants.automaticRetryBackoffSeconds == 3)
        #expect(Constants.botCheckMemorySeconds == 1800)
        #expect(Constants.networkFailuresBeforeHold == 3)
        #expect(Constants.recordingStallSeconds == 60)
        #expect(Constants.fullDiskBytes == 100_000_000)
    }

    /// Cross-checks that values referenced elsewhere stay consistent with the constants.
    @Test func derivedValuesStayConsistent() {
        // The quality picker mirrors videoHeights.
        #expect(VideoQuality.allCases.map(\.rawValue) == Constants.videoHeights)
        // The default bitrate is one of the offered options.
        #expect(Constants.audioBitratesKbps.contains(Constants.defaultAudioBitrateKbps))
        // The default concurrency never exceeds the hard cap.
        #expect(Constants.defaultConcurrentDownloads <= Constants.maxConcurrentDownloads)
    }
}
