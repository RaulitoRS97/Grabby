//
//  DownloadProgress.swift
//  Grabby
//
//  Sendable value types streamed out of YTDLPService while a download runs. Parsed from yt-dlp's
//  `--progress-template` output (ADR-0005). Kept tiny and Sendable so they cross the actor boundary.
//

import Foundation

/// One progress sample for an in-flight download.
nonisolated struct DownloadProgress: Sendable, Equatable {
    /// yt-dlp status: typically `"downloading"` or `"finished"`.
    var status: String
    var downloadedBytes: Int?
    /// Best known total: `total_bytes` if available, else `total_bytes_estimate`.
    var totalBytes: Int?
    var speedBytesPerSecond: Double?
    var etaSeconds: Int?

    /// 0...1 when both downloaded and total are known.
    var fractionCompleted: Double? {
        guard let downloadedBytes, let totalBytes, totalBytes > 0 else { return nil }
        return min(1.0, Double(downloadedBytes) / Double(totalBytes))
    }

    /// True once the network transfer of the current stream is done (ffmpeg post-processing, if any,
    /// follows and is not reported by the progress template).
    var isFinished: Bool { status == "finished" }
}

/// An event emitted while a download runs. Stream completion (no error) means success; a thrown
/// error means failure.
nonisolated enum DownloadEvent: Sendable, Equatable {
    /// A progress sample.
    case progress(DownloadProgress)
    /// This is a live stream and its recording begins.
    case recordingStarted
    /// What begins now isn't a live stream: if the page had one before, its recording is over.
    case recordingEnded
    /// The absolute path of the produced file, reported by yt-dlp after the file is moved into place, or of the
    /// live recording that Grabby saved when yt-dlp couldn't finish it (ADR-0025).
    case producedFile(path: String)
}
