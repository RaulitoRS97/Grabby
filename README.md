<div align="center">
  <img src="assets/icon.png" width="160" alt="Grabby">
  <h1>Grabby</h1>
  <p><b>A native macOS app to download video and audio from YouTube — no fuss.</b></p>
</div>

<p align="center">
  <a href="https://github.com/RaulitoRS97/Grabby/releases/latest"><img src="https://img.shields.io/github/v/release/RaulitoRS97/Grabby?sort=semver&amp;label=release" alt="Latest release"></a>
  <a href="https://github.com/RaulitoRS97/Grabby/releases"><img src="https://img.shields.io/github/downloads/RaulitoRS97/Grabby/total?label=downloads" alt="Downloads"></a>
  <a href="https://github.com/RaulitoRS97/Grabby/releases/latest"><img src="https://img.shields.io/badge/macOS-26%2B-007AFF?logo=apple&amp;logoColor=white" alt="macOS 26+"></a>
  <a href="LICENSE"><img src="https://img.shields.io/github/license/RaulitoRS97/Grabby" alt="License: GPL v3"></a>
  <a href="https://github.com/RaulitoRS97/Grabby/stargazers"><img src="https://img.shields.io/github/stars/RaulitoRS97/Grabby" alt="Stars"></a>
</p>

<p align="center">
  <a href="https://github.com/RaulitoRS97/Grabby/releases/latest"><img src="https://img.shields.io/badge/Download-latest%20release-007AFF?style=for-the-badge&amp;logo=apple&amp;logoColor=white" alt="Download the latest release"></a>
</p>

<p align="center">
  <img src="assets/screenshot.png" width="760" alt="Grabby in action">
</p>

