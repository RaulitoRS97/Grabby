//
//  YouTubeURLTests.swift
//  GrabbyTests
//
//  Round 3: URL normalization — every common YouTube link shape resolves to the same canonical
//  single-video watch URL, and playlist/tracking params are dropped.
//

import Foundation
import Testing
@testable import Grabby

struct YouTubeURLTests {

    private let id = "dQw4w9WgXcQ"

    @Test func extractsIDFromAllCommonForms() {
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/watch?v=\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://youtu.be/\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://youtube.com/shorts/\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/embed/\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/live/\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://music.youtube.com/watch?v=\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://m.youtube.com/watch?v=\(id)") == id)
        // No scheme.
        #expect(YouTubeURL.videoID(from: "youtube.com/watch?v=\(id)") == id)
    }

    @Test func ignoresPlaylistAndTrackingParams() {
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/watch?v=\(id)&list=PLabc&index=2&t=30") == id)
        #expect(YouTubeURL.videoID(from: "https://youtu.be/\(id)?si=AbCdEf&t=10") == id)
    }

    @Test func normalizesToCanonicalWatchURL() {
        let canonical = "https://www.youtube.com/watch?v=\(id)"
        #expect(YouTubeURL.normalized("https://youtu.be/\(id)?si=x") == canonical)
        #expect(YouTubeURL.normalized("https://www.youtube.com/watch?v=\(id)&list=PLabc") == canonical)
        #expect(YouTubeURL.normalized("  https://youtube.com/shorts/\(id)  ") == canonical)
    }

    @Test func handlesIdsWithHyphensAndUnderscores() {
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/watch?v=e-j2QHsc8P8") == "e-j2QHsc8P8")
        #expect(YouTubeURL.videoID(from: "https://youtu.be/a_b-c_d-e_f") == "a_b-c_d-e_f")
    }

    @Test func rejectsNonYouTubeAndIncompleteURLs() {
        #expect(YouTubeURL.videoID(from: "https://example.com/watch?v=\(id)") == nil)
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/playlist?list=PLabc") == nil)
        #expect(YouTubeURL.videoID(from: "not a url") == nil)
        // Non-YouTube input passes through normalization unchanged.
        #expect(YouTubeURL.normalized("https://vimeo.com/12345") == "https://vimeo.com/12345")
    }

    @Test func likelyYouTubeHeuristic() {
        #expect(YouTubeURL.isLikelyYouTubeURL("https://youtu.be/\(id)"))
        #expect(YouTubeURL.isLikelyYouTubeURL("youtube.com/watch?v=\(id)"))
        #expect(!YouTubeURL.isLikelyYouTubeURL("https://example.com"))
    }

    @Test func likelyYouTubeRejectsLookalikeHosts() {
        // L7: a substring check would accept these; the host parse must not.
        #expect(!YouTubeURL.isLikelyYouTubeURL("https://youtube.com.evil.com/watch?v=\(id)"))
        #expect(!YouTubeURL.isLikelyYouTubeURL("https://evil.com/?ref=youtube.com"))
        // A real subdomain (music.youtube.com) is still accepted.
        #expect(YouTubeURL.isLikelyYouTubeURL("https://music.youtube.com/watch?v=\(id)"))
    }

    @Test func caseInsensitiveRoutingPreservesIDCase() {
        // Uppercase path/query keys still normalize, and the case-sensitive id is preserved.
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/WATCH?V=\(id)&list=PLabc") == id)
        #expect(YouTubeURL.normalized("https://www.youtube.com/WATCH?V=\(id)&list=PLabc")
                == "https://www.youtube.com/watch?v=\(id)")
    }

    @Test func handlesWatchWithTrailingSlash() {
        // `/watch/?v=…` (a trailing slash on the watch path) must still resolve, not fall through.
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/watch/?v=\(id)") == id)
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/watch/?v=\(id)&list=PLabc") == id)
        #expect(YouTubeURL.normalized("https://www.youtube.com/watch/?v=\(id)")
                == "https://www.youtube.com/watch?v=\(id)")
    }

    @Test func rejectsOverLengthTokens() {
        // 11-char ids only — garbage with extra chars is rejected (passed through verbatim instead).
        #expect(YouTubeURL.videoID(from: "https://youtu.be/\(id)EXTRA") == nil)
        #expect(YouTubeURL.videoID(from: "https://www.youtube.com/watch?v=\(id)junk") == nil)
    }

    @Test func embedVideoseriesRoutesToPlaylist() {
        // T5: …/embed/videoseries?list=… is a playlist embed, not a video.
        let u = "https://www.youtube.com/embed/videoseries?list=PLabc123"
        #expect(YouTubeURL.videoID(from: u) == nil)
        #expect(YouTubeURL.isPlaylistOrChannel(from: u))
    }

    @Test func rejectsNonAsciiLookalikeIDs() {
        // N13: 11 Unicode letters/digits that aren't YouTube's ASCII alphabet must NOT pass as an id.
        #expect(YouTubeURL.videoID(from: "https://youtu.be/héllo123456") == nil)   // 'é' is a letter
        #expect(YouTubeURL.videoID(from: "https://youtu.be/аaaaaaaaaaa") == nil)   // Cyrillic 'а'
        // A genuine ASCII id with hyphen/underscore still works.
        #expect(YouTubeURL.videoID(from: "https://youtu.be/a_b-c_d-e_f") == "a_b-c_d-e_f")
    }
}
