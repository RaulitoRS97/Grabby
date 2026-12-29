//
//  VideoMetadata.swift
//  Grabby
//
//  Decodable view of the JSON that `yt-dlp -J` (--dump-single-json) emits for a single video.
//  Only the subset Grabby needs is decoded. `nonisolated` + `Sendable` so it can be decoded off
//  the main actor inside YTDLPService and handed back to the UI.
//

import Foundation

nonisolated struct VideoMetadata: Decodable, Sendable, Identifiable, Hashable {
    let id: String
    let title: String
    /// Length in seconds.
    let duration: Double?
    let thumbnailURL: String?
    let uploader: String?
    let channel: String?
    let viewCount: Int?
    /// `YYYYMMDD` (UTC) as emitted by yt-dlp.
    let uploadDate: String?
    let webpageURL: String?
    let formats: [Format]
    /// Set by the service, not decoded: the embedded player answered (ADR-0022), so `formats` lacks
    /// everything above 1080p and every audio-only stream the video may really have.
    var isFromEmbeddedPlayer = false

    enum CodingKeys: String, CodingKey {
        case id, title, duration
        case thumbnailURL = "thumbnail"
        case uploader, channel
        case viewCount = "view_count"
        case uploadDate = "upload_date"
        case webpageURL = "webpage_url"
        case formats
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)            // id/title are required — a video must have them
        title = try c.decode(String.self, forKey: .title)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration)
        thumbnailURL = try c.decodeIfPresent(String.self, forKey: .thumbnailURL)
        uploader = try c.decodeIfPresent(String.self, forKey: .uploader)
        channel = try c.decodeIfPresent(String.self, forKey: .channel)
        viewCount = try c.decodeIfPresent(Int.self, forKey: .viewCount)
        uploadDate = try c.decodeIfPresent(String.self, forKey: .uploadDate)
        webpageURL = try c.decodeIfPresent(String.self, forKey: .webpageURL)
        // A probe can exit 0 yet omit `formats` (some live/non-resolvable items). Degrade to [] instead
        // of a generic decode failure — an empty-formats video then surfaces the precise "no downloadable
        // formats" message at download time, consistent with the rest of the malformed-JSON handling (M2).
        formats = try c.decodeIfPresent([Format].self, forKey: .formats) ?? []
    }

    /// A single available format. yt-dlp returns many; Grabby only reads what the picker needs.
    nonisolated struct Format: Decodable, Sendable, Hashable {
        let formatID: String
        let ext: String?
        let vcodec: String?
        let acodec: String?
        let height: Int?
        let width: Int?
        let fps: Double?
        let tbr: Double?
        let abr: Double?
        let filesize: Int?
        let filesizeApprox: Int?
        let formatNote: String?

        enum CodingKeys: String, CodingKey {
            case formatID = "format_id"
            case ext, vcodec, acodec, height, width, fps, tbr, abr
            case filesize
            case filesizeApprox = "filesize_approx"
            case formatNote = "format_note"
        }

        /// True when this format carries a video stream (not "audio only").
        var hasVideo: Bool {
            guard let vcodec, vcodec != "none", !vcodec.isEmpty else { return false }
            return true
        }

        /// The "1080" of "1080p": the shorter side, as yt-dlp's `res` measures it. A vertical 1080x1920
        /// video is 1080p too (ADR-0004).
        var resolution: Int? { [width, height].compactMap(\.self).filter { $0 > 0 }.min() }

        /// True for H.264 / AVC (QuickTime-friendly), i.e. vcodec starts with `avc1`.
        var isH264: Bool { (vcodec ?? "").hasPrefix("avc1") }
    }
}

