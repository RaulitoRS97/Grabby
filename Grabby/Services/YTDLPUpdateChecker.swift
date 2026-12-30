//
//  YTDLPUpdateChecker.swift
//  Grabby
//
//  Drives the weekly yt-dlp update CHECK so the main window can show an "update available" indicator
//  WITHOUT the user opening Settings. It only compares versions and flips a flag — the actual
//  download/verify/install stays the explicit Settings action, so the I4/I5 guarantees (checksum +
//  Mach-O verified before activation) are never bypassed by a background process (ADR-0006).
//

import Foundation
import Observation

/// Which Settings tab to show. Bound to the Settings `TabView` so the toolbar indicator can deep-link
/// straight to the yt-dlp updater instead of landing on General.
nonisolated enum SettingsTab: Hashable, Sendable {
    case general
    case ytdlp
}

@MainActor
@Observable
final class YTDLPUpdateChecker {

    /// True once a newer yt-dlp than the active one is known to exist — drives the toolbar indicator.
    private(set) var updateAvailable = false
    /// Latest version string from the most recent check (for display).
    private(set) var latestVersion: String?
    /// The Settings tab to show. The indicator sets it to `.ytdlp` so opening Settings lands there.
    var settingsTab: SettingsTab = .general

    private let check: @Sendable () async throws -> UpdateStatus

    /// `check` is injected so tests can supply a canned result without hitting the network.
    init(check: @escaping @Sendable () async throws -> UpdateStatus = { try await BinaryUpdater().checkForUpdate() }) {
        self.check = check
    }

    /// True when `lastCheck` is at least `intervalDays` old (or never checked). Pure + testable — the
    /// behavioral guardian for `Constants.updateCheckIntervalDays`.
    nonisolated static func isDue(lastCheck: Date?, now: Date, intervalDays: Int) -> Bool {
        guard let lastCheck else { return true }
        return now.timeIntervalSince(lastCheck) >= Double(intervalDays) * 86_400
    }

    /// At launch, and when Grabby comes to the front: if the weekly interval has elapsed, check GitHub in the background and record the
    /// result so the UI can show the indicator. Best-effort — a network failure is swallowed and
    /// leaves `lastUpdateCheck` untouched, so the next launch retries rather than waiting a week. So does an
    /// update that waits to be installed: the indicator lives in memory, and the next launch must show it again.
    func runIfDue(preferences: Preferences, now: Date = .now) async {
        guard !updateAvailable, Self.isDue(lastCheck: preferences.lastUpdateCheck, now: now,
                         intervalDays: Constants.updateCheckIntervalDays) else { return }
        guard let status = try? await check() else { return }
        updateAvailable = status.updateAvailable
        latestVersion = status.latestVersion
        if !status.updateAvailable { preferences.lastUpdateCheck = now }
    }

    /// Dismiss the indicator — called after a successful manual update.
    func markUpToDate() {
        updateAvailable = false
    }

    /// Apply the result of an on-demand check (Settings → "Buscar actualizaciones") so the toolbar
    /// indicator agrees with what the user just saw, instead of only reflecting the weekly auto-check (L12).
    /// The next launch has to ask again, as in `runIfDue`, or the indicator wouldn't return.
    func apply(_ status: UpdateStatus, preferences: Preferences) {
        updateAvailable = status.updateAvailable
        if status.updateAvailable { preferences.lastUpdateCheck = nil }
        latestVersion = status.updateAvailable ? status.latestVersion : nil
    }
}
