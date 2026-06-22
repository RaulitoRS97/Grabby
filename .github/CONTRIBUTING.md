# Contributing to Grabby

Thanks for your interest! Grabby is a small, personal-but-public macOS app, and contributions are welcome.

## The most useful thing right now: translation review

The UI ships in 6 languages via a String Catalog (`Grabby/Localizable.xcstrings`). **English and Spanish are
first-class; French, German, Portuguese, and Italian are machine-assisted.** If you're a native speaker,
reviewing/correcting those translations is the highest-value, lowest-effort contribution: open
`Grabby/Localizable.xcstrings` in Xcode, fix the strings for your language, and send a PR.

## Building

You need **macOS 26+** and **Xcode 26**.

```sh
./fetch-binaries.sh        # downloads yt-dlp, ffmpeg, deno, embedded Python into ./Vendor (~180 MB)
open Grabby.xcodeproj      # ⌘R to run, ⌘U to test
```

`./Vendor` is gitignored (large, regenerable). See the README's "Build from source" for the Copy Files phase
and the `GRABBY_BIN_DIR` dev shortcut.

## Pull requests

- Keep changes focused and the build green: `xcodebuild -scheme Grabby -destination 'platform=macOS' build`
  and the test suite.
- Match the existing code style: Swift 6 strict concurrency; **code and comments in English**.
- New user-facing strings go through the String Catalog (`Text("…")` / `String(localized:)`), English base.
- Commit messages follow **[Conventional Commits](https://www.conventionalcommits.org/)** (`feat:`, `fix:`,
  `docs:`, `chore:`…).

## Reporting bugs / requesting features

Use the issue templates. For a download bug, include your macOS version and the error Grabby shows (omit
anything personal).
