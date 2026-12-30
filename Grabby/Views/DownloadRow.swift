//
//  DownloadRow.swift
//  Grabby
//
//  One row in the queue/history list: thumbnail, title, state, live progress, and per-state actions.
//  Live progress comes from DownloadManager (in-memory), the rest from the persisted DownloadJob.
//  Rows are content — no Liquid Glass here. Right-click (or the overflow menu) exposes the full set
//  of actions, including the destructive "move file to Trash".
//

import SwiftUI
import AppKit

struct DownloadRow: View {
    let job: DownloadJob
    @Environment(DownloadManager.self) private var manager
    /// Guards the destructive "move file to Trash" behind a confirmation.
    @State private var confirmTrash = false

    /// A completed download whose file the watcher found gone from disk (moved/deleted in Finder).
    /// Drives a "moved or deleted" presentation instead of Open / Show in Finder / Move to Trash on a
    /// file that no longer exists (ADR-0019).
    private var isMissing: Bool { job.state == .completed && manager.isFileMissing(job.id) }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            thumbnail
            VStack(alignment: .leading, spacing: 4) {
                Text(job.title).font(.body).lineLimit(1).help(job.title)
                statusLine
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(.vertical, 4)
        .contextMenu { rowMenuItems }
        .confirmationDialog("Move file to Trash?", isPresented: $confirmTrash,
                            titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) { manager.moveToTrash(job.id) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The downloaded file will be moved to the Mac's Trash (you can recover it) and the download will be removed from the list.")
        }
    }

    // MARK: Leading thumbnail

    @ViewBuilder private var thumbnail: some View {
        let width: CGFloat = 52, height: CGFloat = 32
        // Cached loader (L13): recycled rows reuse a decoded image instead of re-fetching on scroll.
        CachedThumbnail(url: rowThumbnailURL) { iconPlaceholder }
            .frame(width: width, height: height)
            .clipShape(.rect(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator.opacity(0.6)))
            .overlay(alignment: .bottomTrailing) { stateBadge }
    }

    /// Prefer YouTube's predictable JPEG thumbnail (always decodable by NSImage) over yt-dlp's stored
    /// URL, which is often a WebP that fails to render — so the list reliably shows the cover.
    private var rowThumbnailURL: URL? {
        if let id = YouTubeURL.videoID(from: job.sourceURL) {
            return URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
        }
        return job.thumbnailURL.flatMap { URL(string: $0) }
    }

    private var iconPlaceholder: some View {
        Rectangle().fill(.quaternary)
            .overlay(Image(systemName: job.kind.systemImage).foregroundStyle(.secondary))
    }

    /// A small corner badge for terminal states, so the list scans at a glance.
    @ViewBuilder private var stateBadge: some View {
        switch job.state {
        case .completed:
            badge(isMissing ? "questionmark.circle.fill" : "checkmark.circle.fill",
                  isMissing ? .orange : .green)
        case .failed:
            badge("exclamationmark.circle.fill", .red)
        case .cancelled:
            badge("minus.circle.fill", .secondary)
        case .downloading, .queued:
            EmptyView()
        }
    }

