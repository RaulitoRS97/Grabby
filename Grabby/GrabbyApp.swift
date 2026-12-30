//
//  GrabbyApp.swift
//  Grabby
//
//  App entry point. Owns the SwiftData ModelContainer, the DownloadManager and Preferences (shared
//  via the environment), and kills any live child processes on quit (invariant I3).
//

import SwiftUI
import SwiftData
import AppKit
import Combine

/// Terminates child processes when the app quits (invariant I3) — they would otherwise be reparented
/// to launchd and keep running.
final class AppDelegate: NSObject, NSApplicationDelegate {
    var downloadManager: DownloadManager?

    func applicationWillTerminate(_ notification: Notification) {
        ChildProcessRegistry.shared.terminateAll()
        downloadManager?.saveRecordingsBeforeQuitting()
        // Reset the Dock tile deterministically: quitting mid-batch otherwise leaves the progress bar/
        // badge on the icon through teardown, since SummaryFooter.onDisappear only clears it when idle
        // (coderreview #21).
        DockProgress.update(fraction: nil, pending: 0)
    }
}

/// Keeps the Mac from going to sleep by itself while something downloads. The screen can still turn off, and
/// closing the lid or choosing Sleep still work.
private final class SleepPreventer {
    private var activity: (any NSObjectProtocol)?

    func setBusy(_ busy: Bool) {
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = busy ? ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Downloading") : nil
    }
}

@main
struct GrabbyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    private let modelContainer: ModelContainer
    @State private var preferences: Preferences
    @State private var downloadManager: DownloadManager
    @State private var updateChecker = YTDLPUpdateChecker()
    @State private var appUpdateChecker = AppUpdateChecker()
    /// The check in progress. Launching also activates the app, which would ask twice.
    @State private var updateCheck: Task<Void, Never>?

    init() {
        let container: ModelContainer
        do {
            container = LibraryStore.isTestHost
                ? try ModelContainer(for: DownloadJob.self,
                                     configurations: ModelConfiguration(isStoredInMemoryOnly: true))
                : try LibraryStore.makeContainer()
        } catch {
            fatalError("Failed to create the SwiftData ModelContainer: \(error)")
        }
        modelContainer = container

        let prefs = LibraryStore.isTestHost
            ? Preferences(defaults: UserDefaults(suiteName: "com.raul.Grabby.test-host") ?? .standard)
            : Preferences()
        _preferences = State(initialValue: prefs)
        _downloadManager = State(initialValue: DownloadManager(
            modelContext: container.mainContext,
            service: YTDLPService(),
            notifier: UserNotificationNotifier(),
            concurrencyLimit: prefs.concurrencyLimit,
            paused: prefs.isPaused,
            setBusy: SleepPreventer().setBusy))
    }

    /// Weekly background checks so the toolbar can flag a new Grabby or yt-dlp.
    private func checkForUpdates() {
        guard updateCheck == nil else { return }
        updateCheck = Task {
            await appUpdateChecker.runIfDue(preferences: preferences)
            await updateChecker.runIfDue(preferences: preferences)
            updateCheck = nil
        }
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(downloadManager)
                .environment(preferences)
                .environment(updateChecker)
                .environment(appUpdateChecker)
                .task {
                    appDelegate.downloadManager = downloadManager
                    // On its own: it doesn't return until the user answers, and nothing else depends on it.
                    Task { await UserNotificationNotifier.requestAuthorization() }
                    // Install global args BEFORE resuming jobs so resumed downloads use them.
                    await downloadManager.applyGlobalArguments(YTDLPGlobalOptions.arguments(
                        rateLimitKBps: preferences.rateLimitKBps,
                        removeSponsorSegments: preferences.removeSponsorSegments))
                    downloadManager.startNetworkWatching()
                    downloadManager.resumeInterruptedJobs()
                    // Watch the download folders so a file deleted/moved in Finder updates the library
                    // live; the initial scan also catches deletions made while Grabby was closed (ADR-0019).
                    downloadManager.startFileWatching()
                    checkForUpdates()
                }
                // Belt-and-suspenders: re-scan whenever Grabby regains focus, covering anything FSEvents
                // might miss (unmounted volume, coalescing edge) while the app was in the background.
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    downloadManager.revalidateMissingFiles()
                    checkForUpdates()   // an app left open for weeks never launches again
                }
        }
        .defaultSize(width: 720, height: 680)
        .modelContainer(modelContainer)
        .commands {
            CommandGroup(after: .saveItem) {
                Button("Open downloads folder") {
                    NSWorkspace.shared.open(preferences.downloadDirectory)
                }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            }
            CommandGroup(replacing: .help) {
                Link("yt-dlp documentation",
                     destination: URL(string: "https://github.com/yt-dlp/yt-dlp")!)
            }
        }

        Settings {
            SettingsView()
                .environment(downloadManager)
                .environment(preferences)
                .environment(updateChecker)
        }
    }
}
