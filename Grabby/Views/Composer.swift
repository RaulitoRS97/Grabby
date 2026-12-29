//
//  Composer.swift
//  Grabby
//
//  View model for the "add a download" area: analyze a URL into metadata, hold the user's format
//  choices, and build a DownloadRequest. Lives on the main actor.
//

import Foundation
import Observation

@MainActor
@Observable
final class Composer {
    var urlText = "" {
        didSet {
            // Any edit invalidates the composed context, so pending async work for the old one bails
            // out before mutating state (T1).
            if urlText != oldValue { contextGeneration &+= 1 }
            // Once the field has text, hide the clipboard chip (the user is typing/pasting their own).
            if !trimmedURL.isEmpty { clipboardSuggestion = nil }
            // Drop a stale preview once the typed URL no longer matches what was analyzed, so a
            // download can never use video A's title/thumbnail with video B's URL. `isBatch` apart: a second
            // link typed after one with parameters still normalizes to the first.
            if metadata != nil || playlist != nil, isBatch || YouTubeURL.normalized(trimmedURL) != analyzedURL {
                metadata = nil
                playlist = nil
                partOfPlaylistURL = nil
                playlistMembership = nil
                errorMessage = nil
            }
        }
    }
    var metadata: VideoMetadata?
    /// Enumerated playlist/channel, when the URL points at one.
    var playlist: PlaylistMetadata?
    /// When a single video also belongs to a playlist, the raw URL of that list.
    var partOfPlaylistURL: String?
    /// The enumerated playlist the analyzed video belongs to. Loaded eagerly (non-blocking) right
    /// after the video's metadata so the user SEES the list's videos before choosing "download the
    /// whole list". nil until it loads (or if the video isn't part of a list).
    var playlistMembership: PlaylistMetadata?
    /// The normalized URL that produced `metadata`/`playlist`.
    private(set) var analyzedURL: String?
    var isAnalyzing = false
    /// True while an enqueue action is in flight (especially the async playlist enumeration, which
    /// takes a moment to fetch before the queue fills). The download/enqueue buttons disable on it so
    /// a second tap during that window can't enqueue the same thing again — the "it downloaded 2–3
    /// times" bug. Set synchronously on the first tap; cleared when the action finishes.
    var isEnqueuing = false
    var errorMessage: String?
    /// Session cache of analyzed video metadata, keyed by normalized URL, so re-analyzing a link
    /// (e.g. pasting it again, or revisiting one) returns instantly with no probe/spinner.
    @ObservationIgnored private var metadataCache: [String: VideoMetadata] = [:]

    /// Cache a result unless it is the reduced one a bot-checked network gets (ADR-0022): that would
    /// keep the video at 1080p for the whole session, long after the block lifted.
    private func remember(_ result: VideoMetadata, for url: String) {
        if !result.isFromEmbeddedPlayer { metadataCache[url] = result }
    }

    /// A YouTube link found on the clipboard that the user can add with one tap.
    var clipboardSuggestion: String?
    private var lastDismissedClipboard: String?
    /// Bumped whenever the composed context changes (URL edit or reset). Detached async work (playlist
    /// enumeration) captures it and refuses to mutate composer UI state if it's gone stale, so a
    /// result/error for a superseded action can't clobber what the user is now looking at (T1).
    private(set) var contextGeneration = 0

    var kind: DownloadKind = .video
    /// The quality for what is on screen: the one the user wants or, if the analyzed video doesn't reach
    /// it, the best it has. Derived from the video instead of stored, so a 480p video can't lower the
    /// next video, playlist or batch (R6).
    var quality: VideoQuality {
        get { offered(preferredQuality) }
        set {
            // Going back to what the default gives for this video only undoes an earlier pick: on a
            // 720p video it doesn't mean "720p from now on".
            preferredQuality = newValue == offered(defaultQuality) ? defaultQuality : newValue
        }
    }
    /// The quality the user wants: the saved default until they pick another one.
    private var preferredQuality: VideoQuality = .default
    private var defaultQuality: VideoQuality = .default
    var allowAV1VP9 = false
    var audioBitrateKbps = Constants.defaultAudioBitrateKbps
    var audioFormat: AudioFormat = .mp3
    var videoContainer: VideoContainer = .mp4
    var filenameScheme: FilenameScheme = .titleAndId
    var embedThumbnail = true
    var embedMetadata = true
    var downloadSubtitles = false
    var subtitleLanguage = "en"

    init() {}

