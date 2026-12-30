//
//  DownloadRequest.swift
//  Grabby
//
//  The user's choices for one download, plus the pure yt-dlp format-selection logic (ADR-0004).
//  `nonisolated` + `Sendable`: built on the main actor, consumed by the YTDLPService actor.
//  The full argv is assembled in YTDLPService.buildDownloadArguments (Phase 2); this type owns only
//  the format-selection fragments so the QuickTime-vs-resolution trade-off lives in one place.
//

import Foundation

nonisolated struct DownloadRequest: Sendable, Hashable {
    var url: String
    var kind: DownloadKind
    /// Max video resolution. Ignored for `.audio`.
    var quality: VideoQuality
    /// ADR-0004 toggle: when false, restrict to H.264 (`avc1`) for QuickTime compatibility; when
    /// true, allow AV1/VP9 so 1440p/2160p are reachable (may not play in QuickTime).
    var allowAV1VP9: Bool
    /// Audio bitrate (kbps) for lossy audio formats. Ignored for `.video` and lossless formats.
    var audioBitrateKbps: Int
    /// Audio container/codec when `kind == .audio`.
    var audioFormat: AudioFormat
    /// Merge container when `kind == .video`.
    var videoContainer: VideoContainer
    var destinationDirectory: URL
    /// Output filename layout (the "plantilla de nombre" setting).
    var filenameScheme: FilenameScheme
    /// Embed the video thumbnail as cover art (album art for MP3, poster for MP4).
    var embedThumbnail: Bool
    /// Embed title/artist/date metadata and chapter markers into the file.
    var embedMetadata: Bool
    /// Download and embed subtitles (video only).
    var downloadSubtitles: Bool
    /// Subtitle language code (e.g. "en", "es"). Used only when `downloadSubtitles` is on.
    var subtitleLanguage: String
    /// Whether YouTube's automatic subtitles will do. Off only for the second try of a video whose automatic
    /// ones were refused, which looks for the author's (ADR-0027).
    var automaticSubtitles = true
    /// When set, the embedded `album` tag is forced to this literal (the playlist/channel name). Grabby
    /// downloads each list entry as a standalone video, so yt-dlp has no `%(playlist_title)s` to read —
    /// we inject the title we already know (ADR-0020). nil for standalone downloads.
    var albumOverride: String?

    init(
        url: String,
        kind: DownloadKind = .video,
        quality: VideoQuality = .default,
        allowAV1VP9: Bool = false,
        audioBitrateKbps: Int = Constants.defaultAudioBitrateKbps,
        audioFormat: AudioFormat = .mp3,
        videoContainer: VideoContainer = .mp4,
        destinationDirectory: URL,
        filenameScheme: FilenameScheme = .titleAndId,
        embedThumbnail: Bool = true,
        embedMetadata: Bool = true,
        downloadSubtitles: Bool = false,
        subtitleLanguage: String = "en",
        albumOverride: String? = nil
    ) {
        self.url = url
        self.kind = kind
        self.quality = quality
        self.allowAV1VP9 = allowAV1VP9
        self.audioBitrateKbps = audioBitrateKbps
        self.audioFormat = audioFormat
        self.videoContainer = videoContainer
        self.destinationDirectory = destinationDirectory
        self.filenameScheme = filenameScheme
        self.embedThumbnail = embedThumbnail
        self.embedMetadata = embedMetadata
        self.downloadSubtitles = downloadSubtitles
        self.subtitleLanguage = subtitleLanguage
        self.albumOverride = albumOverride
    }
}

nonisolated extension DownloadRequest {

    /// Whether cover art is wanted AND the output format can hold it.
    var embedsCoverArt: Bool {
        embedThumbnail && (kind == .video || audioFormat.supportsCoverArt)
    }

    /// yt-dlp `-f` format selector.
    ///
    /// Video (ADR-0004):
    ///  - compat (H.264): avc1 video + best m4a audio, muxed; fall back to a muxed avc1 stream, then
    ///    to anything.
    ///  - allow AV1/VP9: any video + best audio; no codec restriction.
    /// The resolution limit is NOT here but in `sortOrder`: a `[height<=N]` filter reads a vertical
    /// 1080x1920 video as "1920p" and delivers 480x854 for 1080p.
    /// Audio (ADR-0014): prefer YouTube's NATIVE stream for the chosen codec so yt-dlp COPIES it
    /// instead of re-encoding — Opus → the opus stream, M4A → the AAC stream (itag 140). Each ends in
    /// `/ba/b` so a rare video lacking the native codec still downloads. MP3/FLAC/WAV take best audio
    /// (re-encoded/wrapped by the post-processing flags).
    ///
    /// The embedded player (ADR-0022) has no audio-only streams, so a bare `/b` would fetch the full
    /// 1080p60 video just to extract its audio. There, audio falls back to the smallest muxed streams
    /// that still carry full-quality AAC: 93 (360p HLS), then 18 (360p MP4).
    func formatSelector(for client: PlayerClient) -> String {
        switch kind {
        case .audio:
            let anyAudio = client == .embedded ? "ba/93/18/b" : "ba/b"
            switch audioFormat {
            case .opus:
                return "ba[acodec=opus]/\(anyAudio)"
            case .m4a:
                return "ba[ext=m4a]/ba[acodec~='^(aac|mp4a)']/140/\(anyAudio)"
            case .mp3, .flac, .wav:
                return anyAudio
            }
        case .video:
            return allowAV1VP9 ? "bv*+ba/b" : "bv*[vcodec^=avc1]+ba[ext=m4a]/b[vcodec^=avc1]/b"
        }
    }

    var formatSelector: String { formatSelector(for: .standard) }

    /// yt-dlp `-S` sort order. `nil` for audio (the selector already picks best audio).
    /// `res:N` is the quality limit, on the shorter side: the best version up to N or, if every one is
    /// larger, the smallest. For compat video, `vcodec:h264` prefers avc1 over av01/vp9 in the fallback.
    var sortOrder: String? {
        switch kind {
        case .audio:
            return nil
        case .video:
            let limit = "res:\(quality.maxHeight)"
            return allowAV1VP9 ? "\(limit),fps,vcodec,hdr,acodec" : "vcodec:h264,\(limit),acodec:m4a"
        }
    }

    /// Post-processing / output flags specific to the kind: MP3 extraction for audio, container
    /// merge for video. Returned as discrete argv elements (never a shell string — invariant I1).
    var postProcessingArguments: [String] {
        switch kind {
        case .audio:
            var args = ["-x", "--audio-format", audioFormat.rawValue]
            // Only a real lossy re-encode (MP3) honors a target bitrate. Opus/M4A copy the native
            // stream (yt-dlp ignores --audio-quality on a stream copy) and FLAC/WAV are lossless. For
            // M4A's rare opus→AAC fallback we deliberately let yt-dlp use its default bitrate instead
            // of detecting the chosen path at runtime (ADR-0014).
            if audioFormat.appliesBitrate {
                args += ["--audio-quality", "\(audioBitrateKbps)K"]
            }
            return args
        case .video:
            var args = ["--merge-output-format", videoContainer.rawValue]
            // --merge-output-format only acts when separate streams are merged. A single muxed stream
            // (all the embedded player has) would stay an MP4 although MKV was chosen.
            if videoContainer == .mkv { args += ["--remux-video", "mkv"] }
            return args
        }
    }
}
