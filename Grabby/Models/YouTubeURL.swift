//
//  YouTubeURL.swift
//  Grabby
//
//  Normalizes pasted YouTube URLs to a canonical single-video watch URL: handles youtu.be, Shorts,
//  embed/live, music/m subdomains, and strips playlist/tracking params (list=, si=, t=, …) so a
//  download is unambiguous. Pure + testable.
//

import Foundation

nonisolated enum YouTubeURL {

    /// Extract the 11-character video id from common YouTube URL forms, or nil if none.
    static func videoID(from raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        var components = URLComponents(string: trimmed)
        if components?.host == nil { components = URLComponents(string: "https://" + trimmed) }
        guard let components else { return nil }

        let host = (components.host ?? "").lowercased()
        let isYouTube = host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
        guard isYouTube else { return nil }

        // Keep original case for path components — video ids are case-sensitive — but match the
        // routing keywords case-insensitively. A single trailing slash (`/watch/`) is ignored for
        // routing so it doesn't fall through to "unknown".
        let pathParts = components.path.split(separator: "/").map(String.init)
        let lowerPath = components.path.lowercased()
        let routePath = (lowerPath.count > 1 && lowerPath.hasSuffix("/")) ? String(lowerPath.dropLast()) : lowerPath

        // youtu.be/<id>
        if host == "youtu.be" { return pathParts.first.flatMap(validID) }

        // youtube.com/watch?v=<id>  (also /watch/?v=<id>)
        if routePath == "/watch",
           let v = components.queryItems?.first(where: { $0.name.lowercased() == "v" })?.value {
            return validID(v)
        }

        // youtube.com/{shorts,embed,live,v}/<id>
        if pathParts.count >= 2, ["shorts", "embed", "live", "v"].contains(pathParts[0].lowercased()) {
            return validID(pathParts[1])
        }

        return nil
    }

    /// A canonical watch URL when a video id is recognized; otherwise the trimmed input unchanged
    /// (so non-video URLs are still passed through to yt-dlp).
    static func normalized(_ raw: String) -> String {
        if let id = videoID(from: raw) { return "https://www.youtube.com/watch?v=\(id)" }
        return raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Cheap heuristic for "this looks like a YouTube link" (used to auto-analyze on paste, the
    /// clipboard chip, and the batch filter). Host-aware: a naive substring check would accept
    /// look-alike hosts like `youtube.com.evil.com` or `evil.com/?ref=youtube.com` (L7).
    static func isLikelyYouTubeURL(_ raw: String) -> Bool {
        isYouTubeHost(components(of: raw))
    }

    /// True when the URL's host is a recognized YouTube host (youtu.be / youtube.com / *.youtube.com).
    private static func isYouTubeHost(_ components: URLComponents?) -> Bool {
        let host = (components?.host ?? "").lowercased()
        return host == "youtu.be" || host == "youtube.com" || host.hasSuffix(".youtube.com")
    }

    /// Extract all distinct YouTube URLs from a blob of text (whitespace/newline separated), each
    /// normalized. Used for batch paste of multiple links.
    static func extractURLs(from text: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        // Strip punctuation that commonly wraps a link pasted from prose/markdown/chat (brackets, quotes,
        // a trailing comma/period…), so "…<https://youtu.be/x>, more" still yields a clean URL and a
        // trailing-comma token isn't handed to yt-dlp verbatim with broken parsing (coderreview #10).
        let wrappers = CharacterSet(charactersIn: "<>()[]{}\"'`«»,.;:!?…")
        for raw in text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).map(String.init) {
            let token = raw.trimmingCharacters(in: wrappers)
            guard isLikelyYouTubeURL(token) else { continue }
            let url = normalized(token)
            if seen.insert(url).inserted { result.append(url) }
        }
        return result
    }

    /// The `list=` playlist id, if present — only for recognized YouTube hosts, so a non-YouTube URL
    /// carrying a `?list=` param isn't mis-routed into playlist enumeration (L6).
    static func playlistID(from raw: String) -> String? {
        let comps = components(of: raw)
        guard isYouTubeHost(comps) else { return nil }
        return comps?.queryItems?.first { $0.name.lowercased() == "list" }?.value
    }

    /// True when the URL points at a channel (/@handle, /channel/, /c/, /user/), optionally with a
    /// /videos /streams /shorts tab.
    static func isChannel(from raw: String) -> Bool {
        guard let components = components(of: raw) else { return false }
        let host = (components.host ?? "").lowercased()
        guard host == "youtube.com" || host.hasSuffix(".youtube.com") else { return false }
        let path = components.path.lowercased()
        return path.hasPrefix("/@") || path.hasPrefix("/channel/")
            || path.hasPrefix("/c/") || path.hasPrefix("/user/")
    }

    /// True when the URL should be treated as a playlist/channel to enumerate (rather than a single
    /// video). A bare `watch?v=…&list=…` is a single video that merely belongs to a playlist, so it
    /// is NOT included here unless it has no video id.
    static func isPlaylistOrChannel(from raw: String) -> Bool {
        if videoID(from: raw) != nil { return false }
        return playlistID(from: raw) != nil || isChannel(from: raw)
    }

    /// For a bare channel root (/@handle, /channel/…) append `/videos` so `--flat-playlist` returns
    /// a flat list of videos instead of the channel's tabs. Non-channel/already-tabbed URLs are
    /// returned unchanged.
    static func channelVideosURL(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var (components, root) = channelRootParts(of: trimmed) else { return trimmed }
        let segments = components.path.split(separator: "/").map(String.init)
        // Only /videos, /streams, /shorts list videos directly — leave those unchanged. A bare root or
        // a NON-video tab (/playlists, /featured, /community, /live, …) is redirected to /videos so
        // --flat-playlist returns actual videos, not sub-playlists/posts that get filtered to zero (N8).
        // Rebuilding via components.path (not raw string) preserves a tracking query like `?si=…`.
        let videoTabs = ["videos", "streams", "shorts"]
        if segments.count > root.count, videoTabs.contains(segments[root.count].lowercased()) {
            return trimmed
        }
        components.path = "/" + root.joined(separator: "/") + "/videos"
        return components.string ?? trimmed
    }

    /// The bare channel root (no tab) for a channel URL — the `/videos` fallback when a channel has no
    /// `/videos` tab (some channels lack it; yt-dlp then enumerates the channel's videos from the root).
    /// Non-channel URLs are returned unchanged.
    static func channelRootURL(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var (components, root) = channelRootParts(of: trimmed) else { return trimmed }
        components.path = "/" + root.joined(separator: "/")
        return components.string ?? trimmed
    }

    /// (components, root-segments) for a channel URL — the identifier path stripped of any tab. The
    /// identifier is "@handle" (1 segment) or "channel|c|user/<name>" (2 segments). nil if not a channel.
    private static func channelRootParts(of raw: String) -> (components: URLComponents, root: [String])? {
        guard isChannel(from: raw), let components = components(of: raw) else { return nil }
        let segments = components.path.split(separator: "/").map(String.init)
        guard let first = segments.first else { return nil }
        if first.hasPrefix("@") { return (components, [first]) }
        if ["channel", "c", "user"].contains(first.lowercased()), segments.count >= 2 {
            return (components, [first, segments[1]])
        }
        return nil
    }

    private static func components(of raw: String) -> URLComponents? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents(string: trimmed)
        if components?.host == nil { components = URLComponents(string: "https://" + trimmed) }
        return components
    }

    /// Validate an id: exactly 11 chars of letters, digits, `_`, `-`. Over-length/garbage tokens are
    /// rejected (not truncated) so they fall through to yt-dlp verbatim via `normalized`.
    private static func validID(_ candidate: String) -> String? {
        // "videoseries" is YouTube's playlist-embed sentinel (…/embed/videoseries?list=…), not a video
        // id, even though it is 11 ASCII letters — reject it so the URL routes to playlist handling (T5).
        if candidate == "videoseries" { return nil }
        // YouTube ids are ASCII [A-Za-z0-9_-] exactly. `isLetter`/`isNumber` are Unicode-wide, so a
        // token like "héllo123456" (11 graphemes) would falsely pass — require ASCII too (N13).
        let valid = candidate.count == 11 && candidate.allSatisfy {
            $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-")
        }
        return valid ? candidate : nil
    }
}
