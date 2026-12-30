//
//  ContentView.swift
//  Grabby
//
//  Main window, restructured as a NavigationSplitView: a sidebar of status filters and a detail pane
//  holding the "add a download" composer, a searchable + multi-selectable list of downloads grouped
//  into status sections, and a summary footer. Liquid Glass stays on the floating action buttons
//  only (ADR-0004 UI rules); the cards and the list are plain content.
//
//  The list is grouped so in-progress work is always on top: Downloading, then Queued (in playlist
//  order — first video first), then Completed (newest first), then Failed. This is what fixes a
//  freshly-added playlist appearing "from the bottom".
//

import SwiftUI
import SwiftData
import AppKit

/// Sidebar filter over the download list. `.failed` also covers cancelled downloads.
enum JobFilter: String, CaseIterable, Identifiable, Hashable {
    case all, downloading, queued, completed, failed

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return String(localized: "All")
        case .downloading: return String(localized: "Downloading")
        case .queued: return String(localized: "Queued")
        case .completed: return String(localized: "Completed")
        case .failed: return String(localized: "Failed")
        }
    }

    var systemImage: String {
        switch self {
        case .all: return "square.stack.3d.up.fill"
        case .downloading: return "arrow.down.circle"
        case .queued: return "clock"
        case .completed: return "checkmark.circle"
        case .failed: return "exclamationmark.triangle"
        }
    }

    func matches(_ job: DownloadJob) -> Bool {
        switch self {
        case .all: return true
        case .downloading: return job.state == .downloading
        case .queued: return job.state == .queued
        case .completed: return job.state == .completed
        case .failed: return job.state == .failed || job.state == .cancelled
        }
    }
}

struct ContentView: View {
    @Environment(DownloadManager.self) private var manager
    @Environment(Preferences.self) private var preferences
    @Environment(YTDLPUpdateChecker.self) private var updateChecker
    @Environment(AppUpdateChecker.self) private var appUpdateChecker
    @Environment(\.openSettings) private var openSettings
    @Environment(\.scenePhase) private var scenePhase
    @State private var composer = Composer()
    @Query(sort: \DownloadJob.createdAt, order: .reverse) private var jobs: [DownloadJob]

    @State private var filter: JobFilter? = .all
    @State private var searchText = ""
    @State private var selection = Set<UUID>()
    @State private var confirmBulkTrash = false

