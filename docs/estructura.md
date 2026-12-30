# File tree

> What each file does and which ADR explains it. Moved out of `CLAUDE.md` to keep that one short.

```
Grabby/
  GrabbyApp.swift           App entry; ModelContainer; on exit, kills child processes (I3) and then has the
                            live recordings saved (ADR-0025); keeps the Mac awake while something downloads
  ContentView.swift         Main window (NavigationSplitView): filter sidebar (JobFilter),
                            composer, list with search/selection/sections, summary, Dock (ADR-0009),
                            queue pause/resume button (ADR-0011), hold banner + "Retry failed" (ADR-0024);
                            passes Settings changes to the Composer live
  Grabby.entitlements       Hardened Runtime + network; no app-sandbox (ADR-0003)
  Models/
    DownloadJob.swift        @Model: persistent history/queue (SwiftData)
    VideoMetadata.swift      Decodable from yt-dlp JSON (-J)
    PlaylistMetadata.swift   Decodable from --flat-playlist (playlists/channels → entries)
    DownloadRequest.swift    Download options (format, thumbnail/metadata/subs) + selector (ADR-0004);
                            audio by native codec (copy Opus/AAC, bitrate only on MP3) (ADR-0014);
                            albumOverride forces the album tag on list downloads (ADR-0020)
    SubtitleLanguage.swift   List of subtitle languages for the picker
    YouTubeURL.swift         Normalizes URLs (youtu.be/Shorts/embed → canonical watch); extracts id;
                            channel → /videos tab with fallback to the bare root (ADR-0013)
    DownloadProgress.swift   DownloadProgress / DownloadEvent (Sendable, cross the actor)
    OutputNaming.swift       -o template + byte-wise truncation of the title (outputFilenameMaxTitleBytes)
    PlayerClient.swift       Which YouTube player yt-dlp impersonates: standard or embedded (ADR-0022)
    Enums.swift              DownloadKind, VideoQuality, AudioFormat, VideoContainer, DownloadState
    Preferences.swift        Settings (folder, concurrency, defaults, app language) in UserDefaults,
                            @Observable; appLanguage writes/clears AppleLanguages (ADR-0017)
    AdvancedOptions.swift     YTDLPGlobalOptions (rate limit + SponsorBlock, global argv). No cookies/login.
    Constants.swift          Calibrated constants (Table 2 of docs/invariantes.md)
  Services/
    ProcessLineStream.swift  Process → AsyncThrowingStream<String> (readabilityHandler; no bytes.lines)
    BinaryLocator.swift       Resolves yt-dlp/ffmpeg/deno (bundle→dev→Application Support) + PATH, incl. the
                              embedded Python that runs the yt-dlp zipapp, and the certificates for ffmpeg; the
                              updater's yt-dlp goes first only while it is newer than the app's (ADR-0002,0006,
                              0015,0025)
    YTDLPVersion.swift        Version of a yt-dlp zipapp, read from the file without running it (ADR-0006)
    YTDLPService.swift        actor: fetchMetadata, download, parser, cancellation (I1,I2; ADR-0005);
                              thumbnail → JPEG and retry without SponsorBlock if its API goes down (ADR-0010);
                              isTransientDownloadFailure classifies 403/429/network for auto-retry (ADR-0021);
                              downloads in a per-job sandbox (-P home: + relative -o), promotes the
                              final file to the destination and deletes the sandbox on any outcome (ADR-0016);
                              albumParseMetadata injects the list title as the album tag (ADR-0020);
                              withClientFallback retries a bot check with the embedded player (ADR-0022);
                              tells a folder that can't be written and a full disk from a video's failure (ADR-0024);
                              gives a stopped live recording the time it needs to be finished (ADR-0025)
    LiveRecording.swift       Live streams can't be downloaded again: marks their sandbox and rescues what was
                              recorded however the run ends (ADR-0025)
    LibraryStore.swift        Opens the SwiftData library in Grabby's own file; imports a surviving
                              history from the shared default.store by copy (ADR-0023)
    ErrorMessages.swift       yt-dlp stderr → human message
    BinaryUpdater.swift       yt-dlp updater: downloads the zipapp and verifies its checksum (I4) +
                              zipapp format (I5) before activating (ADR-0006,0015)
    YTDLPUpdateChecker.swift  @Observable: weekly background check + toolbar indicator (ADR-0006)
    AppUpdateChecker.swift    @Observable: the same for Grabby itself; only opens the download page (ADR-0026)
    DownloadManager.swift     @Observable: queue, concurrency, live state (maxConcurrentDownloads);
                              moveToTrash/remove in batch/clearTerminal (ADR-0009; remove sweeps the
                              temp dir of orphaned intermediates, ADR-0016); pause/resume
                              re-enqueuing the active ones (ADR-0011); overallFraction/batchProgress per
                              batch for the global bar (ADR-0012); fetchPlaylistOrChannel enumerates
                              list/channel with /videos→root fallback (ADR-0013); tracks missingFileJobIDs
                              and revalidates via startFileWatching/revalidateMissingFiles (ADR-0019);
                              auto-retries transient download failures (403/429/network) (ADR-0021), and goes on
                              without a refused subtitle (ADR-0027); one notification per batch (ADR-0012);
                              holds the queue when the network or the folder is the problem (ADR-0024); completes
                              a live recording that quitting or a crash cut short (ADR-0025)
    FolderWatcher.swift       nonisolated FSEvents watcher over the download folders → coalesced
                              AsyncStream tick; DownloadManager re-stats finished files on it (ADR-0019)
    Notifier.swift            Local notifications: a download, a whole batch, the queue on hold
    DockProgress.swift        Progress bar + badge on the Dock icon (AppKit; called by ContentView)
  Views/
    Composer.swift           @Observable: state of "add download" (analyze URL + options); quality derived from
                             what the user wants + what the video has; metadata cache
                             + instant thumbnail + isEnqueuing guard (anti double-download);
                             if the video belongs to a list, it enumerates it eagerly (playlistMembership) to
                             preview it before "download the whole list" (T1 guards)
    MetadataPreview.swift    Preview card (thumbnail + metadata); no glass
    PlaylistPreview.swift    Playlist/channel card (title + count + first entries)
    FormatPicker.swift       Type/quality/bitrate + QuickTime/4K toggle (ADR-0004); Opus→macOS-display
                             caveat (file is fine, macOS can't read Ogg) (ADR-0014)
    DownloadRow.swift        Queue/history row: thumbnail + live progress + context menu
                             (open/Finder/copy link/copy error/retry/remove/move to Trash); "moved or deleted"
                             state when the file is gone from disk (ADR-0019); a live recording is
                             stopped and saved, not cancelled (ADR-0025)
    CachedThumbnail.swift    AsyncImage with in-memory cache (NSCache) for the list rows
    Formatters.swift         Display helpers (bytes, speed, ETA, date)
    SettingsView.swift       Settings: defaults + yt-dlp updater + language picker that relaunches (ADR-0017)
  Localizable.xcstrings      String Catalog: EN base + ES/FR/DE/PT/IT translations (ADR-0017)
  Grabby.icon                App icon (Icon Composer / Liquid Glass); wired via build setting
                            ASSETCATALOG_COMPILER_APPICON_NAME = Grabby
  (Liquid Glass only on floating controls: GlassEffectContainer in ContentView)
Vendor/                     yt-dlp (zipapp), python/ (embedded Python + deps: mutagen…), ffmpeg,
                            ffprobe, deno (generated by fetch-binaries.sh; DO NOT touch)
fetch-binaries.sh, notarize.sh (+ notarize.env.example), README.md (public, English)
Scripts/sign-helpers.sh + helpers.entitlements (re-signs deno/ffmpeg/ffprobe + the embedded Python on
                            local builds; the zipapp is not signed; ADR-0003,0015)
design/                     icon source layers (SVG) for Icon Composer; kept for re-tweaking, NOT in the
                            app target so they don't ship in the bundle
assets/                     README images (icon.png, screenshot.png) — repo presentation, not in the target
.github/                    CONTRIBUTING.md, ISSUE_TEMPLATE/, PULL_REQUEST_TEMPLATE.md
docs/adr/ docs/invariantes.md docs/documentacion.md
```
