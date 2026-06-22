# 0017 — Localizable UI (String Catalog, English base, in-app language picker)

Status: Accepted (2026-06-16) — supersedes 0008

## Context

ADR-0008 chose a Spanish-only UI with hardcoded string literals (no String Catalog), because Grabby was
a personal, monolingual app. Making the project public (English README, GPL-3.0) to reach more users
turns a single hardcoded language into a barrier: most potential users don't read Spanish, and there was
no way to offer the app in other languages.

## Decision

Localize the UI with a **String Catalog** (`Grabby/Localizable.xcstrings`), development/base language
**English**, plus an in-app **language picker** in Settings.

- Every user-facing string was re-keyed from Spanish to English. `Text(...)`/`Label(...)`/`Section(...)`
  literals auto-localize via `LocalizedStringKey`; plain `String` values shown to the user use
  `String(localized:)`.
- The catalog ships **en** (base) + **es, fr, de, pt, it**. The original Spanish strings became the `es`
  translations (real quality); fr/de/pt/it are machine-assisted, best-effort, pending native review.
- The Settings picker writes `AppleLanguages` in `UserDefaults` (or clears it for "System default") and
  the app **relaunches** to apply it. macOS reads `AppleLanguages` at launch to pick the `.lproj`, and
  SwiftUI's `LocalizedStringKey` resolves against the bundle's preferred localization — NOT against
  `\.environment(\.locale)` — so a relaunch (not just a locale-env injection) is required. The app is not
  sandboxed (ADR-0003), so a programmatic relaunch (`NSWorkspace.openApplication` + `NSApp.terminate`) is
  allowed.

## Consequences

- The app reaches a far wider audience; users pick their language regardless of the system one.
- Existing Spanish users keep Spanish automatically (system locale `es` → `es.lproj`).
- New strings must be added to the catalog. Xcode (the IDE) auto-extracts English keys on build; the CLI
  build does NOT write them back, so translations are hand-maintained in the `.xcstrings`.
- Interpolated keys use printf specifiers (`\(count)` → `%lld`, `\(str)` → `%@`), matching what Xcode
  extracts, so the hand-authored catalog keys line up with the runtime keys.
- fr/de/pt/it are best-effort (one `pt` locale chosen; simple plurals) and flagged for community review in
  the README. Language **endonyms** in the picker (English, Español, …) use `Text(verbatim:)` so they
  aren't themselves localized.
- Discarded: a live (no-relaunch) switch via a `Bundle` swizzle — more code and more fragile than the
  robust relaunch; rejected for maintainability.

## Note (2026-06-16) — runtime `String`s silently bypass the catalog (verbatim gotcha)

SwiftUI auto-localizes a `Text`/`Label`/`.help` argument **only when it is a string *literal*** (which the
compiler resolves to `LocalizedStringKey`). The moment the argument is a *runtime* `String` — a `??`
fallback (`label ?? "Download the whole playlist"`) or a `?:` **ternary of literals**
(`isPaused ? "Resume" : "Pause"`) — overload resolution picks the verbatim `StringProtocol` initializer and
the catalog is **skipped**, even when the key exists and is fully translated. Symptom: the string renders in
the **base English** regardless of the chosen language (e.g. the playlist button flashed English until the
count arrived and the `String(localized:)`-built label replaced it). Worse, Xcode's extractor *does* pick up
the literals, so the key sits translated in the catalog looking correct while never being used.

**Rule:** never hand a bare string literal to `Text`/`Label`/`.help`/`Button` through a `??` or `?:`. Wrap
each branch/fallback in `String(localized:)` (e.g. `isPaused ? String(localized: "Resume") : String(localized: "Pause")`).
A literal interpolated *inside* a `String(localized:)` (e.g. the `"…video\(n == 1 ? "" : "s")"` plural hack)
is fine — that path is already localized. Fixed at the known sites: the playlist "Download the whole
playlist" fallback, the pause/resume toolbar label + tooltip, the yt-dlp update tooltip fallback, and the
`DownloadRow` "Failed" fallback.

## Tests

- `PlaylistTests.downloadAllLabelIsPluralized`: 1 → `String(localized: "Download 1 video")`; 5 →
  `String(localized: "Download all \(5) videos")` (interpolated, so its `%lld` key matches the code's).
  Sabotage: drop the singular/plural branch → trips.
- `ErrorMessagesTests`: each stderr maps to `String(localized: "<exact message>")`, locale-agnostic — both
  sides resolve through the same active locale, so the assertion holds in any language. Sabotage: map a
  pattern to the wrong message → trips.
- Guardians that previously asserted hardcoded Spanish UI text now compare against `String(localized:)` of
  the same key, so they pass under any active locale instead of pinning one language.
- `PreferencesLanguageTests`: the picker writes `AppleLanguages = [code]`; "system" clears the override
  (back to the macOS language); `appLanguage`'s `didSet` persists the choice AND applies the override, and a
  fresh `Preferences` restores it. Sabotage: drop `applyAppleLanguages` from `didSet`, or mis-set the key → trips.
- `LocalizationCatalogTests`: reads the source `.xcstrings` and asserts no translation carries MORE printf
  specifiers than its key (covers all bundled languages, not just the active one). Sabotage: re-add the orphan
  `%@` that the es/fr/it/pt of "%lld selected" once had → trips.

## Code

`Grabby/Localizable.xcstrings` (the catalog), `Grabby/Models/Preferences.swift` (`appLanguage` +
`applyAppleLanguages`), `Grabby/Views/SettingsView.swift` (language picker + relaunch), and the re-keyed
UI literals across `Grabby/`.