nonisolated extension VideoMetadata {
    /// `H:MM:SS` / `M:SS` representation of `duration`, or "—" when unknown.
    var durationString: String {
        guard let duration, duration.isFinite, duration >= 0 else { return "—" }
        let total = Int(duration.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0
            ? String(format: "%d:%02d:%02d", h, m, s)
            : String(format: "%d:%02d", m, s)
    }

    /// Distinct video resolutions available, descending.
    var availableResolutions: [Int] {
        Set(formats.filter(\.hasVideo).compactMap(\.resolution)).sorted(by: >)
    }

    /// Highest video resolution available, or nil if the source has no video.
    var maxAvailableResolution: Int? { availableResolutions.first }

    /// The quality steps worth offering for this video: up to the first one that reaches its best
    /// version. Rounded UP, because a widescreen "1080p" is only 1920x798: stopping at 720p, the last
    /// step below 798, would hide the best version. All of them when the resolution is unknown.
    var availableQualities: [VideoQuality] {
        guard let best = maxAvailableResolution,
              let top = VideoQuality.allCases.first(where: { $0.maxHeight >= best })
        else { return VideoQuality.allCases }
        return VideoQuality.allCases.filter { $0.maxHeight <= top.maxHeight }
    }

    /// Best audio-only format (highest bitrate).
    var bestAudioFormat: Format? {
        formats
            .filter { !$0.hasVideo && ($0.acodec ?? "none") != "none" }
            .max { ($0.abr ?? $0.tbr ?? 0) < ($1.abr ?? $1.tbr ?? 0) }
    }

    /// Whether yt-dlp can copy `format`'s audio without re-encoding it (ADR-0014), or nil when the
    /// source doesn't say which codecs it has. Mirrors the `-f` selectors: they pick an audio-only
    /// stream when there is one, and a muxed one otherwise (all the embedded player has, ADR-0022).
    func canCopyAudio(as format: AudioFormat) -> Bool? {
        let audible = formats.filter { ($0.acodec ?? "none") != "none" }
        guard !audible.isEmpty else { return nil }
        let audioOnly = audible.filter { !$0.hasVideo }
        func has(_ codecs: [String], in pool: [Format]) -> Bool {
            pool.contains { candidate in codecs.contains { (candidate.acodec ?? "").hasPrefix($0) } }
        }
        switch format {
        case .opus: return has(["opus"], in: audioOnly)
        case .m4a: return has(["mp4a", "aac"], in: audioOnly.isEmpty ? audible : audioOnly)
        case .mp3, .flac, .wav: return false
        }
    }

    /// A format of the resolution that `DownloadRequest` lands on: the best one up to `maxHeight` or, if
    /// every one is larger, the smallest. H.264 only when `preferH264` and there is any. Within a resolution
    /// it takes the highest bitrate, not yt-dlp's exact choice, so sizes are an estimate.
    func bestVideoFormat(maxHeight: Int, preferH264: Bool) -> Format? {
        let candidates = formats.filter { $0.hasVideo && $0.resolution != nil }
        let pool = (preferH264 && candidates.contains(where: \.isH264))
            ? candidates.filter(\.isH264)
            : candidates
        func rank(_ format: Format) -> (Int, Double) {
            let resolution = format.resolution ?? 0
            return (resolution <= maxHeight ? resolution : -resolution, format.tbr ?? 0)
        }
        return pool.max { rank($0) < rank($1) }
    }

    /// Estimated total size (bytes) for a muxed video download at `maxHeight`.
    func estimatedVideoBytes(maxHeight: Int, preferH264: Bool) -> Int? {
        guard let format = bestVideoFormat(maxHeight: maxHeight, preferH264: preferH264) else {
            return bestAudioFormat?.estimatedBytes(duration: duration)
        }
        let videoBytes = format.estimatedBytes(duration: duration)
        // A muxed format already carries audio; only add a separate audio stream for video-only ones.
        let isVideoOnly = (format.acodec ?? "none") == "none"
        let audioBytes = isVideoOnly ? bestAudioFormat?.estimatedBytes(duration: duration) : nil
        switch (videoBytes, audioBytes) {
        case let (v?, a?):
            // Overflow-safe: a crafted/corrupt `filesize` near Int.max in two formats would otherwise
            // trap `v + a`. Degrade to nil ("—") like the rest of the malformed-JSON handling (M2).
            let sum = v.addingReportingOverflow(a)
            return sum.overflow ? nil : sum.partialValue
        case let (v?, nil): return v
        case let (nil, a?): return a
        default: return nil
        }
    }

    /// Estimated size (bytes) for an extracted MP3 at `bitrateKbps`.
    func estimatedAudioBytes(bitrateKbps: Int) -> Int? {
        guard let duration, duration > 0, bitrateKbps > 0 else { return nil }
        return clampedBytes(Double(bitrateKbps) * 1000 * duration / 8)
    }
}

nonisolated extension VideoMetadata.Format {
    /// Best size estimate (bytes): exact filesize, the approximation, or bitrate × duration.
    func estimatedBytes(duration: Double?) -> Int? {
        if let filesize, filesize >= 0 { return filesize }
        if let filesizeApprox, filesizeApprox >= 0 { return filesizeApprox }
        if let tbr, let duration, tbr > 0, duration > 0 { return clampedBytes(tbr * 1000 * duration / 8) }
        return nil
    }
}

/// Convert a byte count to Int, returning nil for non-finite/negative/overflowing values (so a
/// malformed JSON degrades to "—" instead of trapping).
private nonisolated func clampedBytes(_ value: Double) -> Int? {
    guard value.isFinite, value >= 0, value < Double(Int.max) else { return nil }
    return Int(value)
}
