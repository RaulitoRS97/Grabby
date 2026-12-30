//
//  Preferences.swift
//  Grabby
//
//  User settings, persisted in UserDefaults and observable by the UI. The download directory is a
//  plain path (no security-scoped bookmark needed — the app is not sandboxed, see ADR-0003).
//

import Foundation
import Observation

@MainActor
@Observable
final class Preferences {

    @ObservationIgnored private let defaults: UserDefaults

    private enum Key {
        static let downloadDirectory = "downloadDirectoryPath"
        static let concurrencyLimit = "concurrencyLimit"
        static let defaultKind = "defaultKind"
        static let defaultQuality = "defaultQualityHeight"
        static let allowAV1VP9 = "defaultAllowAV1VP9"
        static let audioBitrate = "defaultAudioBitrateKbps"
        static let audioFormat = "defaultAudioFormat"
        static let videoContainer = "defaultVideoContainer"
        static let filenameScheme = "filenameScheme"
        static let embedThumbnail = "embedThumbnail"
        static let embedMetadata = "embedMetadata"
        static let downloadSubtitles = "downloadSubtitles"
        static let subtitleLanguage = "subtitleLanguage"
        static let rateLimitKBps = "rateLimitKBps"
        static let removeSponsorSegments = "removeSponsorSegments"
        static let lastUpdateCheck = "lastYTDLPUpdateCheck"
        static let lastAppUpdateCheck = "lastAppUpdateCheck"
        static let isPaused = "isPaused"
        static let appLanguage = "appLanguage"
    }

    var downloadDirectoryPath: String {
        didSet { defaults.set(downloadDirectoryPath, forKey: Key.downloadDirectory) }
    }
    /// User's desired concurrency. Always clamped to `1...Constants.maxConcurrentDownloads`.
    var concurrencyLimit: Int {
        didSet {
            let clamped = max(1, min(concurrencyLimit, Constants.maxConcurrentDownloads))
            if clamped != concurrencyLimit { concurrencyLimit = clamped; return }
            defaults.set(concurrencyLimit, forKey: Key.concurrencyLimit)
        }
    }
    var defaultKind: DownloadKind {
        didSet { defaults.set(defaultKind.rawValue, forKey: Key.defaultKind) }
    }
    var defaultQuality: VideoQuality {
        didSet { defaults.set(defaultQuality.rawValue, forKey: Key.defaultQuality) }
    }
    var defaultAllowAV1VP9: Bool {
        didSet { defaults.set(defaultAllowAV1VP9, forKey: Key.allowAV1VP9) }
    }
    var defaultAudioBitrateKbps: Int {
        didSet { defaults.set(defaultAudioBitrateKbps, forKey: Key.audioBitrate) }
    }
    var defaultAudioFormat: AudioFormat {
        didSet { defaults.set(defaultAudioFormat.rawValue, forKey: Key.audioFormat) }
    }
    var defaultVideoContainer: VideoContainer {
        didSet { defaults.set(defaultVideoContainer.rawValue, forKey: Key.videoContainer) }
    }
    var filenameScheme: FilenameScheme {
        didSet { defaults.set(filenameScheme.rawValue, forKey: Key.filenameScheme) }
    }
    var defaultEmbedThumbnail: Bool {
        didSet { defaults.set(defaultEmbedThumbnail, forKey: Key.embedThumbnail) }
    }
    var defaultEmbedMetadata: Bool {
        didSet { defaults.set(defaultEmbedMetadata, forKey: Key.embedMetadata) }
    }
    var defaultDownloadSubtitles: Bool {
        didSet { defaults.set(defaultDownloadSubtitles, forKey: Key.downloadSubtitles) }
    }
    var subtitleLanguage: String {
        didSet { defaults.set(subtitleLanguage, forKey: Key.subtitleLanguage) }
    }
    /// Global download speed limit in KB/s (0 = unlimited).
    var rateLimitKBps: Int {
        didSet { defaults.set(rateLimitKBps, forKey: Key.rateLimitKBps) }
    }
    /// Remove SponsorBlock segments (sponsors/self-promo/interaction) from downloads.
    var removeSponsorSegments: Bool {
        didSet { defaults.set(removeSponsorSegments, forKey: Key.removeSponsorSegments) }
    }
    /// When yt-dlp was last known to be up to date (drives its weekly check); nil while an update waits (ADR-0006).
    var lastUpdateCheck: Date? {
        didSet { defaults.set(lastUpdateCheck?.timeIntervalSince1970 ?? 0, forKey: Key.lastUpdateCheck) }
    }
    /// The folder as Finder calls it: "Descargas", not "Downloads", on a Mac in Spanish.
    var downloadDirectoryName: String { FileManager.default.displayName(atPath: downloadDirectoryPath) }
    /// When Grabby last asked for a newer version of itself and there was none (ADR-0026).
    var lastAppUpdateCheck: Date? {
        didSet { defaults.set(lastAppUpdateCheck?.timeIntervalSince1970 ?? 0, forKey: Key.lastAppUpdateCheck) }
    }
    /// Whether the download queue is paused (persisted so a pause survives relaunch — ADR-0011).
    var isPaused: Bool {
        didSet { defaults.set(isPaused, forKey: Key.isPaused) }
    }
    /// Chosen UI language code ("system" follows macOS; otherwise "en"/"es"/"fr"/"de"/"pt"/"it"). The
    /// app's strings come from the String Catalog; this overrides `AppleLanguages` so the user can pick a
    /// language independent of the system one. Only takes effect after a relaunch (ADR-0017).
    var appLanguage: String {
        didSet {
            defaults.set(appLanguage, forKey: Key.appLanguage)
            Self.applyAppleLanguages(appLanguage, to: defaults)
        }
    }

