//
//  ErrorMessages.swift
//  Grabby
//
//  Maps yt-dlp's raw stderr to short, human messages. yt-dlp errors are technical and change
//  between versions, so we pattern-match on stable substrings and fall back to the last stderr line.
//  Extended in Phase 5; this is the baseline table.
//

import Foundation

nonisolated enum ErrorMessages {

    /// Shown when YouTube's bot check left no way through. Keep every translation under ~120 characters:
    /// the download row shows two lines, and the advice comes last.
    static let botCheck = String(localized: "YouTube is blocking this network as a bot. Try another one (such as your phone's hotspot) or try again later.")

    /// Whether yt-dlp hit YouTube's "Sign in to confirm you’re not a bot" check. Matched around the
    /// apostrophe, which has been both curly and straight.
    static func isBotCheck(_ stderr: String) -> Bool {
        let lower = stderr.lowercased()
        return lower.contains("sign in to confirm you") && lower.contains("not a bot")
    }

    static let rateLimited = String(localized: "Too many downloads: YouTube has limited them for up to an hour. Try again later.")

    /// Whether YouTube cut the session off ("The current session has been rate-limited by YouTube…").
    static func isRateLimited(_ stderr: String) -> Bool {
        stderr.localizedCaseInsensitiveContains("rate-limited by youtube")
    }

    /// (case-insensitive needle, human message). First match wins, so order from specific to broad.
    private static let table: [(needle: String, message: String)] = [
        ("no supported javascript runtime", String(localized: "Grabby's JavaScript runtime (Deno) is missing, so YouTube can't be decoded. Reinstall the app.")),
        ("sign in to confirm your age",     String(localized: "This video is age-restricted and can't be downloaded without signing in.")),
        ("drm protected",                   String(localized: "This video is DRM-protected (Netflix, Prime Video, Disney+…) and can't be downloaded.")),
        ("private video",                   String(localized: "This is a private video and can't be downloaded.")),
        ("members-only",                    String(localized: "This video is members-only and can't be downloaded.")),
        ("removed by the uploader",         String(localized: "This video was removed by the uploader.")),
        ("this live event will begin",      String(localized: "This is an upcoming live stream: it can't be downloaded yet.")),
        ("premieres in",                    String(localized: "This video premieres later and isn't available yet.")),
        ("available in your country",       String(localized: "This video is geo-restricted and isn't available in your region.")),
        ("requires payment",                String(localized: "This video requires purchase or rental.")),
        ("video unavailable",               String(localized: "This video isn't available.")),
        ("this video is not available",     String(localized: "This video isn't available.")),
        ("no video formats found",          String(localized: "No downloadable formats were found for this video.")),
        ("requested format is not available", String(localized: "That quality/format isn't available for this video. Try another quality or enable 4K (AV1/VP9).")),
        ("unable to extract",               String(localized: "This video couldn't be read: try updating yt-dlp in Settings → yt-dlp.")),
        ("http error 429",                  String(localized: "YouTube is rate-limiting downloads. Wait a few minutes and try again.")),
        ("http error 403",                  String(localized: "YouTube kept blocking this download (403) even after retries. Wait a moment and try again.")),
        ("unable to download webpage",      String(localized: "Couldn't connect to YouTube. Check your internet connection.")),
        ("urlopen error",                   String(localized: "Couldn't connect to YouTube. Check your internet connection.")),
        // With the quote that opens the host: yt-dlp says the same of a playlist that it can't find.
        ("failed to resolve '",             String(localized: "Couldn't connect to YouTube. Check your internet connection.")),
        ("the playlist does not exist",     String(localized: "That playlist is private or doesn't exist.")),
        ("unsupported url",                 String(localized: "That URL isn't supported.")),
        ("is not a valid url",              String(localized: "That doesn't look like a valid URL.")),
        // Anchored to the actual conversion-failure message, not a bare "ffmpeg" substring — yt-dlp
        // mentions ffmpeg in benign WARNING/path contexts, which would otherwise shadow the accurate
        // last-line fallback for unrelated failures (L4).
        ("conversion failed",               String(localized: "Audio/video conversion failed (ffmpeg). The file may have been only partially downloaded.")),
    ]

    /// Returns a human message for the given stderr, or `nil` if nothing matched.
    static func humanMessage(forStderr stderr: String) -> String? {
        if isBotCheck(stderr) { return botCheck }
        if isRateLimited(stderr) { return rateLimited }
        let lower = stderr.lowercased()
        for entry in table where lower.contains(entry.needle) {
            return entry.message
        }
        // Fall back to the last non-empty stderr line (often "ERROR: ...").
        if let lastLine = stderr
            .split(whereSeparator: \.isNewline)
            .map({ $0.trimmingCharacters(in: .whitespaces) })
            .last(where: { !$0.isEmpty }) {
            let cleaned = lastLine.hasPrefix("ERROR: ") ? String(lastLine.dropFirst("ERROR: ".count)) : lastLine
            return cleaned.isEmpty ? nil : cleaned
        }
        return nil
    }
}