    private func badge(_ symbol: String, _ color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 13))
            .foregroundStyle(color)
            .background(Circle().fill(Color(nsColor: .windowBackgroundColor)).padding(2))
            .offset(x: 4, y: 4)
    }

    // MARK: Status / progress

    @ViewBuilder private var statusLine: some View {
        switch job.state {
        case .downloading:
            if manager.isFinishingRecording(job.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Finishing the recording…").font(.caption).foregroundStyle(.secondary)
                }
            } else if manager.isPostProcessing(job.id) {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Processing…").font(.caption).foregroundStyle(.secondary)
                }
            } else if let progress = manager.progress(for: job.id) {
                VStack(alignment: .leading, spacing: 2) {
                    ProgressView(value: progress.fractionCompleted ?? 0)
                        .progressViewStyle(.linear)
                    HStack(spacing: 8) {
                        if let fraction = progress.fractionCompleted {
                            Text("\(Int(fraction * 100))%")
                        }
                        Text(Display.bytes(progress.downloadedBytes))
                        if progress.totalBytes != nil { Text("/ \(Display.bytes(progress.totalBytes))") }
                        Text(Display.speed(progress.speedBytesPerSecond))
                        Text(Display.eta(progress.etaSeconds))
                    }
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
            } else if let since = manager.recordingSince[job.id] {
                HStack(spacing: 6) {
                    Image(systemName: "record.circle").foregroundStyle(.red)
                    Text("Recording live")
                    Text(since, style: .timer).monospacedDigit()
                }
                .font(.caption).foregroundStyle(.secondary)
            } else {
                Text("Starting…").font(.caption).foregroundStyle(.secondary)
            }
        case .queued:
            Text("Queued").font(.caption).foregroundStyle(.secondary)
        case .completed:
            if isMissing {
                Text("Moved or deleted").font(.caption).foregroundStyle(.orange).lineLimit(1)
            } else {
                Text(completedSubtitle).font(.caption).foregroundStyle(.secondary)
            }
        case .failed:
            Text(job.errorMessage ?? String(localized: "Failed")).font(.caption).foregroundStyle(.red).lineLimit(2)
                .help(job.errorMessage ?? "")
        case .cancelled:
            Text("Cancelled").font(.caption).foregroundStyle(.secondary)
        }
    }

    /// The format is that of the file, which isn't always the one asked for.
    private var completedSubtitle: String {
        let format = ((job.outputPath ?? "") as NSString).pathExtension.uppercased()
        let parts = [format, job.fileSizeBytes.map(Display.bytes) ?? ""].filter { !$0.isEmpty }
        return parts.isEmpty ? job.state.displayName : parts.joined(separator: " · ")
    }

    // MARK: Inline actions

    @ViewBuilder private var actions: some View {
        switch job.state {
        case .downloading, .queued:
            if manager.recordingSince[job.id] != nil {
                // Stopping a recording keeps it, unlike cancelling a download.
                iconButton("stop.circle.fill", String(localized: "Stop and save the recording")) { manager.cancel(job.id) }
            } else {
                Button(role: .destructive) { manager.cancel(job.id) } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .help("Cancel")
                .accessibilityLabel("Cancel")
            }
        case .completed:
            HStack(spacing: 2) {
                if isMissing {
                    iconButton("arrow.clockwise", String(localized: "Download again")) { manager.retry(job.id) }
                } else {
                    iconButton("play.circle", String(localized: "Open")) { openFile() }
                    iconButton("folder", String(localized: "Show in Finder")) { revealInFinder() }
                }
                overflowMenu
            }
        case .failed, .cancelled:
            HStack(spacing: 2) {
                iconButton("arrow.clockwise", String(localized: "Download again")) { manager.retry(job.id) }
                overflowMenu
            }
        }
    }

    private var overflowMenu: some View {
        Menu { rowMenuItems } label: { Image(systemName: "ellipsis.circle") }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("More actions")
    }

    /// The full action set, shared by the overflow menu and the right-click context menu.
    @ViewBuilder private var rowMenuItems: some View {
        switch job.state {
        case .completed where isMissing:
            // The file is gone — no Open / Show in Finder / Move to Trash for something not on disk.
            Button { manager.retry(job.id) } label: { Label(String(localized: "Download again"), systemImage: "arrow.clockwise") }
            Button { copyLink() } label: { Label("Copy link", systemImage: "link") }
            Divider()
            Button { manager.remove(job.id) } label: { Label("Remove from list", systemImage: "xmark.circle") }
        case .completed:
            Button { openFile() } label: { Label(String(localized: "Open"), systemImage: "play.circle") }
            Button { revealInFinder() } label: { Label(String(localized: "Show in Finder"), systemImage: "folder") }
            Button { copyLink() } label: { Label("Copy link", systemImage: "link") }
            Button { manager.retry(job.id) } label: { Label(String(localized: "Download again"), systemImage: "arrow.clockwise") }
            Divider()
            Button { manager.remove(job.id) } label: { Label("Remove from list", systemImage: "xmark.circle") }
            Button(role: .destructive) { confirmTrash = true } label: {
                Label("Move to Trash", systemImage: "trash")
            }
        case .failed, .cancelled:
            Button { manager.retry(job.id) } label: { Label(String(localized: "Download again"), systemImage: "arrow.clockwise") }
            Button { copyLink() } label: { Label("Copy link", systemImage: "link") }
            if let error = job.errorMessage {
                Button { copy(error) } label: { Label("Copy error", systemImage: "doc.on.doc") }
            }
            Divider()
            Button { manager.remove(job.id) } label: { Label("Remove from list", systemImage: "xmark.circle") }
            if job.outputPath != nil {
                Button(role: .destructive) { confirmTrash = true } label: {
                    Label("Move to Trash", systemImage: "trash")
                }
            }
        case .downloading, .queued:
            Button { copyLink() } label: { Label("Copy link", systemImage: "link") }
            if manager.recordingSince[job.id] != nil {
                Button { manager.cancel(job.id) } label: {
                    Label("Stop and save the recording", systemImage: "stop.circle")
                }
            } else {
                Button(role: .destructive) { manager.cancel(job.id) } label: {
                    Label("Cancel download", systemImage: "xmark.circle")
                }
            }
        }
    }

    private func iconButton(_ systemName: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: systemName) }
            .buttonStyle(.borderless)
            .help(help)
            .accessibilityLabel(help)
    }

    // MARK: File actions

    private func openFile() {
        guard let path = job.outputPath, FileManager.default.fileExists(atPath: path) else {
            manager.revalidateMissingFiles(); return   // gone since last scan — flip the row to "missing"
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }

    private func revealInFinder() {
        guard let path = job.outputPath, FileManager.default.fileExists(atPath: path) else {
            manager.revalidateMissingFiles(); return
        }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    private func copyLink() { copy(job.sourceURL) }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
