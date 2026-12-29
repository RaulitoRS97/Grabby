//
//  LiveRecording.swift
//  Grabby
//
//  What makes a live recording different from any other download: it can't be downloaded again, so its
//  partial file is never thrown away (ADR-0025). The state lives in the job's sandbox, not in memory, so
//  it also survives a crash or quitting mid-recording. Pure file operations, testable on their own.
//

import Foundation

nonisolated enum LiveRecording {

    /// Present in the sandbox of a job that is recording a live stream. Holds the name of its file without the
    /// extension: a page can also have left there part of another video.
    private static let markerName = ".live"

    /// `file` is the one the recording will end up in. yt-dlp names after it all the files it needs meanwhile.
    /// Not through `URL` nor read back as text: both drop an invisible mark (U+FEFF) that some titles begin with.
    static func mark(_ sandbox: URL, file: String) {
        let name = ((file as NSString).lastPathComponent as NSString).deletingPathExtension
        try? Data(name.utf8).write(to: sandbox.appending(path: markerName), options: .atomic)
    }

    static func isMarked(_ sandbox: URL) -> Bool {
        FileManager.default.fileExists(atPath: sandbox.appending(path: markerName).path)
    }

    /// Its recording has been delivered: nothing in the sandbox needs saving any more.
    static func unmark(_ sandbox: URL) {
        try? FileManager.default.removeItem(at: sandbox.appending(path: markerName))
    }

    /// Whether something has been recorded already.
    static func hasRecording(in sandbox: URL) -> Bool {
        !recordedFiles(in: sandbox).isEmpty
    }

    /// The stream is over and yt-dlp is processing what it recorded.
    static func hasEnded(in sandbox: URL) -> Bool {
        guard let file = recordedFiles(in: sandbox).first else { return false }
        return file.pathExtension != "part"
    }

    /// Save what was recorded when yt-dlp couldn't finish the job. Returns where the recording is now
    /// (still inside the sandbox if it couldn't be moved), or nil if the sandbox holds none.
    static func rescue(from sandbox: URL, to destination: URL) -> URL? {
        let saved = recordedFiles(in: sandbox).map { file -> URL in
            let named = sandbox.appending(path: finalName(of: file))
            if named != file { try? FileManager.default.moveItem(at: file, to: named) }
            let source = FileManager.default.fileExists(atPath: named.path) ? named : file
            return YTDLPService.promoteFinal(from: source, to: destination)
        }
        return saved.first
    }

    /// Empty a sandbox left behind by a run that is over. Returns its recording, if it had one, saved in
    /// `destination`. The sandbox stays only when that recording couldn't be moved out.
    @discardableResult
    static func clear(_ sandbox: URL, savingTo destination: URL) -> URL? {
        let saved = rescue(from: sandbox, to: destination)
        if let saved, isInside(saved, sandbox) { return saved }
        try? FileManager.default.removeItem(at: sandbox)
        return saved
    }

    static func isInside(_ file: URL, _ sandbox: URL) -> Bool {
        file.deletingLastPathComponent().standardizedFileURL.path == sandbox.standardizedFileURL.path
    }

    /// Changes whenever something in the sandbox is written. yt-dlp rewrites the whole recording a few
    /// times before delivering it; while this keeps changing, it is working and not hung.
    static func activity(in sandbox: URL) -> [String: [Double]] {
        var result: [String: [Double]] = [:]
        for file in contents(of: sandbox) {
            let values = try? file.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
            result[file.lastPathComponent] = [Double(values?.fileSize ?? 0),
                                              values?.contentModificationDate?.timeIntervalSince1970 ?? 0]
        }
        return result
    }

    // MARK: Which file is the recording

    /// Everything else in the sandbox (cover art, subtitles, yt-dlp's notes) is not the recording. These are
    /// yt-dlp's own video and audio extensions, plus the transport stream's and its name for an unknown one.
    private static let mediaExtensions: Set<String> = [
        "avi", "flv", "mkv", "mov", "mp4", "webm", "3g2", "3gp", "f4v", "mk3d", "divx", "mpg", "mpeg", "ogv",
        "m4v", "wmv", "ts", "mts", "m2ts", "unknown_video",
        "aiff", "alac", "flac", "m4a", "mka", "mp3", "ogg", "opus", "wav", "aac", "ape", "asf", "f4a", "f4b",
        "m4b", "m4r", "oga", "ogx", "spx", "vorbis", "wma", "weba",
    ]

    /// None if the sandbox isn't marked. While recording, the `.part` file. Once yt-dlp is processing it, the
    /// OLDEST one: the newer ones are half-written results, and each step that ends well replaces its source.
    private static func recordedFiles(in sandbox: URL) -> [URL] {
        guard let bytes = try? Data(contentsOf: sandbox.appending(path: markerName)) else { return [] }
        let name = String(decoding: bytes, as: UTF8.self)
        let files = contents(of: sandbox).filter {
            $0.lastPathComponent.hasPrefix(name + ".") && ((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0) > 0
        }
        let unfinished = files.filter {
            $0.pathExtension == "part" && mediaExtensions.contains($0.deletingPathExtension().pathExtension.lowercased())
        }
        guard unfinished.isEmpty else { return unfinished }
        // yt-dlp writes each result as `<name>.temp.<ext>`. Some disks date files to the second, so the last
        // write and the size break ties: a source was complete before its result began.
        func age(_ file: URL) -> (Date, Date, Int) {
            let values = try? file.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey, .fileSizeKey])
            return (values?.creationDate ?? .distantFuture, values?.contentModificationDate ?? .distantFuture,
                    -(values?.fileSize ?? 0))
        }
        return files.filter {
            mediaExtensions.contains($0.pathExtension.lowercased()) && $0.deletingPathExtension().pathExtension != "temp"
        }.min { age($0) < age($1) }.map { [$0] } ?? []
    }

    /// The name without `.part`, and with the extension of what is really inside: yt-dlp records live
    /// streams as MPEG-TS (playable even if cut short) under the name the finished file would have.
    private static func finalName(of file: URL) -> String {
        let base = file.pathExtension == "part" ? file.deletingPathExtension() : file
        guard isTransportStream(file) else { return base.lastPathComponent }
        return base.deletingPathExtension().appendingPathExtension("ts").lastPathComponent
    }

    /// MPEG-TS is a sequence of 188-byte packets that start with 0x47.
    private static func isTransportStream(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let head = try? handle.read(upToCount: 189), head.count == 189 else { return false }
        return head[head.startIndex] == 0x47 && head[head.startIndex + 188] == 0x47
    }

    private static func contents(of directory: URL) -> [URL] {
        (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey, .creationDateKey])) ?? []
    }
}
