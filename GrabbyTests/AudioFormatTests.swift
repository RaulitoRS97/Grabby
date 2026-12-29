//
//  AudioFormatTests.swift
//  GrabbyTests
//
//  Round 6: audio container/codec choice. Lossy formats carry a bitrate; lossless (FLAC/WAV) don't.
//

import Foundation
import Testing
@testable import Grabby

struct AudioFormatTests {

    private static let tmp = URL(fileURLWithPath: "/tmp/grabby-tests")

    private func postProcessing(_ format: AudioFormat, bitrate: Int = 192) -> [String] {
        DownloadRequest(url: "u", kind: .audio, audioBitrateKbps: bitrate,
                        audioFormat: format, destinationDirectory: Self.tmp).postProcessingArguments
    }

    @Test func mp3ReencodeCarriesFormatAndBitrate() {
        // MP3 is the only format re-encoded to a lossy target → it carries the chosen bitrate (ADR-0014).
        let pp = postProcessing(.mp3, bitrate: 256)
        #expect(pp.contains("-x"))
        #expect(pp.contains("--audio-format"))
        #expect(pp.contains("mp3"))
        #expect(pp.contains("--audio-quality"))
        #expect(pp.contains("256K"))
        #expect(AudioFormat.mp3.appliesBitrate)
    }

    @Test func nativeCopyFormatsExtractWithoutBitrate() {
        // Opus/M4A copy YouTube's native stream: still extracted (-x --audio-format), but the bitrate
        // doesn't apply on a stream copy, so no --audio-quality is emitted (ADR-0014).
        for format in [AudioFormat.opus, .m4a] {
            let pp = postProcessing(format, bitrate: 256)
            #expect(pp.contains("-x"))
            #expect(pp.contains("--audio-format"))
            #expect(pp.contains(format.rawValue))
            #expect(!pp.contains("--audio-quality"))
            #expect(!format.appliesBitrate)
        }
    }

    @Test func losslessFormatsOmitBitrate() {
        for format in [AudioFormat.flac, .wav] {
            let pp = postProcessing(format)
            #expect(pp.contains("--audio-format"))
            #expect(pp.contains(format.rawValue))
            #expect(!pp.contains("--audio-quality"))   // lossless ignores bitrate
            #expect(format.isLossless)
        }
    }

    @Test func everyFormatIsOffered() {
        #expect(AudioFormat.allCases.map(\.rawValue) == ["mp3", "m4a", "opus", "flac", "wav"])
    }

    @Test func videoContainerMergesToChosenFormat() {
        let mp4 = DownloadRequest(url: "u", kind: .video, videoContainer: .mp4,
                                  destinationDirectory: Self.tmp).postProcessingArguments
        #expect(mp4.contains("--merge-output-format"))
        #expect(mp4.contains("mp4"))
        let mkv = DownloadRequest(url: "u", kind: .video, videoContainer: .mkv,
                                  destinationDirectory: Self.tmp).postProcessingArguments
        #expect(mkv.contains("mkv"))
        // A single muxed stream is never merged, so MKV also needs an explicit remux; MP4 must not.
        #expect(mkv.contains("--remux-video"))
        #expect(!mp4.contains("--remux-video"))
    }
}
