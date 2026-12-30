//
//  MetadataEstimationTests.swift
//  GrabbyTests
//
//  Round 2: VideoMetadata decoding + the "smart quality" helpers (available heights, best-format
//  selection with H.264 preference + fallback, and size estimates).
//

import Foundation
import Testing
@testable import Grabby

struct MetadataEstimationTests {

    private static let json = """
    {
      "id": "abc",
      "title": "Test Video",
      "duration": 100,
      "thumbnail": "https://x/t.jpg",
      "uploader": "Chan",
      "channel": "Chan",
      "view_count": 1000,
      "upload_date": "20240101",
      "webpage_url": "https://youtu.be/abc",
      "formats": [
        {"format_id":"18","ext":"mp4","vcodec":"avc1.4d401e","acodec":"mp4a.40.2","height":360,"width":640,"tbr":600,"filesize":7500000},
        {"format_id":"137","ext":"mp4","vcodec":"avc1.640028","acodec":"none","height":1080,"width":1920,"tbr":4000,"filesize":50000000},
        {"format_id":"248","ext":"webm","vcodec":"vp9","acodec":"none","height":1080,"width":1920,"tbr":3000,"filesize":40000000},
        {"format_id":"271","ext":"webm","vcodec":"vp9","acodec":"none","height":1440,"width":2560,"tbr":9000,"filesize":110000000},
        {"format_id":"140","ext":"m4a","vcodec":"none","acodec":"mp4a.40.2","abr":128,"tbr":128,"filesize":1600000}
      ]
    }
    """

    private func decoded() throws -> VideoMetadata {
        try YTDLPService.decodeMetadata(from: Self.json)
    }

    @Test func decodesTopLevelFields() throws {
        let m = try decoded()
        #expect(m.id == "abc")
        #expect(m.title == "Test Video")
        #expect(m.duration == 100)
        #expect(m.channel == "Chan")
        #expect(m.viewCount == 1000)
        #expect(m.formats.count == 5)
    }

    @Test func availableResolutionsAndMax() throws {
        let m = try decoded()
        #expect(m.availableResolutions == [1440, 1080, 360])
        #expect(m.maxAvailableResolution == 1440)
    }

    @Test func bestVideoPrefersH264WhenAvailable() throws {
        let m = try decoded()
        // At 1080 with H.264 preference -> the avc1 1080 format (137), not the vp9 (248).
        #expect(m.bestVideoFormat(maxHeight: 1080, preferH264: true)?.formatID == "137")
        // Without preference, still 137 here (higher bitrate than the vp9 at the same height).
        #expect(m.bestVideoFormat(maxHeight: 1080, preferH264: false)?.formatID == "137")
    }

    @Test func bestVideoFallsBackBelowWhenNoH264AtHeight() throws {
        let m = try decoded()
        // 1440 only exists as vp9; preferring H.264 falls back to the best avc1 (1080/137).
        #expect(m.bestVideoFormat(maxHeight: 1440, preferH264: true)?.formatID == "137")
        // Allowing AV1/VP9 takes the real 1440 (271).
        #expect(m.bestVideoFormat(maxHeight: 1440, preferH264: false)?.formatID == "271")
    }

    @Test func sizeEstimates() throws {
        let m = try decoded()
        // best video (137=50MB) + best audio (140=1.6MB).
        #expect(m.estimatedVideoBytes(maxHeight: 1080, preferH264: true) == 51_600_000)
        // MP3 @192k for 100s = 192000*100/8 = 2.4MB.
        #expect(m.estimatedAudioBytes(bitrateKbps: 192) == 2_400_000)
        #expect(m.bestAudioFormat?.formatID == "140")
    }

    @Test func muxedFormatIsNotDoubleCounted() throws {
        let m = try decoded()
        // At 360 the best is the muxed itag 18 (already carries audio) — no separate audio is added.
        #expect(m.estimatedVideoBytes(maxHeight: 360, preferH264: true) == 7_500_000)
    }

