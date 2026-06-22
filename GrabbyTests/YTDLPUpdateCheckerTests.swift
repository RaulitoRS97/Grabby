//
//  YTDLPUpdateCheckerTests.swift
//  GrabbyTests
//
//  Guardians for the weekly background yt-dlp update check that drives the main-window indicator.
//  `isDue` is the behavioral boundary guardian for Constants.updateCheckIntervalDays; runIfDue is
//  exercised with an injected check closure (no network). Sabotage: drop the interval gate (always
//  check) or stop flipping the flag → these fail.
//

import Foundation
import Testing
@testable import Grabby

@MainActor
struct YTDLPUpdateCheckerTests {

    /// Volatile Preferences backed by a throwaway UserDefaults suite (no pollution of standard).
    private func makePreferences() -> (Preferences, () -> Void) {
        let name = "grabby-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        return (Preferences(defaults: defaults), { defaults.removePersistentDomain(forName: name) })
    }

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    // MARK: isDue — the boundary guardian for updateCheckIntervalDays

    @Test func isDueBoundary() {
        let days = Constants.updateCheckIntervalDays
        let interval = Double(days) * 86_400
        #expect(YTDLPUpdateChecker.isDue(lastCheck: nil, now: now, intervalDays: days))                      // never checked
        #expect(YTDLPUpdateChecker.isDue(lastCheck: now.addingTimeInterval(-interval), now: now, intervalDays: days)) // exactly due
        #expect(!YTDLPUpdateChecker.isDue(lastCheck: now.addingTimeInterval(-(interval - 1)), now: now, intervalDays: days)) // 1s short
    }

    // MARK: runIfDue

    @Test func runIfDueFlagsAndStampsWhenDue() async {
        let (prefs, cleanup) = makePreferences()      // lastUpdateCheck nil ⇒ due
        defer { cleanup() }
        let checker = YTDLPUpdateChecker(check: {
            UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09")
        })
        await checker.runIfDue(preferences: prefs, now: now)
        #expect(checker.updateAvailable)
        #expect(checker.latestVersion == "2026.06.10")
        #expect(prefs.lastUpdateCheck == now)
    }

    @Test func runIfDueDoesNothingWhenNotDue() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let lastCheck = now.addingTimeInterval(-3600)  // 1h ago ⇒ not due
        prefs.lastUpdateCheck = lastCheck
        let checker = YTDLPUpdateChecker(check: {
            UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09")  // would flag if checked
        })
        await checker.runIfDue(preferences: prefs, now: now)
        #expect(!checker.updateAvailable)              // skipped → not flagged…
        #expect(prefs.lastUpdateCheck == lastCheck)    // …and the stamp is untouched
    }

    @Test func runIfDueDoesNotFlagWhenUpToDate() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let checker = YTDLPUpdateChecker(check: {
            UpdateStatus(latestVersion: "2026.06.09", currentVersion: "2026.06.09")  // same ⇒ not available
        })
        await checker.runIfDue(preferences: prefs, now: now)
        #expect(!checker.updateAvailable)
        #expect(prefs.lastUpdateCheck == now)          // a successful check still stamps
    }

    @Test func markUpToDateClearsTheFlag() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let checker = YTDLPUpdateChecker(check: {
            UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09")
        })
        await checker.runIfDue(preferences: prefs, now: now)
        #expect(checker.updateAvailable)
        checker.markUpToDate()
        #expect(!checker.updateAvailable)
    }
}
