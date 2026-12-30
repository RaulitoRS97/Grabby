//
//  ErrorMessagesTests.swift
//  GrabbyTests
//
//  Round 4: yt-dlp stderr → human message mapping. Pins a few representative patterns + the
//  last-line fallback, so the table keeps turning raw errors into something a person can act on.
//

import Foundation
import Testing
@testable import Grabby

struct ErrorMessagesTests {

    @Test func mapsKnownPatternsCaseInsensitively() {
        // The needles matched on stderr stay English (yt-dlp's wording); the human message is localized.
        // Comparing against String(localized:) keeps the assertion locale-agnostic (both sides resolve
        // through the same active locale) while still pinning that each stderr maps to the right message.
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: Private video. Sign in if you've been granted access")
            == String(localized: "This is a private video and can't be downloaded."))
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: Sign in to confirm your age")
            == String(localized: "This video is age-restricted and can't be downloaded without signing in."))
        #expect(ErrorMessages.humanMessage(forStderr: "HTTP Error 429: Too Many Requests")
            == String(localized: "YouTube is rate-limiting downloads. Wait a few minutes and try again."))
        #expect(ErrorMessages.humanMessage(forStderr: "No supported JavaScript runtime could be found")
            == String(localized: "Grabby's JavaScript runtime (Deno) is missing, so YouTube can't be decoded. Reinstall the app."))
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: requested format is not available")
            == String(localized: "That quality/format isn't available for this video. Try another quality or enable 4K (AV1/VP9)."))
        // DRM (Netflix/Prime/Disney+…): the raw yt-dlp wording is confusing ("Please DO NOT open an issue…"),
        // so a clean localized message replaces it instead of falling through to the raw-stderr fallback.
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: [primevideo] This video is DRM protected. Please DO NOT open an issue, unless you have evidence that the video is not DRM protected")
            == String(localized: "This video is DRM-protected (Netflix, Prime Video, Disney+…) and can't be downloaded."))
    }

    /// What an analysis without a connection and a private list really say.
    @Test func offlineAndPrivateListsAreNotShownRaw() {
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: [youtube] x: Unable to download API page: HTTPSConnection(host='www.youtube.com', port=443): Failed to resolve 'www.youtube.com'")
            == String(localized: "Couldn't connect to YouTube. Check your internet connection."))
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: [youtube:tab] WL: YouTube said: The playlist does not exist.")
            == String(localized: "That playlist is private or doesn't exist."))
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: [youtube:tab] PL0: Failed to resolve url (does the playlist exist?)")
            != String(localized: "Couldn't connect to YouTube. Check your internet connection."))
    }

    @Test func fallsBackToLastStderrLineStrippingErrorPrefix() {
        let stderr = """
        [debug] some noise
        ERROR: Something weird happened that we don't have a pattern for
        """
        let message = ErrorMessages.humanMessage(forStderr: stderr)
        #expect(message == "Something weird happened that we don't have a pattern for")
    }

    @Test func returnsNilForEmptyStderr() {
        #expect(ErrorMessages.humanMessage(forStderr: "") == nil)
        #expect(ErrorMessages.humanMessage(forStderr: "   \n  \n") == nil)
    }

    /// YouTube puts "Video unavailable" in the same sentence, which used to win and make the rest of a
    /// long playlist look deleted (ADR-0024).
    @Test func sessionRateLimitIsNotAnUnavailableVideo() {
        let stderr = "ERROR: [youtube] x: Video unavailable. This content isn't available, try again later. "
            + "The current session has been rate-limited by YouTube for up to an hour."
        #expect(ErrorMessages.humanMessage(forStderr: stderr) == ErrorMessages.rateLimited)
        #expect(YTDLPService.mapDownloadError(.terminated(code: 1, stderr: stderr)) == .rateLimited)
        #expect(YTDLPService.mapMetadataError(.terminated(code: 1, stderr: stderr)) == .rateLimited)
    }

    @Test func mapsGeoAndUpcomingPatterns() {
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: The uploader has not made this video available in your country")
            == String(localized: "This video is geo-restricted and isn't available in your region."))
        #expect(ErrorMessages.humanMessage(forStderr: "ERROR: This live event will begin in 3 hours")
            == String(localized: "This is an upcoming live stream: it can't be downloaded yet."))
    }
}
