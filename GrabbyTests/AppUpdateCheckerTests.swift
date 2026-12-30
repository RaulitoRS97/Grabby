//
//  AppUpdateCheckerTests.swift
//  GrabbyTests
//
//  ADR-0026 guardians: whoever has an old Grabby is told, on every launch until they update, and nobody else is.
//

import Foundation
import Synchronization
import Testing
@testable import Grabby

@MainActor
struct AppUpdateCheckerTests {

    private func makePreferences() -> (Preferences, () -> Void) {
        let name = FileManager.default.temporaryDirectory.appending(path: "grabby-test-\(UUID().uuidString)").path
        let defaults = UserDefaults(suiteName: name)!
        return (Preferences(defaults: defaults), { defaults.removePersistentDomain(forName: name) })
    }

    private let now = Date(timeIntervalSince1970: 1_700_000_000)

    /// Compared as numbers, not as text, and only a newer one counts: a build under test is ahead.
    @Test(arguments: [("1.0.2", "v1.0.3", "1.0.3"), ("1.0.9", "v1.0.10", "1.0.10"), ("1.0", "v1.0.3", "1.0.3"),
                      ("1.0.3", "v1.0.3", nil), ("1.1.0", "v1.0.9", nil)])
    func onlyANewerVersionIsAnnounced(installed: String, published: String, announced: String?) async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let checker = AppUpdateChecker(currentVersion: installed, latestVersion: { published })
        await checker.runIfDue(preferences: prefs, now: now)
        #expect(checker.newVersion == announced)
        #expect(prefs.lastAppUpdateCheck == (announced == nil ? now : nil))
    }

    /// The notice lives in memory, so the next launch has to find it again, not wait for a week.
    @Test func theNoticeIsBackOnTheNextLaunch() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        for day in [0.0, 1, 3] {
            let checker = AppUpdateChecker(currentVersion: "1.0.2", latestVersion: { "v1.0.3" })
            await checker.runIfDue(preferences: prefs, now: now + day * 86_400)
            #expect(checker.newVersion == "1.0.3")
        }
    }

    /// Every time Grabby comes to the front it checks: with the notice already up, there is nothing to ask.
    @Test func onceFoundItIsNotAskedAgain() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let asked = Mutex(0)
        let checker = AppUpdateChecker(currentVersion: "1.0.2", latestVersion: { asked.withLock { $0 += 1 }; return "v1.0.3" })
        for _ in 1...3 { await checker.runIfDue(preferences: prefs, now: now) }
        #expect(asked.withLock { $0 } == 1 && checker.newVersion == "1.0.3")
    }

    @Test func nothingIsAskedBeforeAWeekNorSavedAfterAFailure() async {
        let (prefs, cleanup) = makePreferences()
        defer { cleanup() }
        let offline = AppUpdateChecker(currentVersion: "1.0.2", latestVersion: { throw URLError(.notConnectedToInternet) })
        await offline.runIfDue(preferences: prefs, now: now)
        #expect(offline.newVersion == nil && prefs.lastAppUpdateCheck == nil)

        // Not a second before the whole interval, and not later.
        let week = Double(Constants.updateCheckIntervalDays) * 86_400
        for (elapsed, announced) in [(week - 1, nil), (week, "1.0.3")] {
            prefs.lastAppUpdateCheck = now - elapsed
            let checker = AppUpdateChecker(currentVersion: "1.0.2", latestVersion: { "v1.0.3" })
            await checker.runIfDue(preferences: prefs, now: now)
            #expect(checker.newVersion == announced)
        }
    }

    /// Each with its own: a yt-dlp update done by hand must not delay this notice (ADR-0026).
    @Test func theDatesOfBothChecksSurviveARelaunch() {
        let name = FileManager.default.temporaryDirectory.appending(path: "grabby-test-\(UUID().uuidString)").path
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let before = Preferences(defaults: defaults)
        before.lastAppUpdateCheck = now
        before.lastUpdateCheck = now + 3600
        let after = Preferences(defaults: defaults)
        #expect(after.lastAppUpdateCheck == now && after.lastUpdateCheck == now + 3600)
    }
}
