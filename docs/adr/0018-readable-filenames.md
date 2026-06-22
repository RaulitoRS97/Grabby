# 0018 — Readable filenames (drop `--restrict-filenames`)

Status: Accepted (2026-06-16)

## Context

Since Phase 2, Grabby passed `--restrict-filenames` to every download (the original invariant I2). That flag
replaces spaces with `_`, forces ASCII, and strips parentheses/`&`/accents, so a video titled
"BAD BUNNY - LA MuDANZA (Video Oficial)" landed on disk as `BAD_BUNNY_-_LA_MuDANZA_Video_Oficial.mp4`. For a
personal macOS app that's just ugly — users expect the natural, readable name.

The flag's stated security rationale was "prevent a malicious title from controlling the path". On review,
that protection does **not** actually come from `--restrict-filenames`.

## Decision

**Drop `--restrict-filenames`.** Filenames keep the title's spaces, parentheses, and accents (still
byte-truncated to `Constants.outputFilenameMaxTitleBytes`).

Path safety is provided by mechanisms that remain in place:
- yt-dlp's **default** sanitization already replaces OS-illegal characters and path separators, so a title
  can't create subdirectories or contain a raw `/`.
- Grabby's `-o` is **RELATIVE** inside a per-job sandbox (`-P home:<sandbox>`, ADR-0016), so a title can't
  inject an absolute path or escape the destination folder.

So the "malicious title controls the path" risk is covered by the sandbox + relative `-o` + yt-dlp's
defaults — not by `--restrict-filenames`, which only added ASCII/shell portability on top.

## Consequences

- Files have natural, readable names: `BAD BUNNY - LA MuDANZA (Video Oficial) [id].mp4`.
- **No security regression**: path traversal / absolute-path injection is still impossible (relative `-o` +
  sandbox + yt-dlp default). What's lost is only ASCII-only **portability** (FAT32, shell-friendliness):
  names may now carry spaces, accents, emoji, and parentheses — fine on APFS, slightly less portable to
  other filesystems and needing quoting in a shell. Acceptable for a personal macOS app.
- The byte-length cap (`outputFilenameMaxTitleBytes` via the `.NB` modifier) matters *more* now, since
  multi-byte characters are allowed; it still keeps names under the APFS 255-byte limit.
- **Invariant I2 is reframed** (not deleted): it now names the path-safety guarantee (relative `-o` +
  sandbox) it always actually protected, and records that filenames are intentionally unrestricted.
- Minor cosmetic edge: a `:` in a title is shown as `/` by Finder (macOS legacy display), harmless.
- **Discarded** alternative: a Settings toggle ("safe filenames" on/off). Rejected for simplicity — the
  user wants readable names always; a toggle adds UI + state for a preference no one would flip back.

## Tests

- `YTDLPArgumentsTests.downloadArgumentsKeepReadableFilenames`: the download argv carries **no**
  `--restrict-filenames`. Sabotage: re-add the flag → trips.
- Path safety stays guarded by `sandboxIsolatesDownloadViaHomePathAndRelativeOutput` (the `-o` is relative,
  inside `-P home:`), and `homePathEscapesPercentForTemplateSafety` (N7). The byte cap stays guarded by
  `OutputNamingTests`.

## Code

`Grabby/Services/YTDLPService.swift` (`downloadArguments` — the flag is removed).
