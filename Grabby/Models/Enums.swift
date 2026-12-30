//
//  Enums.swift
//  Grabby
//
//  Small value types shared across models, services and views. Marked `nonisolated` so they can
//  cross the actor boundary freely under the project's MainActor-by-default isolation.
//

import Foundation

/// What to produce from a URL: a muxed MP4 video, or an extracted MP3 audio file.
nonisolated enum DownloadKind: String, Codable, CaseIterable, Sendable, Identifiable {
    case video
    case audio

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .video: return String(localized: "Video (MP4)")
        case .audio: return String(localized: "Audio")
        }
    }

    var systemImage: String {
        switch self {
        case .video: return "film"
        case .audio: return "music.note"
        }
    }
}

/// Audio container/codec for extraction (yt-dlp `--audio-format`). Lossless formats ignore bitrate.
nonisolated enum AudioFormat: String, Codable, CaseIterable, Sendable, Identifiable {
    case mp3
    case m4a
    case opus
    case flac
    case wav

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mp3: return String(localized: "MP3")
        case .m4a: return String(localized: "M4A (AAC)")
        case .opus: return String(localized: "Opus")
        case .flac: return String(localized: "FLAC (lossless)")
        case .wav: return String(localized: "WAV (lossless)")
        }
    }

    /// Lossless formats are stored at full quality, so the bitrate setting doesn't apply.
    var isLossless: Bool { self == .flac || self == .wav }

    /// Whether the container can hold cover art. WAV can't, and yt-dlp treats `--embed-thumbnail` on it
    /// as a fatal error AFTER downloading, so the flag must not be sent at all.
    var supportsCoverArt: Bool { self != .wav }

    /// Whether the user's bitrate selection actually applies. Only a format that is ALWAYS re-encoded
    /// to a lossy codec honors `--audio-quality`: MP3. Opus and M4A copy YouTube's native stream (the
    /// `-f` selector prefers the matching native codec, so yt-dlp does a stream copy and ignores any
    /// bitrate); FLAC/WAV are lossless. See ADR-0014.
    var appliesBitrate: Bool {
        switch self {
        case .mp3: return true
        case .opus, .m4a, .flac, .wav: return false
        }
    }
}

/// Container used when merging video+audio (yt-dlp `--merge-output-format`).
nonisolated enum VideoContainer: String, Codable, CaseIterable, Sendable, Identifiable {
    case mp4
    case mkv

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .mp4: return String(localized: "MP4 (most compatible)")
        case .mkv: return String(localized: "MKV (any codec / multi-subtitle)")
        }
    }
}

/// Target video quality: the "1080" of "1080p". It measures the SHORTER side of the picture, which is the
/// height only when the video is horizontal (ADR-0004). Values mirror `Constants.videoHeights`.
nonisolated enum VideoQuality: Int, Codable, CaseIterable, Sendable, Identifiable {
    case p480 = 480
    case p720 = 720
    case p1080 = 1080
    case p1440 = 1440
    case p2160 = 2160

    var id: Int { rawValue }

    /// Limit passed to yt-dlp's `res:N` sort key, in pixels of the shorter side.
    var maxHeight: Int { rawValue }

    /// A name, not an amount: localized, most regions would write it as "1,080p".
    var displayName: String { "\(rawValue)p" }

    /// Heights above 1080 are, in practice, only served as AV1/VP9 on YouTube — selecting them in
    /// QuickTime-compatible (H.264) mode usually falls back to a lower resolution (see ADR-0004).
    var typicallyRequiresAV1VP9: Bool { rawValue > 1080 }

    static let `default` = VideoQuality.p1080
}

/// Lifecycle of a download. Persisted as a raw string on `DownloadJob`.
nonisolated enum DownloadState: String, Codable, Sendable {
    case queued
    case downloading
    case completed
    case failed
    case cancelled

    var isTerminal: Bool {
        switch self {
        case .completed, .failed, .cancelled: return true
        case .queued, .downloading: return false
        }
    }

    var displayName: String {
        switch self {
        case .queued: return String(localized: "Queued")
        case .downloading: return String(localized: "Downloading")
        case .completed: return String(localized: "Completed")
        case .failed: return String(localized: "Failed")
        case .cancelled: return String(localized: "Cancelled")
        }
    }
}
