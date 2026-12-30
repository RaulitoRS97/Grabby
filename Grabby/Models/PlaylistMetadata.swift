//
//  PlaylistMetadata.swift
//  Grabby
//
//  Decodable view of `yt-dlp --flat-playlist -J` for a playlist or channel: the title plus a flat
//  list of entries (id/title/url), without resolving each video's formats (fast). Each entry is then
//  enqueued as its own download.
//

import Foundation

nonisolated struct PlaylistMetadata: Decodable, Sendable {
    let id: String?
    let title: String?
    let channel: String?
    let uploader: String?
    let webpageURL: String?
    let entries: [Entry]

    enum CodingKeys: String, CodingKey {
        case id, title, channel, uploader, entries
        case webpageURL = "webpage_url"
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        channel = try container.decodeIfPresent(String.self, forKey: .channel)
        uploader = try container.decodeIfPresent(String.self, forKey: .uploader)
        webpageURL = try container.decodeIfPresent(String.self, forKey: .webpageURL)
        // Lossy: a single unavailable video must not discard the whole playlist. Keep only entries
        // that resolve to a real video id — the SAME predicate the enqueue path uses — so the preview
        // count matches what actually gets queued (V2). This still keeps an entry with id==null but a
        // valid url (T6), because watchURL falls back to the id/url and videoID() then parses it.
        let failable = try container.decodeIfPresent([FailableEntry].self, forKey: .entries) ?? []
        // Old lists also bring videos that no longer exist: each would only be one more failed download.
        entries = failable.compactMap(\.entry).filter { YouTubeURL.videoID(from: $0.watchURL) != nil && !$0.isGone }
    }

    private struct FailableEntry: Decodable {
        let entry: Entry?
        init(from decoder: any Decoder) throws { entry = try? Entry(from: decoder) }
    }

    nonisolated struct Entry: Decodable, Sendable, Identifiable, Hashable {
        /// yt-dlp's flat `id` — can be null for some channel/mix feeds, so optional (T6).
        let videoID: String?
        let title: String?
        let url: String?
        let duration: Double?

        enum CodingKeys: String, CodingKey {
            case videoID = "id"
            case title, url, duration
        }

        /// Stable identity for SwiftUI/dedup: the flat id, else the url.
        var id: String { videoID ?? url ?? "" }

        /// A usable watch URL: yt-dlp's `url` when it's a full URL, else a watch URL built from the
        /// flat id (or a bare-id `url`, which some channel/mix feeds emit). Empty when nothing usable
        /// exists (such an entry is filtered out during decode).
        var watchURL: String {
            if let url, url.contains("://") { return url }
            if let bareID = videoID ?? url, !bareID.isEmpty {
                return "https://www.youtube.com/watch?v=\(bareID)"
            }
            return ""
        }

        /// What YouTube leaves in a list in the place of a video that was deleted or made private. It writes these
        /// titles in English everywhere; without a duration, it can't be a video that happens to be called so.
        var isGone: Bool { duration == nil && ["[Deleted video]", "[Private video]"].contains(title) }

        /// Human label for the queue row / preview: the title, else a video id — never the raw URL (V7).
        var displayName: String {
            if let title, !title.isEmpty { return title }
            return videoID ?? YouTubeURL.videoID(from: watchURL) ?? String(localized: "Video")
        }
    }

    var displayTitle: String { title ?? channel ?? uploader ?? String(localized: "List") }
    var count: Int { entries.count }
    /// The name to stamp as the `album` tag on each downloaded entry (ADR-0020): the real list/channel
    /// title, never the localized "List" placeholder — nil (so no album is forced) when truly unnamed.
    var albumName: String? { [title, channel, uploader].compactMap { $0 }.first { !$0.isEmpty } }

    /// Self-explanatory label for the "download the whole list" button (so it doesn't read as a terse
    /// "Download all (N)"). Pluralized.
    var downloadAllLabel: String {
        count == 1 ? String(localized: "Download 1 video") : String(localized: "Download all \(count) videos")
    }
}