    private var activeFilter: JobFilter { filter ?? .all }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            detail
        }
        .onAppear {
            composer.applyDefaults(from: preferences)
            composer.suggestFromClipboard(NSPasteboard.general.string(forType: .string))
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                composer.suggestFromClipboard(NSPasteboard.general.string(forType: .string))
            }
        }
        // A default changed in Settings applies to the next download, not to the next launch.
        .onChange(of: preferences.downloadDefaults) { old, new in composer.applyDefaults(new, replacing: old) }
        .onChange(of: manager.isPaused) { preferences.isPaused = manager.isPaused }   // persist the pause
        // The Dock + summary live in SummaryFooter so a progress tick (which mutates liveProgress)
        // re-renders only that footer, not ContentView.body — otherwise every tick re-filters and
        // re-sorts the entire job list (L10).
    }

    // MARK: Sidebar

    private var sidebar: some View {
        List(selection: $filter) {
            Section("Library") {
                ForEach(JobFilter.allCases) { f in
                    Label(f.title, systemImage: f.systemImage)
                        .badge(count(for: f))
                        .tag(f)
                }
            }
        }
        .navigationSplitViewColumnWidth(min: 200, ideal: 220, max: 280)
        .onChange(of: filter) { selection.removeAll() }
        .safeAreaInset(edge: .bottom) { sidebarFooter }
    }

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
            Button {
                NSWorkspace.shared.open(preferences.downloadDirectory)
            } label: {
                Label(preferences.downloadDirectoryName, systemImage: "folder")
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .help("Open the downloads folder")
        }
    }

    // MARK: Detail

    private var detail: some View {
        VStack(spacing: 0) {
            composerArea
            Divider()
            if let hold = manager.hold { holdBanner(hold) }
            listArea
            if !jobs.isEmpty {
                SummaryFooter(downloading: count(for: .downloading),
                              queued: count(for: .queued),
                              completed: count(for: .completed))
            }
        }
        .frame(minWidth: 520, minHeight: 560)
        .navigationTitle("Grabby")
        .searchable(text: $searchText, placement: .toolbar, prompt: "Search downloads")
        .toolbar { toolbarContent }
        .confirmationDialog("Move \(trashableSelection.count) file(s) to the Trash?",
                            isPresented: $confirmBulkTrash, titleVisibility: .visible) {
            Button("Move to Trash", role: .destructive) {
                // Trash exactly the files the dialog counted (trashableSelection); rows with no file
                // aren't silently removed here — the bulk bar's "Remove from list" handles those, mirroring
                // the per-row menu where Trash is hidden for a fileless row (coderreview #13).
                manager.moveToTrash(trashableSelection); selection.removeAll()
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The downloaded files will be moved to the Mac Trash (you can recover them) and removed from the list.")
        }
        .onChange(of: filteredJobs.map(\.id)) { _, visible in
            // Drop selected rows that left the visible set (e.g. a selected queued job started under a
            // status filter) so the bulk bar's "N selected" count stays honest (coderreview #12).
            selection.formIntersection(Set(visible))
        }
    }

    // MARK: Composer

    private var composerArea: some View {
        @Bindable var composer = composer
        return VStack(alignment: .leading, spacing: 12) {
            urlBar(composer: composer)

            if let suggestion = composer.clipboardSuggestion {
                clipboardChip(suggestion)
            }

            if composer.isBatch {
                FormatPicker(composer: composer, metadata: nil)
                batchBar
            } else {
                if let error = composer.errorMessage { errorBanner(error) }

                if let metadata = composer.metadata {
                    MetadataPreview(metadata: metadata)
                    FormatPicker(composer: composer, metadata: metadata)
                    if let playlistURL = composer.partOfPlaylistURL {
                        playlistMembershipBar(playlistURL)
                        // Show the list's videos (count + first entries) before the user downloads it.
                        if let membership = composer.playlistMembership {
                            PlaylistPreview(playlist: membership, shown: 2)
                        }
                    }
                    downloadBar
                } else if let playlist = composer.playlist {
                    PlaylistPreview(playlist: playlist)
                    FormatPicker(composer: composer, metadata: nil)
                    playlistDownloadBar(playlist)
                } else if composer.isAnalyzing {
                    analyzingPreview(composer)
                }
            }
        }
        .padding()
    }

    private func urlBar(composer: Composer) -> some View {
        HStack(spacing: 10) {
            TextField("Paste a YouTube URL…", text: Binding(get: { composer.urlText },
                                                               set: { composer.urlText = $0 }))
                .textFieldStyle(.roundedBorder)
                .onSubmit(analyze)

            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    Button(action: paste) {
                        Image(systemName: "doc.on.clipboard")
                    }
                    .buttonStyle(.glass)
                    .help("Paste from clipboard")

                    Button("Analyze", action: analyze)
                        .buttonStyle(.glassProminent)
                        .tint(.accentColor)
                        .disabled(!composer.canAnalyze)
                }
            }
        }
    }

    /// Skeleton card shown while the metadata probe runs. The thumbnail is fetched from a predictable
    /// YouTube URL so an image appears instantly instead of staring at a bare spinner (perceived speed).
    private func analyzingPreview(_ composer: Composer) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let urlString = composer.pendingThumbnailURL, let url = URL(string: urlString) {
                    AsyncImage(url: url) { phase in
                        switch phase {
                        case .success(let image): image.resizable().aspectRatio(contentMode: .fill)
                        default: Rectangle().fill(.quaternary)
                        }
                    }
                } else {
                    Rectangle().fill(.quaternary)
                }
            }
            .frame(width: 120, height: 68)
            .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading information…").foregroundStyle(.secondary)
                }
                RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(maxWidth: 220).frame(height: 12)
                RoundedRectangle(cornerRadius: 4).fill(.quaternary).frame(maxWidth: 140).frame(height: 10)
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .background(.background.secondary, in: .rect(cornerRadius: 12))
    }

    private func errorBanner(_ error: String) -> some View {
        Label(error, systemImage: "exclamationmark.triangle.fill")
            .font(.callout)
            .foregroundStyle(.red)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.red.opacity(0.1), in: .rect(cornerRadius: 10))
    }

    /// Why the queue stopped by itself, and the way to start it again (ADR-0024).
    private func holdBanner(_ hold: QueueHold) -> some View {
        HStack(spacing: 12) {
            Image(systemName: hold == .offline ? "wifi.slash" : "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                switch hold {
                case .offline:
                    Text("No internet connection. The queue will continue when it's back.")
                case .refused(let message):
                    Text(message)
                    Text("The queue is on hold so the remaining videos don't fail too.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Button("Resume") { manager.setPaused(false) }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(.orange.opacity(0.10))
    }

    private func clipboardChip(_ suggestion: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "doc.on.clipboard.fill")
            Text("Copied link detected").lineLimit(1)
            Spacer()
            Button("Add") {
                composer.acceptClipboardSuggestion()
                analyze()
            }
            Button { composer.dismissClipboardSuggestion() } label: { Image(systemName: "xmark") }
                .buttonStyle(.borderless)
                .accessibilityLabel("Dismiss")
        }
        .font(.callout)
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.tint.opacity(0.10), in: .rect(cornerRadius: 8))
    }

    private var downloadBar: some View {
        HStack(spacing: 12) {
            folderButton
            Spacer()
            GlassEffectContainer {
                Button(action: startDownload) {
                    Label("Download", systemImage: "arrow.down.circle.fill")
                        .frame(minWidth: 90)
                }
                .buttonStyle(.glassProminent)
                .tint(.accentColor)
                .disabled(!composer.canDownload)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func playlistDownloadBar(_ playlist: PlaylistMetadata) -> some View {
        HStack(spacing: 12) {
            folderButton
            Spacer()
            GlassEffectContainer {
                Button { startPlaylistDownload(playlist) } label: {
                    Label(playlist.downloadAllLabel, systemImage: "square.and.arrow.down.on.square")
                        .frame(minWidth: 150)
                }
                .buttonStyle(.glassProminent)
                .tint(.accentColor)
                .disabled(composer.isEnqueuing)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private func playlistMembershipBar(_ playlistURL: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "list.bullet")
            Text("This video is part of a playlist.")
                .foregroundStyle(.secondary)
            Spacer()
            Button { downloadWholePlaylist(playlistURL) } label: {
                if composer.isEnqueuing {
                    HStack(spacing: 6) { ProgressView().controlSize(.small); Text("Adding…") }
                } else {
                    // Once the list is enumerated, name the exact count (e.g. "Download all 5 videos").
                    Label(composer.playlistMembership?.downloadAllLabel ?? String(localized: "Download the whole playlist"),
                          systemImage: "square.and.arrow.down.on.square")
                }
            }
            .buttonStyle(.bordered)
            .disabled(composer.isEnqueuing)
            .help("Download every video in the playlist this one belongs to")
        }
        .font(.callout)
    }

    private var batchBar: some View {
        HStack(spacing: 12) {
            Label("\(composer.batchURLs.count) links detected", systemImage: "link")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            GlassEffectContainer {
                Button(action: startBatchDownload) {
                    Label("Add \(composer.batchURLs.count) to the queue", systemImage: "plus.square.on.square")
                        .frame(minWidth: 120)
                }
                .buttonStyle(.glassProminent)
                .tint(.accentColor)
                .disabled(composer.isEnqueuing)
                .keyboardShortcut(.return, modifiers: .command)
            }
        }
    }

    private var folderButton: some View {
        Button {
            NSWorkspace.shared.open(preferences.downloadDirectory)
        } label: {
            Label(preferences.downloadDirectoryName, systemImage: "folder").font(.callout)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Open the downloads folder")
    }

    // MARK: List

    @ViewBuilder private var listArea: some View {
        if displayedSections.isEmpty {
            emptyState
        } else {
            List(selection: $selection) {
                ForEach(displayedSections) { section in
                    Section {
                        ForEach(section.jobs) { job in
                            DownloadRow(job: job).tag(job.id)
                        }
                    } header: {
                        sectionHeader(section)
                    }
                }
            }
            .listStyle(.inset)
            .onDeleteCommand {
                guard !selection.isEmpty else { return }
                manager.remove(Array(selection)); selection.removeAll()
            }
            .safeAreaInset(edge: .bottom) {
                if !selection.isEmpty { bulkBar }
            }
        }
    }

    /// Section title, plus a way to retry every failed download at once: after an outage or a block there
    /// may be many, and the per-row button is one click each.
    private func sectionHeader(_ section: JobSection) -> some View {
        let failed = section.jobs.filter { $0.state == .failed }.map(\.id)
        return HStack {
            Text(section.title)
            if !failed.isEmpty {
                Spacer()
                Button("Retry failed") { manager.retry(failed) }
                    .buttonStyle(.borderless)
                    .font(.caption)
            }
        }
    }

    @ViewBuilder private var emptyState: some View {
        if !searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            // Must fill the area like the other two branches; without maxHeight the VStack content
            // is shorter than minHeight and SwiftUI centers it, floating the composer to the middle.
            ContentUnavailableView.search(text: searchText)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if jobs.isEmpty {
            ContentUnavailableView("No downloads yet", systemImage: "arrow.down.circle",
                description: Text("Paste a YouTube URL above and press Analyze."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Nothing in “\(activeFilter.title)”", systemImage: activeFilter.systemImage,
                description: Text("No downloads with this status."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// The selected rows whose file is actually on disk — the ones a bulk "Move to Trash" really sends
    /// to the Trash (the missing / no-file rows are only removed from the list). Drives an honest
    /// confirmation count and offers Trash only when it does something a plain "Remove from list"
    /// doesn't, coherent with the per-row menu hiding Trash for a "moved or deleted" row (ADR-0019).
    private var trashableSelection: [UUID] { manager.trashableJobs(among: selection) }
    private var selectionHasTrashableFile: Bool { !trashableSelection.isEmpty }

    private var bulkBar: some View {
        HStack(spacing: 12) {
            Text("\(selection.count) selected")
                .font(.callout).foregroundStyle(.secondary)
            Spacer()
            Button("Remove from list") {
                manager.remove(Array(selection)); selection.removeAll()
            }
            if selectionHasTrashableFile {
                Button("Move to Trash", role: .destructive) { confirmBulkTrash = true }
            }
            Button("Deselect") { selection.removeAll() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        // On hold it still offers Pause: the banner has its own Resume, and the user may want to stop the
        // active downloads or keep the queue from continuing when the network returns.
        if manager.isPaused || count(for: .downloading) > 0 || count(for: .queued) > 0 {
            ToolbarItem(placement: .automatic) {
                Button {
                    manager.setPaused(!manager.isPaused)
                } label: {
                    Label(manager.isPaused ? String(localized: "Resume") : String(localized: "Pause"),
                          systemImage: manager.isPaused ? "play.fill" : "pause.fill")
                }
                .tint(manager.isPaused ? .accentColor : nil)
                .help(manager.isPaused ? String(localized: "Resume the queue")
                      : String(localized: "Pause the queue (active downloads return to it; live recordings end and are saved)"))
            }
        }
        if let version = appUpdateChecker.newVersion {
            ToolbarItem(placement: .automatic) {
                Button {
                    NSWorkspace.shared.open(AppUpdateChecker.downloadPage)
                } label: {
                    Label("New version of Grabby", systemImage: "arrow.down.app.fill")
                }
                .tint(.accentColor)
                .help("Grabby \(version) is available — open the download page")
            }
        }
        if updateChecker.updateAvailable {
            ToolbarItem(placement: .automatic) {
                Button {
                    updateChecker.settingsTab = .ytdlp
                    openSettings()
                } label: {
                    Label("yt-dlp update", systemImage: "arrow.down.circle.fill")
                }
                .tint(.orange)
                .help(updateChecker.latestVersion.map { String(localized: "yt-dlp \($0) available — open Settings to install it") }
                      ?? String(localized: "A new version of yt-dlp is available — open Settings to install it"))
            }
        }
        ToolbarItem(placement: .automatic) {
            Menu {
                Button("Clear completed") { clear { $0.state == .completed } }
                    .disabled(count(for: .completed) == 0)
                Button("Clear failed and cancelled") {
                    clear { $0.state == .failed || $0.state == .cancelled }
                }
                .disabled(count(for: .failed) == 0)
                Divider()
                Button("Clear all history") { manager.clearTerminal() }
                    .disabled(!jobs.contains { $0.state.isTerminal })
            } label: {
                Label("Clear", systemImage: "trash")
            }
            .help("Remove finished downloads from the list (does not delete files from disk)")
        }
        ToolbarItem(placement: .automatic) {
            Button {
                updateChecker.settingsTab = .general
                openSettings()
            } label: {
                Label("Settings", systemImage: "gearshape")
            }
            .help("Settings")
        }
    }

    // MARK: Derived data

    private struct JobSection: Identifiable {
        let title: String
        let jobs: [DownloadJob]
        var id: String { title }
    }

    private func count(for filter: JobFilter) -> Int { jobs.filter(filter.matches).count }

    private var filteredJobs: [DownloadJob] {
        let base = jobs.filter(activeFilter.matches)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return base }
        return base.filter { $0.title.localizedCaseInsensitiveContains(query) }
    }

    /// Group the filtered jobs into ordered status sections. Active work floats to the top in its
    /// natural processing order; finished work sits below, newest first.
    private var displayedSections: [JobSection] {
        let all = filteredJobs
        let byCreatedAsc: (DownloadJob, DownloadJob) -> Bool = { $0.createdAt < $1.createdAt }
        let byFinishedDesc: (DownloadJob, DownloadJob) -> Bool = {
            ($0.completedAt ?? $0.createdAt) > ($1.completedAt ?? $1.createdAt)
        }
        func group(_ predicate: (DownloadJob) -> Bool,
                   _ sort: (DownloadJob, DownloadJob) -> Bool) -> [DownloadJob] {
            all.filter(predicate).sorted(by: sort)
        }
        var sections: [JobSection] = []
        let downloading = group({ $0.state == .downloading }, byCreatedAsc)
        let queued = group({ $0.state == .queued }, byCreatedAsc)
        let completed = group({ $0.state == .completed }, byFinishedDesc)
        let failed = group({ $0.state == .failed || $0.state == .cancelled }, byFinishedDesc)
        if !downloading.isEmpty { sections.append(.init(title: String(localized: "Downloading"), jobs: downloading)) }
        if !queued.isEmpty { sections.append(.init(title: String(localized: "Queued"), jobs: queued)) }
        if !completed.isEmpty { sections.append(.init(title: String(localized: "Completed"), jobs: completed)) }
        if !failed.isEmpty { sections.append(.init(title: String(localized: "Failed and cancelled"), jobs: failed)) }
        return sections
    }

    private func clear(_ predicate: (DownloadJob) -> Bool) {
        manager.remove(jobs.filter(predicate).map(\.id))
    }

    // MARK: Actions

    private func analyze() {
        guard composer.canAnalyze else { return }   // no-op in batch mode / while busy
        Task { await composer.analyze(using: manager) }
    }

    private func paste() {
        guard let string = NSPasteboard.general.string(forType: .string) else { return }
        composer.urlText = string.trimmingCharacters(in: .whitespacesAndNewlines)
        if YouTubeURL.isLikelyYouTubeURL(composer.urlText) { analyze() }
    }

    private func startDownload() {
        guard composer.canDownload else { return }
        guard let request = composer.makeRequest(destination: preferences.downloadDirectory) else { return }
        let metadata = composer.metadata
        manager.enqueue(request, title: metadata?.title ?? request.url, thumbnailURL: metadata?.thumbnailURL)
        composer.reset()
    }

    private func enqueueEntries(_ playlist: PlaylistMetadata) {
        manager.enqueueBatch(composer.playlistItems(playlist, destination: preferences.downloadDirectory))
    }

    private func startPlaylistDownload(_ playlist: PlaylistMetadata) {
        guard !composer.isEnqueuing else { return }
        enqueueEntries(playlist)
        composer.reset()
    }

    /// Enumerate the playlist a single video belongs to, then enqueue it. Async, so the button is
    /// disabled synchronously (`isEnqueuing`) to stop a second tap enqueueing it again (the
    /// "downloaded 2–3 times" bug) before the fetch returns.
    private func downloadWholePlaylist(_ url: String) {
        guard !composer.isEnqueuing else { return }
        composer.isEnqueuing = true
        let options = composer.playlistOptions         // snapshot before the await (N10)
        let destination = preferences.downloadDirectory
        // Already enumerated eagerly during analysis → enqueue straight away, no second fetch.
        if let playlist = composer.playlistMembership {
            manager.enqueueBatch(composer.playlistItems(playlist, destination: destination, options: options))
            composer.reset()
            return
        }
        let gen = composer.contextGeneration           // identity of this action (T1)
        Task {
            do {
                let playlist = try await manager.fetchPlaylistOrChannel(rawURL: url)
                manager.enqueueBatch(composer.playlistItems(playlist, destination: destination, options: options))
                if composer.contextGeneration == gen { composer.reset() }   // reset clears isEnqueuing
                else { composer.isEnqueuing = false }
            } catch {
                if composer.contextGeneration == gen {
                    composer.errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                }
                composer.isEnqueuing = false
            }
        }
    }

    private func startBatchDownload() {
        guard !composer.isEnqueuing else { return }
        let destination = preferences.downloadDirectory
        let urls = composer.batchURLs
        let videoItems = urls
            .filter { YouTubeURL.videoID(from: $0) != nil }
            .map { url in
                (request: composer.makeRequest(forURL: url, destination: destination),
                 fallbackTitle: YouTubeURL.videoID(from: url) ?? url)
            }
        manager.enqueueURLs(videoItems)
        let playlistURLs = urls.filter { YouTubeURL.videoID(from: $0) == nil && YouTubeURL.isPlaylistOrChannel(from: $0) }
        // YouTube links that are neither a video nor a playlist/channel (search/feed/post URLs) match
        // no bucket. They'd be counted in "N detectados" but silently enqueued nowhere — surface them
        // instead of dropping them without a word.
        let unrecognized = urls.filter {
            YouTubeURL.videoID(from: $0) == nil && !YouTubeURL.isPlaylistOrChannel(from: $0)
        }
        composer.reset()
        if !playlistURLs.isEmpty {
            composer.isEnqueuing = true
            Task {
                await composer.enqueuePlaylists(playlistURLs, using: manager, destination: destination)
                composer.isEnqueuing = false
                // Only mention unrecognized links if a playlist failure hasn't already taken the banner.
                if composer.errorMessage == nil, let message = unrecognizedMessage(unrecognized) {
                    composer.errorMessage = message
                }
            }
        } else if let message = unrecognizedMessage(unrecognized) {
            composer.errorMessage = message
        }
    }

    private func unrecognizedMessage(_ urls: [String]) -> String? {
        guard !urls.isEmpty else { return nil }
        if urls.count == 1 {
            return String(localized: "Couldn’t add 1 link that is neither a video nor a playlist: \(urls[0])")
        }
        return String(localized: "Couldn’t add \(urls.count) links that are neither videos nor playlists.")
    }
}

/// Bottom bar: aggregate progress + per-state counts, and the single owner of the Dock progress/badge.
/// Isolated from ContentView so a progress tick (which mutates `liveProgress`) re-renders only this
/// footer — not the whole list, which would otherwise re-filter/re-sort on every tick (L10).
private struct SummaryFooter: View {
    @Environment(DownloadManager.self) private var manager
    let downloading: Int
    let queued: Int
    let completed: Int

    private var pending: Int { downloading + queued }
    /// Nothing advances: paused, or on hold once the downloads already running have ended (ADR-0024).
    private var isIdle: Bool { manager.isPaused || (manager.hold != nil && manager.activeCount == 0) }

    var body: some View {
        HStack(spacing: 14) {
            if isIdle {
                Label(manager.isPaused ? String(localized: "Paused") : String(localized: "Queue on hold"),
                      systemImage: "pause.circle.fill")
                    .font(.caption).foregroundStyle(.orange)
            } else if let fraction = manager.overallFraction {
                ProgressView(value: fraction).frame(width: 130)
                Text("\(Int(fraction * 100))%")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                if let batch = manager.batchProgress {
                    Text("\(batch.done)/\(batch.total)")
                        .font(.caption.monospacedDigit()).foregroundStyle(.tertiary)
                }
            }
            Spacer()
            Text("\(downloading) downloading · \(queued) queued · \(completed) completed")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 6)
        .background(.bar)
        .onChange(of: manager.overallFraction) { syncDock() }
        .onChange(of: pending) { syncDock() }
        .onChange(of: isIdle) { syncDock() }
        .onAppear { syncDock() }
        // Don't tear down the global Dock from a per-window disappear while downloads (or another
        // window) remain — that wiped the bar/badge in multi-window use. Clear only when no work is
        // actually active (e.g. the last job was removed) (L11).
        .onDisappear { if manager.activeCount == 0 { DockProgress.update(fraction: nil, pending: 0) } }
    }

    private func syncDock() {
        // No progress bar while idle — nothing is advancing (consistent with the footer);
        // the pending-count badge stays. Otherwise the batch fraction would freeze a bar on the Dock.
        DockProgress.update(fraction: isIdle ? nil : manager.overallFraction, pending: pending)
    }
}