    var downloadDirectory: URL {
        URL(fileURLWithPath: downloadDirectoryPath, isDirectory: true)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        downloadDirectoryPath = defaults.string(forKey: Key.downloadDirectory) ?? Self.defaultDownloadsPath
        concurrencyLimit = (defaults.object(forKey: Key.concurrencyLimit) as? Int) ?? Constants.defaultConcurrentDownloads
        defaultKind = DownloadKind(rawValue: defaults.string(forKey: Key.defaultKind) ?? "") ?? .video
        defaultQuality = VideoQuality(rawValue: defaults.object(forKey: Key.defaultQuality) as? Int ?? 0) ?? .default
        defaultAllowAV1VP9 = defaults.bool(forKey: Key.allowAV1VP9)
        defaultAudioBitrateKbps = (defaults.object(forKey: Key.audioBitrate) as? Int) ?? Constants.defaultAudioBitrateKbps
        defaultAudioFormat = AudioFormat(rawValue: defaults.string(forKey: Key.audioFormat) ?? "") ?? .mp3
        defaultVideoContainer = VideoContainer(rawValue: defaults.string(forKey: Key.videoContainer) ?? "") ?? .mp4
        filenameScheme = FilenameScheme(rawValue: defaults.string(forKey: Key.filenameScheme) ?? "") ?? .titleAndId
        defaultEmbedThumbnail = (defaults.object(forKey: Key.embedThumbnail) as? Bool) ?? true
        defaultEmbedMetadata = (defaults.object(forKey: Key.embedMetadata) as? Bool) ?? true
        defaultDownloadSubtitles = defaults.bool(forKey: Key.downloadSubtitles)
        subtitleLanguage = defaults.string(forKey: Key.subtitleLanguage)
            ?? (Locale.current.language.languageCode?.identifier ?? "en")
        rateLimitKBps = defaults.integer(forKey: Key.rateLimitKBps)   // 0 (unlimited) when unset
        removeSponsorSegments = defaults.bool(forKey: Key.removeSponsorSegments)
        isPaused = defaults.bool(forKey: Key.isPaused)
        appLanguage = defaults.string(forKey: Key.appLanguage) ?? "system"
        func date(_ key: String) -> Date? {
            let stamp = defaults.double(forKey: key)
            return stamp > 0 ? Date(timeIntervalSince1970: stamp) : nil
        }
        lastUpdateCheck = date(Key.lastUpdateCheck)
        lastAppUpdateCheck = date(Key.lastAppUpdateCheck)

        // Re-clamp in case an old defaults value is out of range.
        concurrencyLimit = max(1, min(concurrencyLimit, Constants.maxConcurrentDownloads))
    }

    private static var defaultDownloadsPath: String {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first?.path(percentEncoded: false)
            ?? (NSHomeDirectory() + "/Downloads")
    }

    /// Override (or clear) the per-app language. macOS reads `AppleLanguages` at launch to pick which
    /// `.lproj` to load, so this only takes effect after a relaunch. "system" removes the override.
    static func applyAppleLanguages(_ code: String, to defaults: UserDefaults) {
        if code == "system" {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([code], forKey: "AppleLanguages")
        }
    }
}