    /// Seed the format choices from the user's saved defaults (when the view appears).
    func applyDefaults(from preferences: Preferences) {
        applyDefaults(preferences.downloadDefaults, replacing: nil)
    }

    /// Take over the defaults that differ from `old`, all of them when it is nil. With the window open, a
    /// change in Settings must reach the next download without undoing the other choices made here.
    func applyDefaults(_ new: Options, replacing old: Options?) {
        if new.kind != old?.kind { kind = new.kind }
        if new.quality != old?.quality {
            defaultQuality = new.quality
            preferredQuality = new.quality
        }
        if new.allowAV1VP9 != old?.allowAV1VP9 { allowAV1VP9 = new.allowAV1VP9 }
        if new.audioBitrateKbps != old?.audioBitrateKbps { audioBitrateKbps = new.audioBitrateKbps }
        if new.audioFormat != old?.audioFormat { audioFormat = new.audioFormat }
        if new.videoContainer != old?.videoContainer { videoContainer = new.videoContainer }
        if new.filenameScheme != old?.filenameScheme { filenameScheme = new.filenameScheme }
        if new.embedThumbnail != old?.embedThumbnail { embedThumbnail = new.embedThumbnail }
        if new.embedMetadata != old?.embedMetadata { embedMetadata = new.embedMetadata }
        if new.downloadSubtitles != old?.downloadSubtitles { downloadSubtitles = new.downloadSubtitles }
        if new.subtitleLanguage != old?.subtitleLanguage { subtitleLanguage = new.subtitleLanguage }
    }

