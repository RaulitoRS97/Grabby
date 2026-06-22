//
//  DockProgress.swift
//  Grabby
//
//  Paints an aggregate download-progress bar onto the app's Dock icon and a badge with the number of
//  pending (downloading + queued) downloads, so progress is visible even when the window is hidden or
//  behind other apps. Pure AppKit; driven by ContentView from DownloadManager's live state.
//
//  `update` is called on essentially every progress tick, so it reuses one NSImageView and skips the
//  redraw unless the integer percent or the pending count actually changed — no per-tick churn/flicker.
//

import AppKit

@MainActor
enum DockProgress {

    private static let imageView = NSImageView()
    private static var lastPercent = Int.min   // -1 once "no bar"; 0…100 while showing
    private static var lastPending = Int.min

    /// Update the Dock tile: a thin progress bar across the icon while downloads run, plus a badge with
    /// the pending count. Pass `fraction == nil` (nothing running) to restore the plain icon.
    static func update(fraction: Double?, pending: Int) {
        let clamped: Double? = {
            guard let fraction, fraction.isFinite, fraction > 0 else { return nil }
            return min(max(fraction, 0.02), 1)
        }()
        let percent = clamped.map { Int(($0 * 100).rounded()) } ?? -1

        guard percent != lastPercent || pending != lastPending else { return }   // nothing visible changed
        lastPercent = percent
        lastPending = pending

        let tile = NSApp.dockTile
        tile.badgeLabel = pending > 0 ? String(pending) : nil
        if let clamped {
            imageView.image = barImage(fraction: clamped)
            if tile.contentView !== imageView { tile.contentView = imageView }
        } else if tile.contentView != nil {
            tile.contentView = nil
        }
        tile.display()
    }

    /// Compose the app icon with a rounded progress bar drawn near the bottom edge.
    private static func barImage(fraction: Double) -> NSImage {
        let size = NSSize(width: 128, height: 128)
        let image = NSImage(size: size)
        image.lockFocus()
        (NSApp.applicationIconImage ?? NSImage()).draw(in: NSRect(origin: .zero, size: size))

        let inset: CGFloat = 14
        let barHeight: CGFloat = 16
        let track = NSRect(x: inset, y: inset, width: size.width - inset * 2, height: barHeight)
        let radius = barHeight / 2

        NSColor(white: 0, alpha: 0.55).setFill()
        NSBezierPath(roundedRect: track, xRadius: radius, yRadius: radius).fill()

        let fill = NSRect(x: track.minX, y: track.minY,
                          width: max(barHeight, track.width * CGFloat(fraction)), height: barHeight)
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: fill, xRadius: radius, yRadius: radius).fill()

        image.unlockFocus()
        return image
    }
}
