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
| `./fetch-binaries.sh` | Downloads yt-dlp (zipapp) + embedded Python + ffmpeg/deno to `Vendor/` (ADR-0015). Afterwards, record a real live stream: no test covers ffmpeg over HTTPS (ADR-0025) | **network** (~180 MB) |
| `./notarize.sh` | Sign + notarize + staple | **network + Apple credentials** |

Do not move past a phase until it compiles cleanly (no errors or concurrency *warnings*).

## File tree

```
Grabby/
  GrabbyApp.swift           App entry; ModelContainer; on exit, kills child processes (I3) and then has the
                            live recordings saved (ADR-0025)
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
                              gives a stopped live recording the time it needs to be finished (ADR-0025)
    LiveRecording.swift       Live streams can't be downloaded again: marks their sandbox and rescues what was
                              recorded however the run ends (ADR-0025)
    LibraryStore.swift        Opens the SwiftData library in Grabby's own file; imports a surviving
                              history from the shared default.store by copy (ADR-0023)
    ErrorMessages.swift       yt-dlp stderr → human message
    BinaryUpdater.swift       yt-dlp updater: downloads the zipapp and verifies its checksum (I4) +
                              zipapp format (I5) before activating (ADR-0006,0015)
    YTDLPUpdateChecker.swift  @Observable: weekly background check + toolbar indicator (ADR-0006)
    DownloadManager.swift     @Observable: queue, concurrency, live state (maxConcurrentDownloads);
                              moveToTrash/remove in batch/clearTerminal (ADR-0009; remove sweeps the
                              temp dir of orphaned intermediates, ADR-0016); pause/resume
                              re-enqueuing the active ones (ADR-0011); overallFraction/batchProgress per
                              batch for the global bar (ADR-0012); fetchPlaylistOrChannel enumerates
                              list/channel with /videos→root fallback (ADR-0013); tracks missingFileJobIDs
                              and revalidates via startFileWatching/revalidateMissingFiles (ADR-0019);
                              auto-retries transient download failures (403/429/network) (ADR-0021);
                              holds the queue when the network is the problem (hold, ADR-0024); completes
                              a live recording that quitting or a crash cut short (ADR-0025)
    FolderWatcher.swift       nonisolated FSEvents watcher over the download folders → coalesced
                              AsyncStream tick; DownloadManager re-stats finished files on it (ADR-0019)
    Notifier.swift            Local notification on completion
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
                             (open/Finder/copy link/retry/remove/move to Trash); "moved or deleted"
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

## Test index (guardians, validated by sabotage)

> For each guardian: what it **pins** and what **sabotage** makes it fail. See
> `docs/documentacion.md` § "Tests as documentation".

- **I1 — no shell** (`YTDLPArgumentsTests`): arguments are built as an array; a URL
  with metacharacters (`;`, backticks, `$()`) travels as **one** literal argv, after an
  end-of-options `--` (a `--exec=…` URL is not interpreted as an option). Sabotage: route through
  `/bin/sh -c` → the metacharacters test fails; remove the `--` → `urlIsGuardedByEndOfOptionsMarker` fails.
- **`outputFilenameMaxTitleBytes` boundary** (`OutputNamingTests`): a 201-byte title is truncated to
  200 (UTF-8 aware). Sabotage: truncate by characters instead of bytes → fails.
- **`maxConcurrentDownloads` (3 guardians)** (`DownloadManagerConcurrencyTests`): canonical value
  (==6); boundary (with a limit > cap, exactly `cap` in flight); binding (inject limit 2 → 2 in
  flight, proves the code reads the constant). Sabotage: hardcode the number → fails.
- **`retry` + startup recovery** (`DownloadManagerConcurrencyTests`): `retry` re-enqueues a terminal
  job, clearing its error/output, and starts it; on a `.downloading` job it is a no-op (M5).
  `resumeInterruptedJobs` resets only the `.downloading` jobs **without a task** (crash), leaves
  completed/failed ones intact (L15) and **does not duplicate** a live job —`start()` has an idempotency guard (M1/L1).
  Sabotage: remove the `isTerminal`/`activeTasks[id] == nil` guard → fails.
- **Pause/resume** (`DownloadManagerConcurrencyTests`): pausing **re-enqueues** the active one (`.queued`, not
  cancelled/failed) and dispatches nothing; while paused, enqueuing starts nothing; resuming redistributes. Sabotage:
  having `pump()` ignore `isPaused`, or having the pause mark the active one as cancelled → fails. (ADR-0011)
- **Per-batch progress bar** (`DownloadManagerConcurrencyTests`): the batch total includes the queue;
  when one finishes, the bar **rises** (the resolved one weighs 1.0) and does not drop when the next enters at 0%;
  adding more grows the total; when everything finishes, it drains and hides; removing a queued one shrinks the total.
  Sabotage: revert to the average of only the active ones, or drop the resolved ones from the calculation → the bar drops on
  completion and the test fails. (ADR-0012)
- **Progress parser** (`ProgressParsingTests`): a canonical `[GRABBY]` line produces the
  expected `DownloadProgress`. Sabotage: change the separator/marker → fails. (ADR-0005)
- **SponsorBlock degrades + JPEG thumbnail** (`DownloadManagerConcurrencyTests` + `YTDLPArgumentsTests` +
  `OutputExtrasTests`): a SponsorBlock API failure retries without SponsorBlock and the job completes
  (not `.failed`); `mapDownloadError` isolates that error into `.sponsorBlockUnavailable` and `removingSponsorBlock`
  removes the flag+value; when embedding the thumbnail, `--convert-thumbnails jpg` is added. Sabotage: map the
  error to `downloadFailed`/do not retry, or remove the JPEG conversion → fails. (ADR-0010)
- **Auto-retry of transient failures** (`DownloadManagerConcurrencyTests` + `YTDLPArgumentsTests`):
  `isTransientDownloadFailure` flags 403/429/reset/timeout but NOT unavailable/private/DRM (a permanent
  phrase wins over a co-occurring transient one); `mapDownloadError` routes a 403 to
  `.transientDownloadError`. The manager re-runs a transient failure up to `maxAutomaticRetries` times
  (`…IsAutoRetriedThenCompletes` / `…GivesUpAfterMaxRetries`) and never retries a permanent one
  (`permanentFailureIsNotRetried`). Sabotage: classify a permanent error as transient, or drop the
  retry budget/branch → fails. (ADR-0021)
- **Process stream teardown** (`ProcessLineStreamTests`): the last line without `\n` is
  delivered; the burst survives teardown in order; an exit ≠ 0 captures the **full** stderr.
  Sabotage: finalize/re-read the fd from the `terminationHandler` (race) → the last
  line is lost or the stderr comes back empty → fails. (ADR-0007)
- **I4/I5 — updater** (`BinaryUpdaterTests`): the updater downloads the `yt-dlp` **zipapp** (not the
  one-file); it does not activate an asset whose checksum does not match (I4) nor one that is not a valid zipapp
  —shebang + ZIP magic— (I5, `detectsZipAppFormat`); `parsesChecksumForTheRightAsset` pins that the asset
  is `yt-dlp` (not `yt-dlp_macos`). Sabotage: skip the checksum, or accept an error page without
  shebang/ZIP → fails. (ADR-0015)
- **Queue/composer state** (`ComposerManagerStateTests`): R3 — a `downloading` tick after
  `finished` pulls the job out of post-processing (it does not stay in "Processing…"); R6 — analyzing a 480p and then
  a 4K restores the preferred quality (it does not stay pinned at 480p); R7/N11 — all batch playlist
  enumeration failures are surfaced in `errorMessage` (not just the last); N9 — analyze
  discards the result if the URL changed during the `await`; N10 — `enqueuePlaylists` snapshots the
  options before the `await` (does not apply a quality changed mid-way). Sabotage: revert any → fails.
- **Preview of a video-in-list's list** (`ComposerManagerStateTests`): analyzing a `watch?v=…&list=…`
  enumerates the list **eagerly** (`playlistMembership` is filled) while a standalone video does **not** enumerate it;
  if the URL changes while the list is being enumerated, the result is **discarded** (T1 guard: `contextGeneration`
  + `partOfPlaylistURL`). Sabotage: remove the staleness guards → `staleMembershipDiscardedWhenURLChanged` fails.
- **`updateCheckIntervalDays` boundary + auto-check** (`YTDLPUpdateCheckerTests`): `isDue` decides by
  the interval (never checked → due; exactly when it is met → due; 1 s before → not); `runIfDue` sets
  `updateAvailable` and seals `lastUpdateCheck` when due, does nothing when not due. Sabotage: remove
  the `guard isDue(…)` or stop setting the flag → fails. (ADR-0006)
- **Cookie removal** (`AdvancedOptionsTests.neverEmitsCookiesArgument`): no combination of
  global arguments emits `--cookies-from-browser` or anything containing "cookies". Sabotage:
  reintroduce cookie login in `YTDLPGlobalOptions.arguments` → fails.
- **Audio selector by native codec + bitrate** (`YTDLPArgumentsTests.audioFormatSelectorPrefersNativeCodec`
  / `onlyMp3CarriesAudioQuality`; `AudioFormatTests.mp3ReencodeCarriesFormatAndBitrate` /
  `nativeCopyFormatsExtractWithoutBitrate`): the argv `-f` carries the per-format selector verbatim
  (Opus `ba[acodec=opus]/ba/b`, M4A `ba[ext=m4a]/ba[acodec~='^(aac|mp4a)']/140/ba/b` with its regex
  intact, rest `ba/b`); MP3 carries `--audio-quality <bitrate>K` and Opus/M4A/FLAC/WAV do **not**. Sabotage:
  revert to `ba/b` for M4A, or pass `--audio-quality` to a copy format → fails. (ADR-0014)
- **Real option parser** (`RealYTDLPOptionsTests`): every argv shape Grabby builds is handed to the real
  yt-dlp, offline; it must reach the URL, not die on an option. Skipped where no yt-dlp is installed.
  Sabotage: add an invented flag (`--no-keep-subs`) → fails.
- **WAV without cover art** (`OutputExtrasTests.wavNeverAsksForCoverArt`): WAV can't hold cover art and yt-dlp
  makes that fatal after downloading. Sabotage: drop `supportsCoverArt` from `embedsCoverArt` → fails.
- **Bot-check fallback** (`BotCheckFallbackTests`): a bot check runs the embedded player once, for metadata and
  downloads; a known block goes straight to it until its memory expires or a standard run succeeds; other
  errors and other sites never do; a cancel during the first run prevents the second; embedded audio takes
  `93/18` before full video. While blocked, an embedded-only failure still tries the standard clients, a
  delivered file is never fetched twice, and an older success doesn't erase a newer block. Sabotage: drop the
  second attempt, the memory, the `isBotCheck` test before the transient one, `stopRequested`,
  `mayBeClientSpecific`, `producedFile` or `knownBefore` → fails. (ADR-0022)
- **Reduced metadata isn't cached** (`LibraryActionsTests.reducedMetadataFromABlockedNetworkIsNotCached`):
  sabotage: cache every result → the video stays at 1080p after the block lifts → fails. (ADR-0022)
- **Quality is the shorter side** (`RealYTDLPOptionsTests.qualityMeansTheShorterSide`; `MetadataEstimationTests`):
  the real yt-dlp picks 1080x1920 and 1920x798 for 1080p and still limits a horizontal video. Sabotage: go back
  to `[height<=N]`, drop the `:N`, or round the picker down → fails. (ADR-0004)
- **Wanted quality vs offered quality** (`ComposerManagerStateTests`): a 480p video doesn't lower its list, the
  next one or a batch (not even one typed after its link); a picked quality stays, and picking back the
  default's one undoes it. Sabotage: build lists from `currentOptions`, or drop `isBatch` in `urlText` → fails.
- **Settings reach the open window** (`ComposerManagerStateTests.aChangedDefault…` / `everyDefaultReaches…`): only
  the default that changed is applied. Sabotage: apply them all, or forget one → fails.
- **Queue on hold** (`QueueHoldTests`): `networkFailuresBeforeHold` refusals in a row stop the queue with one
  notification; a success or an emptied queue restarts the count; errors about the video or another site don't
  count (and are still announced); a session limit stops at once and keeps the job; no network keeps the queue and
  its return continues it, unless paused; active downloads aren't interrupted; an emptied queue is never left on
  hold. Sabotage: drop any of those conditions → fails. (ADR-0024)
- **No truncated deliveries** (`YTDLPArgumentsTests.missingFragmentsAbortTheDownload`): sabotage: drop
  `--abort-on-unavailable-fragments` → fails. (ADR-0016)
- **No launch after teardown** (`ProcessLineStreamTests.nothingIsLaunchedAfterTeardownBegan`): sabotage: drop the
  `shuttingDown` checks → fails. (I3)
- **Library in its own file** (`LibraryStoreTests`): another program opening `default.store` doesn't touch the
  history; a surviving one is imported once, by copy; a foreign or corrupt file is ignored and left
  byte-for-byte alone; an orphan `-wal` or an unusable copy doesn't block the start; the test host never opens
  the real library. Sabotage: open the legacy file as the library, skip `removeStoreFiles`, or rethrow after a
  bad import → fails. (ADR-0023)
- **Live recordings are never lost** (`LiveRecordingTests`): finishing gets the time it needs while it writes, a
  second stop or one after the end doesn't abort it, a hung one is killed and saved; a failed run, quitting, a
  crash, a pause and removing the job all save the recording (only it, not half-converted files, named after what
  it is) and complete the job, even if the page goes on or fails later; one that can't be moved stays in the
  sandbox until it can; a stop always ends it, even one that yt-dlp missed; an ordinary download, or one that
  recorded nothing, still leaves nothing; another video of the page is never taken for the recording. Sabotage:
  drop the wait, its limit or what it looks at, `.inserted` or `hasEnded` in `cancel`, any of the rescues,
  `savedRecording`, `unmark`, the name in the marker, `isInside`, the shutdown check in `runDownload` or
  `deferRemovalOfRecording` → fails. (ADR-0025)
- **The row of a recording** (`LiveRecordingTests`): it says that it records, not a leftover progress, and that it
  is finishing, by a stop, a pause or the end of the stream; nothing of it stays after a retry, back in the queue
  or with the page's next video; a removed one doesn't come back with a pause, nor a stopped one after quitting.
  Sabotage: drop a condition of `isFinishingRecording`, any reset of `recordingSince`, or a `removeWhenFinished`
  check (`requeue`, quitting) → fails. (ADR-0025)
- **The newest yt-dlp runs, the rest comes from the app** (`BinaryLocatorTests`;
  `RealYTDLPOptionsTests.versionReadFromTheFileIsTheReportedOne`): an old updater's copy doesn't outlive a newer
  Grabby; deno/ffmpeg/Python come from the bundle; an unreadable version keeps the updater's copy; a damaged file
  has no version and never crashes. Sabotage: put Application Support first, compare as text or with `>=`, or drop
  the bounds check → fails. (ADR-0006)
- **ffmpeg knows the system certificates** (`BinaryLocatorTests`): the child environment points it at an existing
  file with them, unless the user has their own. Sabotage: drop `SSL_CERT_FILE` → fails. (ADR-0025)
- **Bytecode outside the bundle** (`BinaryLocatorTests`): the child environment points Python's cache at
  `~/Library/Caches`. Sabotage: drop `PYTHONPYCACHEPREFIX` → fails. (ADR-0015)
- **Album tag from list title** (`YTDLPArgumentsTests.albumOverrideEmitsParseMetadataValue` /
  `albumParseMetadataEscapesAndForcesLiteral` / `noAlbumArgumentWithoutOverride` /
  `…WhenMetadataEmbeddingOff`; `ComposerManagerStateTests.playlistItemsStampAlbumWithListTitle` /
  `playlistWithoutTitleStampsNoAlbum`): a list download emits `--parse-metadata "=<title>:=%(meta_album)s"`
  (a `=` sentinel forces a literal so a one-word title isn't read as a field; `%`→`%%`, `:`→`\:`); no such
  arg for a standalone video, an empty title, or with metadata embedding off; `playlistItems` stamps every
  entry's `albumOverride` with the list title. The title is wrapped in `=` sentinels on BOTH sides
  (`=<title>=:=%(meta_album)s=`): the leading one forces a literal, the trailing one keeps a title ending
  in `\` from making the `FROM:TO` colon look escaped. Sabotage: drop either `=` sentinel, the escaping,
  or the `albumOverride` stamping → fails. (ADR-0020)
- **`downloadAllLabel` pluralization** (`PlaylistTests.downloadAllLabelIsPluralized`): 1 video →
  `String(localized: "Download 1 video")`; 5 → `String(localized: "Download all \(5) videos")` (interpolated,
  so its `%lld` key matches the code). Sabotage: remove the singular branch → fails. (ADR-0017)
- **Localization** (`PreferencesLanguageTests`; `LocalizationCatalogTests`): the picker writes
  `AppleLanguages = [code]`, and "system" **clears** it (back to the macOS language); `appLanguage`'s `didSet`
  persists the choice **and** applies the override, restored on relaunch. The String Catalog can never give a
  translation **more** printf specifiers than its key — the code supplies exactly the key's args, so an extra
  `%@`/`%lld` reads a non-existent argument (crash). Guardians elsewhere assert localized output via
  `String(localized:)` of the same key (locale-agnostic), not hardcoded language. Sabotage: drop
  `applyAppleLanguages` from `didSet`, mis-set AppleLanguages, or re-add an orphan `%@` to a translation → fails. (ADR-0017)
- **Channel fallback without a /videos tab** (`PlaylistTests.channelRootURLStripsAnyTab`;
  `DownloadManagerConcurrencyTests.channelFallsBackToRootWhenVideosTabFails` /
  `…WhenVideosTabEmpty` / `channelUsesVideosTabWhenItSucceeds` / `nonChannelPlaylistDoesNotTriggerRootFallback`):
  `channelRootURL` bares the root (strips any `@`/`channel`/`c`/`user` tab, preserves `?si=…`);
  if `/videos` **throws** or yields **0 entries**, `fetchPlaylistOrChannel` probes `/videos` and then falls back to the
  root (the fake records `fetchedPlaylistURLs` to pin that order); if `/videos` has videos it does **not**
  probe the root; a playlist (not a channel) that fails **propagates** with a single probe (no root retry).
  Sabotage: remove the `!isEmpty` (does not fall back on an empty `/videos`), force `/videos` without fallback, or
  retry the root for a playlist → fails. (ADR-0013)
- **Library deletion and cache** (`LibraryActionsTests`): `moveToTrash` removes the file from
  disk (to the Trash) **and** from the list; if the trash **fails**, it keeps the row and returns
  `false` (M4); with no file, it removes the row but `false` (does not inflate the batch count — L2/L16);
  `remove` leaves the file intact; the batch (`clearTerminal`/`remove([])`/`moveToTrash([])`) deletes only
  what it should; `analyze` caches metadata and does not re-probe. Sabotage: having `moveToTrash` delete the row on
  a trash failure, having `remove` delete the file, or skipping the cache → fails. (ADR-0009)
- **Externally-deleted downloads** (`LibraryActionsTests` + `FolderWatcherTests`): `revalidateMissingFiles`
  flags a completed job whose file vanished from disk (`revalidateFlagsCompletedFileGoneFromDisk`) and
  **only** completed jobs — a failed/cancelled one carrying a stale `outputPath` is never flagged
  (`revalidateOnlyConsidersCompletedJobs`); re-queuing or removing a missing job clears it from the set
  (`retryClearsMissingFlag`/`removeClearsMissingFlag`); `trashableJobs(among:)` counts only selected
  completed files still on disk so the bulk "Move to Trash" is honest (`trashableJobsExcludesMissingAndNonCompleted`).
  The watcher's `shouldTick` drops events confined to the `.grabby-tmp` sandbox subtree (active-download
  churn) but ticks on a real folder change (`FolderWatcherTests`). Sabotage: make revalidate a no-op,
  drop the `state == .completed` filter, remove the `missingFileJobIDs.remove(jobID)` cleanup, drop the
  `!missingFileJobIDs.contains` filter in `trashableJobs`, or remove the sandbox filter → fails. (ADR-0019)
- **Per-job sandbox download** (`YTDLPArgumentsTests.sandboxIsolatesDownloadViaHomePathAndRelativeOutput`
  / `homePathIsNotEscaped` / `promoteFinalMovesOutAndAvoidsNameCollision` /
  `promoteFinalKeepsFileInSandboxWhenMoveFails`; `LibraryActionsTests.removeSweepsLeftoverIntermediateDir`
  / `removeKeepsFinishedFileStrandedInsideSandbox` / `removeSweepsLeftoverWhenOutputPromotedToRealDestination`;
  `RealYTDLPOptionsTests.worksInTheFolderItIsGiven`):
  the argv carries `-P home:<sandbox>` + a **relative** `-o` (an absolute `-o` would make yt-dlp ignore `--paths`),
  a single `-P` without `temp:`, and the folder as it is: the real yt-dlp works in that one, also with a `%`;
  `promoteFinal` moves the final file avoiding a " (n)" collision and on a `move` failure returns the file
  **without** moving it (it is not lost); `remove` of a non-active job sweeps an orphaned sandbox **unless** the
  final file remained inside it (failed promotion → only copy), and it does sweep with the final file promoted out.
  Sabotage: absolute `-o`, escape the `%`, return the target in the `catch`, remove the promotion,
  widen the strand guard to `outputPath != nil`, or remove `sweepIntermediates` → fails. (ADR-0016)
- **`ConstantsDriftTests`**: pins the Table 2 values from the constants (covers a drift *violation*;
  line drift is covered by the resynchronization of refs).

## Imports

@docs/documentacion.md