    var trimmedURL: String { urlText.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// All YouTube links currently in the field (for batch paste).
    var batchURLs: [String] { YouTubeURL.extractURLs(from: urlText) }
    var isBatch: Bool { batchURLs.count > 1 }

    var canAnalyze: Bool { !trimmedURL.isEmpty && !isAnalyzing && !isBatch }
    // The single-video Download button doesn't depend on `isEnqueuing`: `startDownload` is synchronous
    // and `reset()` clears the metadata immediately, so it can't double-fire. Tying it to `isEnqueuing`
    // would wrongly disable it while an unrelated playlist batch enumerates in the background.
    var canDownload: Bool { metadata != nil && !trimmedURL.isEmpty }

    /// A predictable YouTube thumbnail for the URL being analyzed, so the preview can show an image
    /// instantly while the slower full-metadata probe runs (perceived speed). nil unless we're
    /// analyzing a recognizable video and don't yet have real metadata.
    var pendingThumbnailURL: String? {
        guard isAnalyzing, metadata == nil, playlist == nil,
              let id = YouTubeURL.videoID(from: trimmedURL) else { return nil }
        return "https://i.ytimg.com/vi/\(id)/hqdefault.jpg"
    }

    /// Offer a clipboard link if the field is empty and we haven't already suggested/dismissed it.
    func suggestFromClipboard(_ contents: String?) {
        guard trimmedURL.isEmpty, clipboardSuggestion == nil else { return }
        guard let candidate = contents?.trimmingCharacters(in: .whitespacesAndNewlines),
              !candidate.isEmpty,
              YouTubeURL.isLikelyYouTubeURL(candidate),
              candidate != lastDismissedClipboard
        else { return }
        clipboardSuggestion = candidate
    }

    func acceptClipboardSuggestion() {
        guard let suggestion = clipboardSuggestion else { return }
        lastDismissedClipboard = suggestion   // treat an accepted link as handled — don't re-suggest it
        urlText = suggestion
        clipboardSuggestion = nil
    }

    func dismissClipboardSuggestion() {
        lastDismissedClipboard = clipboardSuggestion
        clipboardSuggestion = nil
    }

    func analyze(using manager: DownloadManager) async {
        guard !isAnalyzing else { return }   // re-entrancy guard (onSubmit / paste can fire while busy)
        let raw = trimmedURL
        guard !raw.isEmpty else { return }

        // Instant path: a video we've already analyzed this session returns from cache with no probe
        // and no spinner, so re-pasting/revisiting a link feels immediate.
        if YouTubeURL.videoID(from: raw) != nil {
            let url = YouTubeURL.normalized(raw)
            if let cached = metadataCache[url] {
                errorMessage = nil
                playlist = nil
                playlistMembership = nil
                applyMetadata(cached, url: url, raw: raw, using: manager)
                return
            }
        }

        isAnalyzing = true
        errorMessage = nil
        metadata = nil
        playlist = nil
        partOfPlaylistURL = nil
        playlistMembership = nil
        defer { isAnalyzing = false }
        do {
            if YouTubeURL.videoID(from: raw) != nil {
                // A single video (possibly inside a playlist).
                let url = YouTubeURL.normalized(raw)
                let result = try await manager.fetchMetadata(url: url)
                guard trimmedURL == raw else { return }   // URL edited during await — discard (N9)
                remember(result, for: url)
                applyMetadata(result, url: url, raw: raw, using: manager)
            } else if YouTubeURL.isPlaylistOrChannel(from: raw) {
                // A channel enumerates via its /videos tab, falling back to the bare root (ADR-0013).
                let result = try await manager.fetchPlaylistOrChannel(rawURL: raw)
                guard trimmedURL == raw else { return }   // URL edited during await — discard (N9)
                guard !result.entries.isEmpty else {
                    errorMessage = String(localized: "That playlist or channel has no videos.")
                    return
                }
                playlist = result
                analyzedURL = raw
            } else {
                let url = YouTubeURL.normalized(raw)
                let result = try await manager.fetchMetadata(url: url)
                guard trimmedURL == raw else { return }   // URL edited during await — discard (N9)
                remember(result, for: url)
                applyMetadata(result, url: url, raw: raw, using: manager)
            }
        } catch {
            // URL changed during the await — don't surface a stale error on the new context (V4),
            // consistent with the success paths' value-equality guards above.
            guard trimmedURL == raw else { return }
            errorMessage = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }

    /// Apply analyzed metadata to the composer state (shared by the live probe and the cache hit).
    private func applyMetadata(_ result: VideoMetadata, url: String, raw: String, using manager: DownloadManager) {
        metadata = result
        analyzedURL = url
        // Surface "this single video belongs to a playlist" only when the pasted URL carries a list=.
        partOfPlaylistURL = YouTubeURL.playlistID(from: raw) != nil ? raw : nil
        // Eagerly enumerate that list (non-blocking) so its videos are visible before the user commits
        // to "download the whole list". The video preview is already shown; this fills in below it.
        if let listURL = partOfPlaylistURL {
            Task { await loadPlaylistMembership(listURL, using: manager) }
        }
    }

    /// Enumerate the playlist the just-analyzed video belongs to. Detached so the video preview shows
    /// instantly; honours `contextGeneration` (T1) so a result for a URL the user has since changed
    /// never clobbers the current view. Sets nothing on failure/empty (the membership bar still works).
    private func loadPlaylistMembership(_ listURL: String, using manager: DownloadManager) async {
        let gen = contextGeneration
        guard let result = try? await manager.fetchPlaylistOrChannel(rawURL: listURL),
              contextGeneration == gen, partOfPlaylistURL == listURL, !result.entries.isEmpty
        else { return }
        playlistMembership = result
    }

    /// `wanted`, or the best quality of the video on screen when it doesn't reach that far.
    private func offered(_ wanted: VideoQuality) -> VideoQuality {
        guard let offered = metadata?.availableQualities, !offered.contains(wanted) else { return wanted }
        return offered.last ?? wanted
    }

    func makeRequest(destination: URL) -> DownloadRequest? {
        let url = trimmedURL
        guard !url.isEmpty else { return nil }
        return makeRequest(forURL: url, destination: destination)
    }

    /// An immutable snapshot of the format choices, so work that crosses an `await` (e.g. playlist
    /// enumeration) builds requests from the options as they were WHEN IT STARTED, not from live
    /// state the user may have changed meanwhile (N10).
    struct Options: Sendable, Equatable {
        var kind: DownloadKind
        var quality: VideoQuality
        var allowAV1VP9: Bool
        var audioBitrateKbps: Int
        var audioFormat: AudioFormat
        var videoContainer: VideoContainer
        var filenameScheme: FilenameScheme
        var embedThumbnail: Bool
        var embedMetadata: Bool
        var downloadSubtitles: Bool
        var subtitleLanguage: String
    }

    /// Snapshot the current format choices.
    var currentOptions: Options {
        Options(kind: kind, quality: quality, allowAV1VP9: allowAV1VP9, audioBitrateKbps: audioBitrateKbps,
                audioFormat: audioFormat, videoContainer: videoContainer, filenameScheme: filenameScheme,
                embedThumbnail: embedThumbnail, embedMetadata: embedMetadata,
                downloadSubtitles: downloadSubtitles, subtitleLanguage: subtitleLanguage)
    }

    /// The choices for a whole playlist, channel or batch. Same as `currentOptions`, but with the quality
    /// the user wants: the analyzed video's own limit says nothing about the rest of its list.
    var playlistOptions: Options {
        var options = currentOptions
        options.quality = preferredQuality
        return options
    }

    /// Build a request for an arbitrary URL with an explicit options snapshot.
    func makeRequest(forURL urlString: String, destination: URL, options: Options) -> DownloadRequest {
        DownloadRequest(
            url: YouTubeURL.normalized(urlString),
            kind: options.kind,
            quality: options.quality,
            allowAV1VP9: options.allowAV1VP9,
            audioBitrateKbps: options.audioBitrateKbps,
            audioFormat: options.audioFormat,
            videoContainer: options.videoContainer,
            destinationDirectory: destination,
            filenameScheme: options.filenameScheme,
            embedThumbnail: options.embedThumbnail,
            embedMetadata: options.embedMetadata,
            downloadSubtitles: options.downloadSubtitles,
            subtitleLanguage: options.subtitleLanguage
        )
    }

    /// Build a request for an arbitrary URL (e.g. each playlist entry) with the current options.
    func makeRequest(forURL urlString: String, destination: URL) -> DownloadRequest {
        makeRequest(forURL: urlString, destination: destination, options: currentOptions)
    }

    /// Build enqueue items for a playlist's video entries, skipping non-video entries (e.g. channel
    /// tabs) that can't be downloaded. Single source of truth shared by the playlist + batch paths.
    func playlistItems(_ playlist: PlaylistMetadata, destination: URL,
                       options: Options) -> [(request: DownloadRequest, title: String, thumbnailURL: String?)] {
        let album = playlist.albumName   // stamp every entry's "album" tag with the list/channel name (ADR-0020)
        return playlist.entries.compactMap { entry in
            guard YouTubeURL.videoID(from: entry.watchURL) != nil else { return nil }
            var request = makeRequest(forURL: entry.watchURL, destination: destination, options: options)
            request.albumOverride = album
            return (request: request, title: entry.displayName, thumbnailURL: nil)
        }
    }

    func playlistItems(_ playlist: PlaylistMetadata,
                       destination: URL) -> [(request: DownloadRequest, title: String, thumbnailURL: String?)] {
        playlistItems(playlist, destination: destination, options: playlistOptions)
    }

    /// Enumerate and enqueue every playlist/channel URL of a batch. Options are snapshotted up front
    /// so a UI change during enumeration doesn't apply the wrong quality (N10). Every failed
    /// enumeration is collected and surfaced (not just the last one), so the user learns why links
    /// didn't appear in the queue (N11 / R7).
    func enqueuePlaylists(_ urls: [String], using manager: DownloadManager, destination: URL) async {
        let options = playlistOptions    // snapshot BEFORE any await
        let gen = contextGeneration      // identity of this batch action
        var failures: [(url: String, message: String)] = []
        for url in urls {
            do {
                let playlist = try await manager.fetchPlaylistOrChannel(rawURL: url)
                manager.enqueueBatch(playlistItems(playlist, destination: destination, options: options))
            } catch {
                let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
                failures.append((url, message))
            }
        }
        // The jobs are enqueued regardless; only surface the error banner if the composer still
        // represents this action (the user may have moved on during enumeration) — T1.
        guard contextGeneration == gen, !failures.isEmpty else { return }
        if failures.count == 1 {
            errorMessage = String(localized: "Couldn’t add \(failures[0].url): \(failures[0].message)")
        } else {
            errorMessage = String(localized: "Couldn’t add \(failures.count) playlists/channels:\n")
                + failures.map { String(localized: "• \($0.url): \($0.message)") }.joined(separator: "\n")
        }
    }

    /// Clear after a successful enqueue, ready for the next URL.
    func reset() {
        contextGeneration &+= 1   // a reset is a new context (urlText="" may not change if already empty)
        urlText = ""
        metadata = nil
        playlist = nil
        partOfPlaylistURL = nil
        playlistMembership = nil
        errorMessage = nil
        isEnqueuing = false
    }
}

extension Preferences {
    /// The saved defaults for new downloads, as one value whose changes the main window can observe.
    var downloadDefaults: Composer.Options {
        Composer.Options(
            kind: defaultKind, quality: defaultQuality, allowAV1VP9: defaultAllowAV1VP9,
            audioBitrateKbps: defaultAudioBitrateKbps, audioFormat: defaultAudioFormat,
            videoContainer: defaultVideoContainer, filenameScheme: filenameScheme,
            embedThumbnail: defaultEmbedThumbnail, embedMetadata: defaultEmbedMetadata,
            downloadSubtitles: defaultDownloadSubtitles, subtitleLanguage: subtitleLanguage)
    }
}