    /// "1080p" is a name. As a localized number it reads "1,080p" in most regions. (Spain writes four digits without
    /// a separator, so there this can't fail: run it with `-testRegion US`.)
    @Test func aQualityIsWrittenWithoutSeparators() {
        #expect(VideoQuality.allCases.map(\.displayName) == ["480p", "720p", "1080p", "1440p", "2160p"])
    }

    // MARK: ADR-0004 — "1080p" is the shorter side, so vertical and widescreen videos keep their quality

    private func metadata(sizes: [(width: Int, height: Int)]) throws -> VideoMetadata {
        let formats = sizes.map {
            #"{"format_id":"\#($0.width)x\#($0.height)","vcodec":"avc1","acodec":"mp4a","width":\#($0.width),"height":\#($0.height),"filesize":\#($0.width)}"#
        }
        return try YTDLPService.decodeMetadata(from: #"{"id":"x","title":"t","formats":[\#(formats.joined(separator: ","))]}"#)
    }

    @Test func verticalVideoIsMeasuredByItsShorterSide() throws {
        let short = try metadata(sizes: [(480, 854), (720, 1280), (1080, 1920)])
        #expect(short.maxAvailableResolution == 1080)
        #expect(short.availableQualities == [.p480, .p720, .p1080])
        #expect(short.estimatedVideoBytes(maxHeight: 1080, preferH264: true) == 1080)
        #expect(short.estimatedVideoBytes(maxHeight: 720, preferH264: true) == 720)
    }

    @Test func widescreenVideoOffersTheStepThatReachesItsBestVersion() throws {
        let trailer = try metadata(sizes: [(854, 354), (1280, 532), (1920, 798)])
        #expect(trailer.availableQualities == [.p480, .p720, .p1080])   // not capped at 720 by 798 < 1080
        #expect(trailer.estimatedVideoBytes(maxHeight: 1080, preferH264: true) == 1920)
    }

    @Test func offeredQualitiesAtTheEdges() throws {
        #expect(try metadata(sizes: [(640, 360)]).availableQualities == [.p480])
        #expect(try metadata(sizes: [(1280, 720)]).availableQualities == [.p480, .p720])
        #expect(try metadata(sizes: [(7680, 4320)]).availableQualities == VideoQuality.allCases)
        #expect(try metadata(sizes: []).availableQualities == VideoQuality.allCases)   // unknown
        // Every version is larger than asked: yt-dlp takes the smallest, and so does the estimate.
        #expect(try metadata(sizes: [(1920, 1080), (2560, 1440)]).estimatedVideoBytes(maxHeight: 480, preferH264: true) == 1920)
    }

    // MARK: M2 — a near-Int.max filesize in both video and audio must NOT trap the sum.

    @Test func sizeEstimateDoesNotOverflowOnHugeFilesizes() throws {
        let huge = Int.max - 100
        let json = """
        {"id":"x","title":"t","duration":100,"formats":[
          {"format_id":"v","vcodec":"avc1","acodec":"none","height":1080,"filesize":\(huge)},
          {"format_id":"a","vcodec":"none","acodec":"mp4a","abr":128,"filesize":\(huge)}
        ]}
        """
        let m = try YTDLPService.decodeMetadata(from: json)
        // video-only avc1 (huge) + best audio (huge) would trap `v + a`; must degrade to nil instead.
        #expect(m.estimatedVideoBytes(maxHeight: 1080, preferH264: true) == nil)
    }

    // MARK: a probe that omits "formats" must degrade to [] (no generic decode error) — coderreview #11

    @Test func missingFormatsKeyDecodesToEmptyNotThrows() throws {
        // Some live/non-resolvable items exit 0 without a top-level "formats" array. It must decode (so
        // the friendly "no downloadable formats" message can surface later), not throw.
        let m = try YTDLPService.decodeMetadata(from: #"{"id":"x","title":"No Formats","webpage_url":"https://youtu.be/x"}"#)
        #expect(m.formats.isEmpty)
        #expect(m.maxAvailableResolution == nil)
        #expect(m.title == "No Formats")
    }
}
