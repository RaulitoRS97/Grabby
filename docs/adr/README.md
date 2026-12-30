# Architecture Decision Records — Grabby

Record of architecture decisions whose rationale is **not derivable from the code**. Language: English.

## Format (simplified Nygard)

```
# NNNN — Title
Status: Accepted (date)   [or "Superseded by NNNN" / "Deprecated"]
## Context       — what problem motivated it
## Decision      — what was done
## Consequences  — what it implies, what trade-offs, what was discarded (and why)
## Tests         — (optional) what hardens it
## Code          — (optional) where it materializes (file, not line)
```

## When to add one

Create an ADR **only** if the decision has a rationale a reader could not deduce from the code (a
trade-off, a discarded alternative, a bug that motivated something). If it merely describes what the
code does, it belongs in `docs/estructura.md` or a changelog: **it is not an ADR**.

- ~1 page (≤ ~80 lines). Don't pad. Not one ADR per commit nor per cosmetic polish.
- Refinement of an ADR → amendment/Note **within** that ADR, not a new one.
- Never deleted or renumbered. If something becomes obsolete: change its Status and create the ADR
  that supersedes it, citing it.
- **Discarded** decisions are also documented, with their rationale.

## Index

| # | Title | Status |
|---|--------|--------|
| [0001](0001-wrapper-binarios-externos.md) | Wrapper over external binaries instead of reimplementing extraction | Accepted |
| [0002](0002-deno-runtime-js-embebido.md) | Deno as embedded JS runtime | Accepted |
| [0003](0003-sin-sandbox-developer-id.md) | No App Sandbox; Developer ID distribution + notarization | Accepted |
| [0004](0004-h264-quicktime-por-defecto.md) | H.264/QuickTime by default, with a toggle for 4K | Accepted |
| [0005](0005-progreso-progress-template.md) | Progress parsing with `--progress-template` | Accepted |
| [0006](0006-actualizador-ytdlp-checksum.md) | yt-dlp override in Application Support + updater with checksum | Accepted |
| [0007](0007-teardown-stream-procesos.md) | Teardown of the Process→stream bridge without a descriptor race | Accepted |
| [0008](0008-ui-en-espanol-literales-directos.md) | Spanish UI with direct literals (no String Catalog) | Superseded by [0017](0017-localizable-ui-string-catalog.md) |
| [0009](0009-biblioteca-orden-secciones-y-borrado.md) | Library: ordering by state sections and deletion in two actions | Accepted |
| [0010](0010-sponsorblock-degradacion-elegante.md) | SponsorBlock: graceful degradation when its API is down | Accepted |
| [0011](0011-pausa-reanudar-cola.md) | Pause/resume the queue by re-enqueuing active downloads | Accepted |
| [0012](0012-barra-progreso-por-lote.md) | Global per-batch progress bar (monotonic, includes the queue) | Accepted |
| [0013](0013-enumeracion-canal-fallback-root.md) | Channel enumeration with fallback to the root when there is no /videos tab | Accepted |
| [0014](0014-audio-copia-codec-nativo.md) | Audio: copy the native codec instead of re-encoding; bitrate only on a real re-encode | Accepted |
| [0015](0015-ytdlp-zipapp-python-embebido.md) | yt-dlp as a zipapp + embedded Python (fast startup, still auto-updatable) | Accepted |
| [0016](0016-intermedios-en-temporal-aislado.md) | Download intermediates in an isolated temp dir (the destination folder only receives the final file) | Accepted |
| [0017](0017-localizable-ui-string-catalog.md) | Localizable UI (String Catalog, English base, in-app language picker) | Accepted |
| [0018](0018-readable-filenames.md) | Readable filenames (drop `--restrict-filenames`; path safety via relative `-o` + sandbox) | Accepted |
| [0019](0019-detect-externally-deleted-downloads.md) | Detect externally-deleted downloads (FSEvents watcher + revalidation) | Accepted |
| [0020](0020-album-tag-from-playlist-title.md) | Album tag from the playlist/channel title (injected literal) | Accepted |
| [0021](0021-automatic-retry-transient-failures.md) | Automatic retry of transient download failures (403/429/network) | Accepted |
| [0022](0022-embedded-player-fallback-on-bot-check.md) | Fall back to YouTube's embedded player on a bot check | Accepted |
| [0023](0023-library-in-its-own-store-file.md) | The library lives in its own store file | Accepted |
| [0024](0024-queue-holds-on-network-failures.md) | The queue holds itself when the network is the problem | Accepted |
| [0025](0025-live-recordings-are-never-thrown-away.md) | Live recordings are never thrown away | Accepted |
| [0026](0026-tell-when-there-is-a-new-grabby.md) | Grabby tells when there is a new version, but doesn't install it | Accepted |
| [0027](0027-a-refused-subtitle-does-not-cost-the-video.md) | A subtitle that YouTube refuses doesn't cost the video | Accepted |
