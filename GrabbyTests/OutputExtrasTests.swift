//
//  OutputExtrasTests.swift
//  GrabbyTests
//
//  Round 1: rich-output flags (embed thumbnail / metadata / chapters, subtitles).
//

import Foundation
import Testing
@testable import Grabby

struct OutputExtrasTests {

    private static let tmp = URL(fileURLWithPath: "/tmp/grabby-tests")

    private func args(_ request: DownloadRequest) -> [String] {
        YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)
    }

    @Test func defaultsEmbedMetadataThumbnailAndChapters() {
        let request = DownloadRequest(url: "u", destinationDirectory: Self.tmp)   // defaults on
        let a = args(request)
        #expect(a.contains("--embed-metadata"))
        #expect(a.contains("--embed-chapters"))
        #expect(a.contains("--embed-thumbnail"))
    }

    @Test func embedThumbnailConvertsToJpgForReliableCoverArt() {
        // YouTube's WebP thumbnails often won't embed/render as cover art — convert to JPEG first.
        let a = args(DownloadRequest(url: "u", destinationDirectory: Self.tmp, embedThumbnail: true))
        #expect(a.contains("--convert-thumbnails"))
        if let i = a.firstIndex(of: "--convert-thumbnails") { #expect(a[a.index(after: i)] == "jpg") }
        // No thumbnail embedding → no conversion either.
        #expect(!args(DownloadRequest(url: "u", destinationDirectory: Self.tmp, embedThumbnail: false))
            .contains("--convert-thumbnails"))
    }

    @Test func wavNeverAsksForCoverArt() {
        // WAV can't hold cover art and yt-dlp fails the whole job over it, after downloading.
        for format in AudioFormat.allCases {
            let a = args(DownloadRequest(url: "u", kind: .audio, audioFormat: format,
                                         destinationDirectory: Self.tmp, embedThumbnail: true))
            #expect(a.contains("--embed-thumbnail") == (format != .wav))
            #expect(a.contains("--convert-thumbnails") == (format != .wav))
        }
    }

    @Test func togglesOffOmitTheFlags() {
        let request = DownloadRequest(url: "u", destinationDirectory: Self.tmp,
                                      embedThumbnail: false, embedMetadata: false)
        let a = args(request)
        #expect(!a.contains("--embed-metadata"))
        #expect(!a.contains("--embed-chapters"))
        #expect(!a.contains("--embed-thumbnail"))
    }

    @Test func subtitlesForVideoAddSubFlagsWithLanguage() {
        let request = DownloadRequest(url: "u", kind: .video, destinationDirectory: Self.tmp,
                                      downloadSubtitles: true, subtitleLanguage: "es")
        let a = args(request)
        #expect(a.contains("--write-subs"))
        #expect(a.contains("--embed-subs"))
        #expect(a.contains("--sub-langs"))
        // The language travels as its own argv element right after --sub-langs.
        if let i = a.firstIndex(of: "--sub-langs") { #expect(a[a.index(after: i)] == "es") }
    }

    @Test func audioNeverAddsSubtitleFlags() {
        let request = DownloadRequest(url: "u", kind: .audio, destinationDirectory: Self.tmp,
                                      downloadSubtitles: true, subtitleLanguage: "es")
        let a = args(request)
        #expect(!a.contains("--write-subs"))
        #expect(!a.contains("--embed-subs"))
    }
}
