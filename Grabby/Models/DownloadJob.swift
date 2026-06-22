//
//  DownloadJob.swift
//  Grabby
//
//  SwiftData model backing the queue and the history. Enums are stored as raw strings (bulletproof
//  in predicates and migrations) with typed accessors. Used only on the main ModelContext — see
//  CLAUDE.md ("SwiftData en MainActor"); live progress is kept in-memory by DownloadManager, so
//  only state transitions and final results are persisted here (no per-tick write storm).
//

import Foundation
import SwiftData

@Model
final class DownloadJob {
    /// Stable identity for this queued/finished download.
    @Attribute(.unique) var id: UUID

    var sourceURL: String
    var title: String
    var thumbnailURL: String?

    /// `DownloadKind` raw value.
    var kindRaw: String
    /// Max video height requested (px). Meaningless for audio.
    var qualityHeight: Int
    /// ADR-0004 toggle snapshot.
    var allowAV1VP9: Bool
    /// MP3 bitrate requested (kbps). Meaningless for video.
    var audioBitrateKbps: Int
    /// Destination directory chosen when the job was created (so the queue survives relaunch and
    /// retries reuse the original folder).
    var destinationPath: String

    /// `DownloadState` raw value.
    var stateRaw: String

    /// Absolute path of the produced file once completed.
    var outputPath: String?
    /// Human-readable failure reason when `state == .failed`.
    var errorMessage: String?
    /// Size of the produced file in bytes, when known.
    var fileSizeBytes: Int?

    var createdAt: Date
    var completedAt: Date?

    // Snapshot of the request options so the actual download (and retries) honor the user's choices
    // rather than falling back to defaults.
    var filenameSchemeRaw: String = FilenameScheme.titleAndId.rawValue
    var audioFormatRaw: String = AudioFormat.mp3.rawValue
    var videoContainerRaw: String = VideoContainer.mp4.rawValue
    var embedThumbnail: Bool = true
    var embedMetadata: Bool = true
    var downloadSubtitles: Bool = false
    var subtitleLanguage: String = "en"
    /// Forces the embedded `album` tag to the playlist/channel name for list downloads (ADR-0020).
    /// Persisted so a retry reuses it; nil for standalone downloads.
    var albumOverride: String? = nil

    init(
        id: UUID = UUID(),
        sourceURL: String,
        title: String,
        thumbnailURL: String? = nil,
        kind: DownloadKind,
        qualityHeight: Int,
        allowAV1VP9: Bool,
        audioBitrateKbps: Int,
        audioFormat: AudioFormat = .mp3,
        videoContainer: VideoContainer = .mp4,
        destinationPath: String,
        filenameScheme: FilenameScheme = .titleAndId,
        embedThumbnail: Bool = true,
        embedMetadata: Bool = true,
        downloadSubtitles: Bool = false,
        subtitleLanguage: String = "en",
        albumOverride: String? = nil,
        state: DownloadState = .queued,
        createdAt: Date = .now
    ) {
        self.id = id
        self.sourceURL = sourceURL
        self.title = title
        self.thumbnailURL = thumbnailURL
        self.kindRaw = kind.rawValue
        self.qualityHeight = qualityHeight
        self.allowAV1VP9 = allowAV1VP9
        self.audioBitrateKbps = audioBitrateKbps
        self.audioFormatRaw = audioFormat.rawValue
        self.videoContainerRaw = videoContainer.rawValue
        self.destinationPath = destinationPath
        self.filenameSchemeRaw = filenameScheme.rawValue
        self.embedThumbnail = embedThumbnail
        self.embedMetadata = embedMetadata
        self.downloadSubtitles = downloadSubtitles
        self.subtitleLanguage = subtitleLanguage
        self.albumOverride = albumOverride
        self.stateRaw = state.rawValue
        self.createdAt = createdAt
    }

    var kind: DownloadKind {
        get { DownloadKind(rawValue: kindRaw) ?? .video }
        set { kindRaw = newValue.rawValue }
    }

    var state: DownloadState {
        get { DownloadState(rawValue: stateRaw) ?? .queued }
        set { stateRaw = newValue.rawValue }
    }

    /// Rebuild the `DownloadRequest` that produced this job (used to start/retry it).
    func makeRequest() -> DownloadRequest {
        DownloadRequest(
            url: sourceURL,
            kind: kind,
            quality: VideoQuality(rawValue: qualityHeight) ?? .default,
            allowAV1VP9: allowAV1VP9,
            audioBitrateKbps: audioBitrateKbps,
            audioFormat: AudioFormat(rawValue: audioFormatRaw) ?? .mp3,
            videoContainer: VideoContainer(rawValue: videoContainerRaw) ?? .mp4,
            destinationDirectory: URL(fileURLWithPath: destinationPath, isDirectory: true),
            filenameScheme: FilenameScheme(rawValue: filenameSchemeRaw) ?? .titleAndId,
            embedThumbnail: embedThumbnail,
            embedMetadata: embedMetadata,
            downloadSubtitles: downloadSubtitles,
            subtitleLanguage: subtitleLanguage,
            albumOverride: albumOverride
        )
    }
}
