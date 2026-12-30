//
//  AppUpdateChecker.swift
//  Grabby
//
//  Tells the user that there is a newer Grabby, which is the only way some fixes can reach them: the yt-dlp
//  updater replaces yt-dlp alone. It only points to the download page (ADR-0026).
//

import Foundation
import Observation

@MainActor
@Observable
final class AppUpdateChecker {

    nonisolated static let repository = "RaulitoRS97/Grabby"
    static let downloadPage = URL(string: "https://github.com/\(repository)/releases/latest")!

    /// Set once a Grabby newer than this one is known to exist — drives the toolbar button.
    private(set) var newVersion: String?

    private let currentVersion: String
    private let latestVersion: @Sendable () async throws -> String

    /// Both are injected so tests can compare any two versions without the network.
    init(currentVersion: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
         latestVersion: @escaping @Sendable () async throws -> String = {
             try await BinaryUpdater().latestRelease(of: AppUpdateChecker.repository)
         }) {
        self.currentVersion = currentVersion
        self.latestVersion = latestVersion
    }

    /// Same rhythm as the yt-dlp check, but with a date of its own: one failing or being done by hand must not
    /// delay the other. While a new version waits, the date isn't saved, so every launch shows it again.
    func runIfDue(preferences: Preferences, now: Date = .now) async {
        guard newVersion == nil,
              YTDLPUpdateChecker.isDue(lastCheck: preferences.lastAppUpdateCheck, now: now,
                                       intervalDays: Constants.updateCheckIntervalDays),
              let tag = try? await latestVersion() else { return }
        let latest = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        // Newer, not just different: a build under test is ahead of the published one.
        if currentVersion.compare(latest, options: .numeric) == .orderedAscending {
            newVersion = latest
        } else {
            preferences.lastAppUpdateCheck = now
        }
    }
}
