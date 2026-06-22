//
//  BatchTests.swift
//  GrabbyTests
//
//  Round 7: batch URL extraction and the clipboard-suggestion / batch state on Composer.
//

import Foundation
import Testing
@testable import Grabby

struct BatchTests {

    @Test func extractsMultipleURLsDeduped() {
        let text = """
        https://youtu.be/dQw4w9WgXcQ
        watch: https://www.youtube.com/watch?v=e-j2QHsc8P8 and https://youtu.be/dQw4w9WgXcQ again
        not youtube: https://example.com/x
        """
        let urls = YouTubeURL.extractURLs(from: text)
        #expect(urls.count == 2)   // the duplicate dQw collapses after normalization
        #expect(urls.contains("https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        #expect(urls.contains("https://www.youtube.com/watch?v=e-j2QHsc8P8"))
        #expect(!urls.contains { $0.contains("example.com") })
    }

    @Test func extractURLsHandlesNoneAndOne() {
        #expect(YouTubeURL.extractURLs(from: "just some words").isEmpty)
        #expect(YouTubeURL.extractURLs(from: "https://youtu.be/dQw4w9WgXcQ").count == 1)
    }

    // MARK: coderreview #10 — links pasted from prose/markdown keep no wrapping punctuation

    @Test func extractURLsStripsSurroundingPunctuation() {
        let text = "Mira https://youtu.be/dQw4w9WgXcQ, y también (https://youtu.be/e-j2QHsc8P8) " +
                   "y <https://www.youtube.com/watch?v=aaaaaaaaaaa>."
        let urls = YouTubeURL.extractURLs(from: text)
        // All three are canonicalized to watch?v= form — none carries a trailing comma / bracket, and the
        // angle-bracket-wrapped one is no longer silently dropped. Sabotage: remove the trim → fails.
        #expect(urls.contains("https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
        #expect(urls.contains("https://www.youtube.com/watch?v=e-j2QHsc8P8"))
        #expect(urls.contains("https://www.youtube.com/watch?v=aaaaaaaaaaa"))
        #expect(urls.allSatisfy { $0.hasPrefix("https://www.youtube.com/watch?v=") })
    }

    @MainActor
    @Test func composerDetectsBatch() {
        let composer = Composer()
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ https://youtu.be/e-j2QHsc8P8"
        #expect(composer.isBatch)
        #expect(composer.batchURLs.count == 2)
        #expect(!composer.canAnalyze)   // batch disables single-video analyze
    }

    @MainActor
    @Test func clipboardSuggestionLifecycle() {
        let composer = Composer()
        composer.suggestFromClipboard("https://youtu.be/dQw4w9WgXcQ")
        #expect(composer.clipboardSuggestion != nil)

        composer.dismissClipboardSuggestion()
        #expect(composer.clipboardSuggestion == nil)

        // The same link is not re-suggested after dismissal…
        composer.suggestFromClipboard("https://youtu.be/dQw4w9WgXcQ")
        #expect(composer.clipboardSuggestion == nil)

        // …and non-YouTube clipboard content is ignored.
        composer.suggestFromClipboard("https://example.com")
        #expect(composer.clipboardSuggestion == nil)
    }

    @MainActor
    @Test func clipboardSuggestionSkippedWhenFieldHasText() {
        let composer = Composer()
        composer.urlText = "already typing"
        composer.suggestFromClipboard("https://youtu.be/dQw4w9WgXcQ")
        #expect(composer.clipboardSuggestion == nil)
    }
}