Grabby is a small, native **macOS GUI for [yt-dlp](https://github.com/yt-dlp/yt-dlp)**. Paste a video,
playlist, or channel URL, preview it, pick a format, and download it as **MP4/MKV** video or **MP3 / M4A /
Opus / FLAC / WAV** audio — with a queue, live progress, a searchable library, and an in-app updater. Built
with SwiftUI for macOS 26.

> Grabby is a thin wrapper: it bundles and drives `yt-dlp`, `ffmpeg`, `deno`, and an embedded Python. It
> implements no extraction itself.

## Terms of use

Grabby is intended for **personal use**. Download only content you have the right to download — your own
uploads, public-domain or Creative-Commons material, or anything you are otherwise permitted to save.
Downloading copyrighted material without permission may violate copyright law and the terms of service of
the site you download from. **You are solely responsible for how you use this tool**; the author is not
liable for misuse. Please respect creators and platform rules.

## Download

1. Grab `Grabby.dmg` from the [latest release](https://github.com/RaulitoRS97/Grabby/releases/latest).
2. Open the `.dmg` and drag **Grabby** into your Applications folder.

> Grabby is signed with a Developer ID and notarized by Apple, so it should open directly. If macOS blocks
> it, go to **System Settings → Privacy & Security** and click **“Open Anyway”**, or right-click the app →
> **Open**.

**Requirements:** macOS 26 (Tahoe) or later · Apple Silicon.

## Features

- Paste/analyze a URL and preview its metadata (title, channel, duration, thumbnail).
- Paste a **playlist or whole channel** URL to enumerate it and queue every video at once.
- Download **MP4 (H.264)** for broad QuickTime/Apple compatibility, with an opt-in **4K (AV1/VP9)** toggle
  and an **MKV** option, at 480p–2160p — or extract audio as **MP3 / M4A / Opus / FLAC / WAV**.
- Real-time progress (percent, speed, ETA), cancel/pause/resume, and a configurable queue (1–6 at once).
- Record **live streams**: stop whenever you want and what was recorded is saved, also if you quit Grabby.
- Library with a status sidebar (downloading / queued / completed / failed), search, and multi-select bulk
  actions. In-progress downloads stay on top, in playlist order.
- Per-download actions (row + right-click): open, reveal in Finder, copy link (or the error of a failed one),
  download again, remove, or **move the file to the Trash** (recoverable).
- Embed cover art, metadata, chapters, and subtitles; optional **SponsorBlock** segment removal.
- Configurable destination folder and filename scheme.
- In-app **yt-dlp updater** that verifies the download’s checksum before installing it.
- Completion notifications (one per list, not one per video) and a Dock progress bar / pending-count badge.
- Keeps the Mac awake while something downloads, and stops the queue, instead of failing every video, when the disk is
  full or YouTube refuses more downloads.
- Tells you when there is a new version of Grabby.
- **6-language interface** with an in-app picker (Settings → Language).

## Languages

The interface ships in **English, Español, Français, Deutsch, Português, and Italiano**, switchable in
**Settings → Language**. English and Spanish are first-class; French, German, Portuguese, and Italian are
machine-assisted — **native-speaker review is very welcome** (see [Contributing](#contributing)).

## Build from source

```sh
# 1. Fetch the bundled binaries (yt-dlp zipapp, embedded Python, ffmpeg, deno) into ./Vendor (~180 MB).
./fetch-binaries.sh

# 2. Open the project. A "Copy yt-dlp / ffmpeg / deno" Copy Files phase ships the Vendor/ binaries
#    (yt-dlp, ffmpeg, ffprobe, deno, and the python/ folder) into the app's Resources/bin.
open Grabby.xcodeproj

# 3. Build & run with ⌘R, or from the command line:
xcodebuild -scheme Grabby -destination 'platform=macOS' build
```

Requires **Xcode 26**. Running from Xcode before the Copy Files phase is set up? Set `GRABBY_BIN_DIR` in the
scheme to the absolute path of `./Vendor` and Grabby will find the binaries there.

**Distribution:** `./notarize.sh` builds a Release app, signs it (Developer ID + Hardened Runtime, helpers
signed inside-out), notarizes and staples it, and does the same with the installer, `build/Grabby.dmg`. See the
script header for the one-time setup.

## Third-party components & licenses

Grabby bundles several open-source components (binaries plus an embedded Python), unmodified except that the parts
of Python that yt-dlp doesn't use are left out. It is a separate work that merely invokes them as external processes.

| Component | License | Source |
|-----------|---------|--------|
| [yt-dlp](https://github.com/yt-dlp/yt-dlp) | [The Unlicense](https://github.com/yt-dlp/yt-dlp/blob/master/LICENSE) (public domain) | https://github.com/yt-dlp/yt-dlp |
| [FFmpeg](https://ffmpeg.org/) | GPL-3.0-or-later (this build: `--enable-gpl --enable-version3`) | Binaries: https://ffmpeg.martin-riedl.de · Source: https://ffmpeg.org/download.html |
| [Deno](https://deno.com/) | [MIT](https://github.com/denoland/deno/blob/main/LICENSE.md) | https://github.com/denoland/deno |
| [Python](https://www.python.org/) (CPython, embedded) | [PSF License](https://docs.python.org/3/license.html) | https://www.python.org |
| [mutagen](https://github.com/quodlibet/mutagen) (embeds metadata / cover art) | GPL-2.0-or-later | https://github.com/quodlibet/mutagen |

FFmpeg is licensed under **GPL-3.0-or-later** (the shipped build enables `--enable-gpl --enable-version3`);
the corresponding source for the exact build Grabby ships is available from the FFmpeg project and from the
build provider linked above. yt-dlp is public domain (The Unlicense); Deno is MIT; Python is under the PSF
License; mutagen is GPL-2.0-or-later. The embedded Python also bundles a few permissive helper libraries
(pycryptodomex, websockets, brotli, certifi, requests, urllib3) under their own BSD/MIT/Apache licenses.

## Contributing

Contributions are welcome — see [CONTRIBUTING](.github/CONTRIBUTING.md). The highest-value, lowest-effort
help is **reviewing the French / German / Portuguese / Italian translations** in
`Grabby/Localizable.xcstrings`.

## License

Grabby is licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE). This is
consistent with its GPL-licensed runtime dependencies (FFmpeg, and the Python `mutagen` library). Copyright
© 2026 RaulitoRS97. The bundled binaries (yt-dlp, FFmpeg, Deno, Python) remain under their own licenses
listed above.
