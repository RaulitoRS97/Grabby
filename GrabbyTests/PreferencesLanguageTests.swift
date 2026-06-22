//
//  PreferencesLanguageTests.swift
//  GrabbyTests
//
//  Guardians for the in-app language override (ADR-0017). macOS reads `AppleLanguages` at launch to
//  pick the `.lproj`, so the picker's job is: persist the choice AND write/clear that override.
//

import Foundation
import Testing
@testable import Grabby

@MainActor
struct PreferencesLanguageTests {

    private func freshDefaults() -> UserDefaults {
        let suite = "grabby-lang-test-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: suite)!
        d.removePersistentDomain(forName: suite)   // start empty
        return d
    }

    // A concrete language writes AppleLanguages = [code] so the next launch loads that .lproj.
    @Test func applyingALanguageWritesTheOverride() {
        let d = freshDefaults()
        Preferences.applyAppleLanguages("es", to: d)
        #expect(d.stringArray(forKey: "AppleLanguages") == ["es"])
    }

    // "system" REMOVES the app's override so it follows the macOS language again — not [""] or ["system"].
    // (We can't assert `object(forKey:) == nil`: a suite UserDefaults falls back to NSGlobalDomain's real
    // AppleLanguages, so we assert the forced ["fr"] override is no longer in effect.)
    @Test func systemClearsTheOverride() {
        let d = freshDefaults()
        d.set(["fr"], forKey: "AppleLanguages")
        #expect(d.stringArray(forKey: "AppleLanguages") == ["fr"])   // override in place
        Preferences.applyAppleLanguages("system", to: d)
        #expect(d.stringArray(forKey: "AppleLanguages") != ["fr"])   // override removed → back to system
    }

    // Setting the picker persists the choice AND applies the override in one didSet, and a fresh
    // Preferences from the same defaults restores it. Sabotage: drop applyAppleLanguages from didSet → fails.
    @Test func appLanguageDidSetPersistsAndApplies() {
        let d = freshDefaults()
        let prefs = Preferences(defaults: d)
        prefs.appLanguage = "de"
        #expect(d.string(forKey: "appLanguage") == "de")            // persisted choice
        #expect(d.stringArray(forKey: "AppleLanguages") == ["de"])  // override applied
        #expect(Preferences(defaults: d).appLanguage == "de")       // restored on next launch
    }

    // Default is "system" (follow macOS) when nothing was ever chosen.
    @Test func defaultsToSystem() {
        #expect(Preferences(defaults: freshDefaults()).appLanguage == "system")
    }
}
