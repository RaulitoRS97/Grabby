# Grabby

Native macOS 26 app (SwiftUI, Swift 6) for downloading video (MP4) or audio (MP3) from YouTube.
Personal use. It is a **wrapper** over `yt-dlp` + `ffmpeg` + `deno`, embedded in the bundle.

## Absolute rules

- **Never** `git push` or touch remotes without permission.
- **Never** delete/overwrite files you did not create yourself without asking.
- **Never** edit `project.pbxproj` to **add code or tests** (Xcode 26 synchronized folders add them
  automatically). Editing specific *build settings* is allowed.
- **Never** pass user input through a shell: always **direct argv** to `Process` (invariant I1).
- **Never** run a downloaded binary without **verifying its checksum** (invariant I4).
- **Do not** touch `Vendor/` or the *Copy Files phase* (the human manages them).
- **Do not** commit if `xcodebuild build` does not pass. Docs are updated **before** the commit.
- Code, comments, and internal documentation in **English** (public repo). Interaction with the user (a
  Spanish speaker) stays in **Spanish**.

## Stack and commands

- Xcode 26 · Swift 6.3 · macOS 26.0 deployment · SwiftUI · SwiftData · Swift Testing.
- Bundle id `com.raul.Grabby`. Developer ID signing, Hardened Runtime, **no** App Sandbox.

| Command | What it does | Cost |
|---------|--------------|------|
| `xcodebuild -scheme Grabby -destination 'platform=macOS' build` | Compiles | safe |
| `xcodebuild -scheme Grabby -destination 'platform=macOS' test` | Tests | safe |
| `./fetch-binaries.sh` | Downloads yt-dlp (zipapp) + embedded Python + ffmpeg/deno to `Vendor/`, trims Python and stops if any doesn't work (ADR-0015). Afterwards, record a real live stream (ADR-0025) | **network** (~180 MB) |
| `./notarize.sh` | Sign + notarize + staple the app, then the same for `build/Grabby.dmg`, the installer | **network + Apple credentials** |

Do not move past a phase until it compiles cleanly (no errors or concurrency *warnings*).

## Core conventions

- **Swift 6 strict concurrency.** `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`: by default everything is
  `@MainActor`; background work (processes) lives in an `actor`. `Process`/`Pipe` are not `Sendable`:
  encapsulated in an actor; streams emit only `Sendable` types (`String`, `Sendable` structs).
- **SwiftData on MainActor** (`mainContext`). Live progress goes in an in-memory `@Observable`;
  only **state transitions** are persisted to SwiftData (avoids a write storm).
- **Subprocesses:** `Foundation.Process` + `readabilityHandler` → `AsyncThrowingStream`. **Never**
  `FileHandle.bytes.lines` (blocks the cooperative pool and hangs).
- **Liquid Glass** only on floating controls, never over lists. `GlassEffectContainer` to
  group; `.glassEffect()` last in the chain; tint only semantic (UI ADR-0004).
- **Error handling:** typed errors with a human message (`LocalizedError`); no `try?` that
  swallows relevant failures.
- **Naming:** descriptive, in English. Calibrated constants with a name (never an inline literal).
- **UI language:** **user-visible** text is localizable via String Catalog, base **English**, with an
  in-app language picker (ADR-0017, which supersedes ADR-0008). Code and comments stay in English.
- **Commits:** Conventional Commits. The commit includes **code + docs together**. No `git push`.

## Where to look

Not loaded by default: read the one you need.

- [docs/estructura.md](docs/estructura.md) — file tree: what each file does. **Update it** when adding, removing or
  repurposing one.
- [docs/pruebas.md](docs/pruebas.md) — test index: what each guardian pins and the sabotage that makes it fail. **Read
  its entry** before changing a behaviour or a test; update it with them.
- [docs/invariantes.md](docs/invariantes.md) — security invariants (do not remove without discussion) and constants.
- [docs/adr/](docs/adr/README.md) — why things are as they are, and what was discarded.

## Imports

@docs/documentacion.md
