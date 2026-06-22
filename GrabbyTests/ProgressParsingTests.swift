//
//  ProgressParsingTests.swift
//  GrabbyTests
//
//  Guardian for the --progress-template parser (ADR-0005). Pins the fixed line format; reverting the
//  marker or separator makes these fail. The canonical lines mirror real yt-dlp output captured
//  during development.
//

import Foundation
import Testing
@testable import Grabby

struct ProgressParsingTests {

    @Test func parsesCanonicalDownloadingLine() {
        // [GRABBY]|status|downloaded|total|total_estimate|speed|eta
        let line = "[GRABBY]|downloading|1048576|10485760|NA|1234567.5|8"
        let progress = YTDLPService.parseProgressLine(line)
        #expect(progress?.status == "downloading")
        #expect(progress?.downloadedBytes == 1_048_576)
        #expect(progress?.totalBytes == 10_485_760)
        #expect(progress?.speedBytesPerSecond == 1_234_567.5)
        #expect(progress?.etaSeconds == 8)
        #expect((progress?.fractionCompleted).map { abs($0 - 0.1) < 0.0001 } == true)
    }

    @Test func fallsBackToEstimateWhenTotalIsNA() {
        let line = "[GRABBY]|downloading|512|NA|2048|NA|NA"
        let progress = YTDLPService.parseProgressLine(line)
        #expect(progress?.totalBytes == 2048)            // total_bytes_estimate used
        #expect(progress?.speedBytesPerSecond == nil)
        #expect(progress?.etaSeconds == nil)
    }

    @Test func finishedStatusIsDetected() {
        let progress = YTDLPService.parseProgressLine("[GRABBY]|finished|100|100|NA|0|NA")
        #expect(progress?.isFinished == true)
    }

    @Test func ignoresLinesThatAreNotOurs() {
        #expect(YTDLPService.parseProgressLine("[download]  10.0% of 5.00MiB at 1.00MiB/s") == nil)
        #expect(YTDLPService.parseProgressLine("[GRABBYFILE]/tmp/Video [id].mp4") == nil)
        #expect(YTDLPService.parseProgressLine("") == nil)
    }

    @Test func rejectsWrongFieldCount() {
        // Sabotage: changing the separator or dropping a field changes the count and is rejected.
        #expect(YTDLPService.parseProgressLine("[GRABBY]|downloading|1|2|3") == nil)
    }
}
