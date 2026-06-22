//
//  CachedThumbnail.swift
//  Grabby
//
//  A small async image view backed by an in-memory NSCache of DECODED images, so recycled list rows
//  reuse a decoded thumbnail instead of re-fetching/re-decoding on every scroll. Bare AsyncImage only
//  caches the raw bytes (via URLCache) and re-decodes on each appearance, which flickers in a long
//  history (L13). Single-instance previews can keep using AsyncImage; this is for the repeated rows.
//

import SwiftUI
import AppKit

@MainActor
final class ThumbnailCache {
    static let shared = ThumbnailCache()
    private let cache = NSCache<NSURL, NSImage>()
    private init() { cache.countLimit = 500 }
    func image(for url: URL) -> NSImage? { cache.object(forKey: url as NSURL) }
    func store(_ image: NSImage, for url: URL) { cache.setObject(image, forKey: url as NSURL) }
}

struct CachedThumbnail<Placeholder: View>: View {
    let url: URL?
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: NSImage?

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fill)
            } else {
                placeholder()
            }
        }
        .task(id: url) { await load() }
    }

    private func load() async {
        image = nil
        guard let url else { return }
        if let cached = ThumbnailCache.shared.image(for: url) { image = cached; return }
        guard let (data, _) = try? await URLSession.shared.data(from: url),
              let loaded = NSImage(data: data) else { return }
        ThumbnailCache.shared.store(loaded, for: url)
        if !Task.isCancelled { image = loaded }
    }
}
