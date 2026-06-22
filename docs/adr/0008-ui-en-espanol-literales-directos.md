# 0008 — Spanish UI with inline literals (no String Catalog)

Status: Superseded by 0017 (2026-06-16) — the app is now localizable (String Catalog, English base, in-app
language picker). The original rationale below held while Grabby was a personal, Spanish-only app.

## Context

Grabby is a personal-use app for the author and his family, who are Spanish speakers. The UI was
entirely in English. The requirement is for the app to be shown in Spanish. There were two paths:

1. **String Catalog** (`Localizable.xcstrings`) + adding `es` to `knownRegions`/`CFBundleLocalizations`:
   externalizes the strings and would allow multiple languages, but requires touching the project
   configuration (regions, resources) and maintaining a layer of keys for a single-language app.
2. **Inline Spanish literals** in the SwiftUI/AppKit code itself.

## Decision

Translate all user-visible text to **Spanish literals directly in the code**. No String Catalog or
formal localization is added. The project convention is kept: the **code and comments remain in
English**; only the *displayed string* changes.

## Consequences

- Zero localization infrastructure: nothing to touch in `project.pbxproj` (consistent with the rule
  of not adding resources/regions by hand) and no keys to maintain.
- The app is not multilingual. If multiple languages were ever wanted, it would require migrating to
  a String Catalog (the current literals would serve as the base/key). Alternative **discarded**
  today as unnecessary for a monolingual personal app.
- **Known trade-off:** the standard system menus (Quit, Hide, Edit, Window…) provided by AppKit are
  only translated if the bundle declares the `es` localization; since it does not, those system
  menus may remain in English depending on the Mac's language. Grabby's own menus and text are in
  Spanish. This is accepted because the bulk of the interaction is the app's own content.
- Risk: a future agent might "correct" the Spanish text back to English, believing it to be a slip
  of the "code in English" rule. Mitigated by documenting it here and in `CLAUDE.md`.

## Tests

`PlaylistTests.downloadAllLabelIsPluralized` and `ComposerManagerStateTests.batchPlaylistFailureIsSurfaced`
pin Spanish text; reverting it to English makes the test trip.

## Code

Literals spread across `Grabby/Views/*`, `Grabby/Models/Enums.swift`, `OutputNaming.swift`,
`PlaylistMetadata.swift`, `Services/ErrorMessages.swift`, `Services/YTDLPService.swift` (messages),
`Services/Notifier.swift`, `GrabbyApp.swift` (menu commands).
