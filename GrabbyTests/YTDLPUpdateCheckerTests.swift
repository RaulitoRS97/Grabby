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
import Synchronization
import Testing
@testable import Grabby

@MainActor
struct YTDLPUpdateCheckerTests {

    /// Volatile Preferences backed by a throwaway UserDefaults suite (no pollution of standard).
    private func makePreferences() -> (Preferences, () -> Void) {
        let name = FileManager.default.temporaryDirectory.appending(path: "grabby-test-\(UUID().uuidString)").path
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

    /// The date isn't saved while an update waits: the indicator lives in memory, and a user who quits without
    /// installing it wouldn't see it again for a week.
    @Test func runIfDueFlagsOnEveryLaunchUntilInstalled() async {
        let (prefs, cleanup) = makePreferences()      // lastUpdateCheck nil ⇒ due
        defer { cleanup() }
        for day in [0.0, 1, 3] {
            let checker = YTDLPUpdateChecker(check: {
                UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09")
            })
            await checker.runIfDue(preferences: prefs, now: now + day * 86_400)
            #expect(checker.updateAvailable)
            #expect(checker.latestVersion == "2026.06.10")
        }
    }

    /// Nor when it was Settings that found it, days after a check that found nothing.
    @Test func anUpdateFoundInSettingsIsShownOnTheNextLaunch() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        prefs.lastUpdateCheck = now
        let update = UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09")
        YTDLPUpdateChecker(check: { update }).apply(update, preferences: prefs)
        let nextLaunch = YTDLPUpdateChecker(check: { update })
        await nextLaunch.runIfDue(preferences: prefs, now: now + 86_400)
        #expect(nextLaunch.updateAvailable)
    }

    /// The indicator agrees with what the user has just seen in Settings, both ways.
    @Test func aCheckInSettingsSetsAndClearsTheIndicator() {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let checker = YTDLPUpdateChecker(check: { throw URLError(.notConnectedToInternet) })
        checker.apply(UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09"), preferences: prefs)
        #expect(checker.updateAvailable && checker.latestVersion == "2026.06.10")
        checker.apply(UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.10"), preferences: prefs)
        #expect(!checker.updateAvailable && checker.latestVersion == nil)
    }

    /// Grabby coming to the front runs the check too: with the update already flagged, there is nothing to ask.
    @Test func onceFlaggedItIsNotAskedAgain() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let asked = Mutex(0)
        let checker = YTDLPUpdateChecker(check: {
            asked.withLock { $0 += 1 }
            return UpdateStatus(latestVersion: "2026.06.10", currentVersion: "2026.06.09")
        })
        for _ in 1...3 { await checker.runIfDue(preferences: prefs, now: now) }
        #expect(asked.withLock { $0 } == 1 && checker.updateAvailable)
    }

    @Test func aFailedCheckIsNotSaved() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let offline = YTDLPUpdateChecker(check: { throw URLError(.notConnectedToInternet) })
        await offline.runIfDue(preferences: prefs, now: now)
        #expect(!offline.updateAvailable && prefs.lastUpdateCheck == nil)      // the next launch tries again
    }

    @Test func runIfDueDoesNothingWhenNotDue() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let lastCheck = now - (Double(Constants.updateCheckIntervalDays) * 86_400 - 1)   // one second short ⇒ not due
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
        prefs.lastUpdateCheck = now - Double(Constants.updateCheckIntervalDays) * 86_400   // exactly due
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
