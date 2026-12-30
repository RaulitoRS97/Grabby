//
//  PlaylistPreview.swift
//  Grabby
//
//  Card shown when the analyzed URL is a playlist or channel: title, count, and a few entry titles.
//  Plain content — no Liquid Glass.
//

import SwiftUI

struct PlaylistPreview: View {
    let playlist: PlaylistMetadata
    /// How many entries to show. Fewer under a video's own card, or the composer wouldn't fit in the window.
    var shown = 4

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: "list.and.film")
                    .font(.title2)
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.displayTitle).font(.headline).lineLimit(1)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            ForEach(playlist.entries.prefix(shown)) { entry in
                Text("•  " + entry.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if playlist.count > shown {
                Text("…and \(playlist.count - shown) more")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }

    private var subtitle: String {
        // Separate singular/plural keys (mirroring `downloadAllLabel`) so each form is translated per the
        // locale's own plural rules — not by an English "+s" suffix passed as a `%@` arg (coderreview #16).
        let videos = playlist.count == 1
            ? String(localized: "1 video")
            : String(localized: "\(playlist.count) videos")
        if let channel = playlist.channel ?? playlist.uploader { return "\(videos) · \(channel)" }
        return videos
    }
}
