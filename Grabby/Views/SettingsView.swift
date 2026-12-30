//
//  SettingsView.swift
//  Grabby
//
//  The macOS Settings window (⌘,). General preferences + the yt-dlp updater (ADR-0006).
//

import SwiftUI
import AppKit

struct SettingsView: View {
    @Environment(YTDLPUpdateChecker.self) private var updateChecker

    var body: some View {
        @Bindable var updateChecker = updateChecker
        // Selection is bound to the shared checker so the main-window indicator can deep-link here.
        TabView(selection: $updateChecker.settingsTab) {
            GeneralSettingsTab()
                .tabItem { Label("General", systemImage: "gearshape") }
                .tag(SettingsTab.general)
            UpdaterSettingsTab()
                .tabItem { Label("yt-dlp", systemImage: "arrow.down.circle") }
                .tag(SettingsTab.ytdlp)
        }
        .frame(width: 480, height: 360)
    }
}

private struct GeneralSettingsTab: View {
    @Environment(Preferences.self) private var preferences
    @Environment(DownloadManager.self) private var manager
    @State private var showRestartPrompt = false

    var body: some View {
        @Bindable var preferences = preferences
        Form {
            Section("Downloads") {
                LabeledContent("Save to") {
                    HStack {
                        Text(preferences.downloadDirectory.path(percentEncoded: false))
                            .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Change…", action: chooseFolder)
                    }
                }
                Picker("Simultaneous downloads", selection: concurrencyBinding) {
                    ForEach(1...Constants.maxConcurrentDownloads, id: \.self) { Text("\($0)").tag($0) }
                }
            }

            Section("Defaults for new downloads") {
                Picker("Format", selection: $preferences.defaultKind) {
                    ForEach(DownloadKind.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Quality", selection: $preferences.defaultQuality) {
                    ForEach(VideoQuality.allCases) { Text($0.displayName).tag($0) }
                }
                Toggle("Allow 4K (AV1/VP9) by default", isOn: $preferences.defaultAllowAV1VP9)
                if !preferences.defaultAllowAV1VP9 && preferences.defaultQuality.typicallyRequiresAV1VP9 { QualityNotice() }
                Picker("Video container", selection: $preferences.defaultVideoContainer) {
                    ForEach(VideoContainer.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Audio format", selection: $preferences.defaultAudioFormat) {
                    ForEach(AudioFormat.allCases) { Text($0.displayName).tag($0) }
                }
                Picker("Audio bitrate", selection: $preferences.defaultAudioBitrateKbps) {
                    ForEach(Constants.audioBitratesKbps, id: \.self) { Text("\($0) kbps").tag($0) }
                }
                // Bitrate only applies to a lossy re-encode (MP3); Opus/M4A copy and FLAC/WAV are
                // lossless, so the picker is disabled there — mirrors FormatPicker (ADR-0014).
                .disabled(!preferences.defaultAudioFormat.appliesBitrate)
                Picker("Filename", selection: $preferences.filenameScheme) {
                    ForEach(FilenameScheme.allCases) { Text($0.displayName).tag($0) }
                }
            }

            Section("Output extras") {
                Toggle("Embed cover art", isOn: $preferences.defaultEmbedThumbnail)
                Toggle("Embed metadata and chapters", isOn: $preferences.defaultEmbedMetadata)
                Toggle("Download subtitles (video)", isOn: $preferences.defaultDownloadSubtitles)
                Picker("Subtitle language", selection: $preferences.subtitleLanguage) {
                    ForEach(SubtitleLanguage.common) { Text($0.name).tag($0.code) }
                }
            }

            Section("Advanced") {
                Picker("Speed limit", selection: $preferences.rateLimitKBps) {
                    ForEach(YTDLPGlobalOptions.rateLimitPresetsKBps, id: \.self) {
                        Text(YTDLPGlobalOptions.displayName(rateLimitKBps: $0)).tag($0)
                    }
                }
                Toggle("Remove sponsor segments (SponsorBlock)", isOn: $preferences.removeSponsorSegments)
                Text("SponsorBlock skips sponsors, self-promotion, and interaction reminders using the community database. The speed limit caps the download rate.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Language") {
                Picker("App language", selection: $preferences.appLanguage) {
                    Text("System default").tag("system")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "Español").tag("es")
                    Text(verbatim: "Français").tag("fr")
                    Text(verbatim: "Deutsch").tag("de")
                    Text(verbatim: "Português").tag("pt")
                    Text(verbatim: "Italiano").tag("it")
                }
                Text("Changing the language takes effect after restarting Grabby.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onChange(of: preferences.rateLimitKBps) { applyGlobalOptions() }
        .onChange(of: preferences.removeSponsorSegments) { applyGlobalOptions() }
        .onChange(of: preferences.appLanguage) { showRestartPrompt = true }
        .alert("Restart to change the language?", isPresented: $showRestartPrompt) {
            Button("Restart now") { relaunch() }
            Button("Later", role: .cancel) {}
        } message: {
            Text("Grabby needs to restart to apply the new language.")
        }
    }

    /// Relaunch the app so macOS reloads the chosen `.lproj` (AppleLanguages is read at launch). The app
    /// is not sandboxed (ADR-0003), so spawning a fresh instance and terminating this one is allowed.
    private func relaunch() {
        let url = Bundle.main.bundleURL
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: url, configuration: config) { _, error in
            // Only quit this instance once the fresh one actually launched — otherwise a failed launch
            // would leave the user with no running app at all.
            guard error == nil else { return }
            Task { @MainActor in NSApp.terminate(nil) }
        }
    }

    private func applyGlobalOptions() {
        manager.setGlobalArguments(YTDLPGlobalOptions.arguments(
            rateLimitKBps: preferences.rateLimitKBps,
            removeSponsorSegments: preferences.removeSponsorSegments))
    }

    private var concurrencyBinding: Binding<Int> {
        Binding(
            get: { preferences.concurrencyLimit },
            set: { preferences.concurrencyLimit = $0; manager.setConcurrencyLimit($0) })
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.directoryURL = preferences.downloadDirectory
        if panel.runModal() == .OK, let url = panel.url {
            preferences.downloadDirectoryPath = url.path(percentEncoded: false)
        }
    }
}

private struct UpdaterSettingsTab: View {
    @Environment(Preferences.self) private var preferences
    @Environment(YTDLPUpdateChecker.self) private var updateChecker
    @State private var status: UpdateStatus?
    @State private var isWorking = false
    @State private var message: String?
    private let updater = BinaryUpdater()

    var body: some View {
        Form {
            Section("yt-dlp") {
                LabeledContent("Active binary", value: activeBinaryPath)
                if let status {
                    LabeledContent("Installed", value: status.currentVersion ?? String(localized: "unknown"))
                    LabeledContent("Latest version", value: status.latestVersion)
                }
                if let message {
                    Text(message).font(.callout).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Check for updates") { Task { await check() } }
                        .disabled(isWorking)
                    Button("Update yt-dlp") { Task { await update() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(isWorking || !(status?.updateAvailable ?? false))
                    if isWorking { ProgressView().controlSize(.small) }
                }
            }
            Section {
                Text("yt-dlp breaks every few weeks when YouTube changes. Updating downloads the latest version and verifies its checksum before installing it in Application Support.")
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await check() }
    }

    private var activeBinaryPath: String {
        BinaryLocator.standard().resolvedYTDLPURL?.path(percentEncoded: false) ?? String(localized: "Not found")
    }

    private func check() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await updater.checkForUpdate()
            status = result
            updateChecker.apply(result, preferences: preferences)   // keep the toolbar indicator in sync with this manual check (L12)
            message = result.updateAvailable ? String(localized: "An update is available.") : String(localized: "yt-dlp is up to date.")
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    private func update() async {
        isWorking = true
        defer { isWorking = false }
        do {
            let version = try await updater.performUpdate()
            preferences.lastUpdateCheck = .now
            message = String(localized: "Updated to \(version).")
            updateChecker.markUpToDate()   // dismiss the main-window indicator
            // Refresh the installed/latest display, but KEEP the prior status if the re-check hits a
            // transient blip — don't wipe the panel to nil with the failure invisible (N17).
            if let refreshed = try? await updater.checkForUpdate() { status = refreshed }
        } catch {
            message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}
