//
//  YTDLPArgumentsTests.swift
//  GrabbyTests
//
//  Guardians for invariant I1 (no shell — argv-direct), the ADR-0018 readable-filenames decision
//  (no --restrict-filenames), and the ADR-0004 format-selection logic. See docs/pruebas.md.
//

import Foundation
import Testing
@testable import Grabby

struct YTDLPArgumentsTests {

    private static let tmp = URL(fileURLWithPath: "/tmp/grabby-tests")

    // MARK: Invariant I1 — the user's URL is one literal argv element, never a shell string.

    @Test func urlWithMetacharactersTravelsAsSingleArgument() {
        // Backticks, $(), ;, |, & — anything a shell would interpret. None of it must be parsed.
        let nasty = "https://youtu.be/x?a=1&b=2;`whoami`$(rm -rf ~)|cat > /tmp/pwn"
        let request = DownloadRequest(url: nasty, destinationDirectory: Self.tmp)
        let args = YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)

        // It appears exactly once, unchanged, and as the final element handed to Process.
        #expect(args.filter { $0 == nasty }.count == 1)
        #expect(args.last == nasty)
        // No shell is ever invoked.
        #expect(!args.contains("/bin/sh"))
        #expect(!args.contains("bash"))
        #expect(!args.contains("-c"))
        // Sabotage detector: the URL is never embedded *inside* some other argument (which is what a
        // shell-string construction would produce). Reverting to `/bin/sh -c "...\(url)..."` fails.
        #expect(args.allSatisfy { $0 == nasty || !$0.contains(nasty) })
    }

    @Test func metadataArgumentsUrlIsSingleFinalElement() {
        let nasty = "https://x/?q=`id`&z=$(touch /tmp/pwn)"
        let args = YTDLPService.metadataArguments(url: nasty)
        #expect(args.last == nasty)
        #expect(args.filter { $0 == nasty }.count == 1)
        #expect(args.contains("-J"))
    }

    // MARK: N3 — a `--` end-of-options marker precedes the URL so a leading-dash URL can't be an option.

    @Test func urlIsGuardedByEndOfOptionsMarker() {
        let hostile = "--exec=touch ~/pwned"   // would be a yt-dlp option without the `--` guard
        for args in [
            YTDLPService.metadataArguments(url: hostile),
            YTDLPService.playlistArguments(url: hostile),
            YTDLPService.downloadArguments(
                request: DownloadRequest(url: hostile, destinationDirectory: Self.tmp),
                ffmpegDirectory: nil),
        ] {
            #expect(args.last == hostile)                          // URL is the final element…
            guard let dashDash = args.lastIndex(of: "--") else {
                Issue.record("missing `--` end-of-options marker"); continue
            }
            #expect(dashDash == args.count - 2)                    // …immediately preceded by `--`
        }
    }

    // MARK: ADR-0018 — readable filenames (NO --restrict-filenames), so titles keep spaces/parens/accents.
    // Path safety no longer rides on this flag: it's the RELATIVE `-o` inside a per-job sandbox (ADR-0016)
    // plus yt-dlp's default sanitization. Sabotage: re-add `--restrict-filenames` → this trips.

    @Test func downloadArgumentsKeepReadableFilenames() {
        let request = DownloadRequest(url: "https://x", destinationDirectory: Self.tmp)
        let args = YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)
        #expect(!args.contains("--restrict-filenames"))
    }

    @Test func downloadArgumentsAreDeterministic() {
        // --ignore-config keeps a user ~/.config/yt-dlp from changing behaviour.
        let request = DownloadRequest(url: "https://x", destinationDirectory: Self.tmp)
        let args = YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)
        #expect(args.contains("--ignore-config"))
        #expect(args.contains("--no-playlist"))
        // -N reads the calibrated constant (binding), not a re-inlined literal.
        if let i = args.firstIndex(of: "-N") {
            #expect(args[args.index(after: i)] == "\(Constants.concurrentFragments)")
        } else {
            Issue.record("-N (concurrent fragments) flag missing")
        }
        // --fragment-retries rides out flaky HLS fragments and binds to the constant (not a literal).
        // Sabotage: drop the flag, or hardcode the number → fails.
        if let i = args.firstIndex(of: "--fragment-retries") {
            #expect(args[args.index(after: i)] == "\(Constants.fragmentRetries)")
        } else {
            Issue.record("--fragment-retries flag missing")
        }
    }

    // MARK: ADR-0016 — yt-dlp downloads into a per-job sandbox (-P home + RELATIVE -o); Grabby promotes
    // the finished file out and nukes the sandbox, so the destination only ever sees completed files.

    private func oValue(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "-o"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }
    private func pValue(_ args: [String]) -> String? {
        guard let i = args.firstIndex(of: "-P"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    @Test func sandboxIsolatesDownloadViaHomePathAndRelativeOutput() {
        let dest = URL(fileURLWithPath: "/tmp/grabby-dest", isDirectory: true)
        let jobID = UUID()
        let sandbox = YTDLPService.intermediateDirectory(for: jobID, in: dest)
        // A hidden per-job subdir of the destination (same volume → promoting the final is a rename).
        #expect(sandbox.deletingLastPathComponent().lastPathComponent == ".grabby-tmp")
        #expect(sandbox.lastPathComponent == jobID.uuidString)

        let request = DownloadRequest(url: "u", kind: .audio, destinationDirectory: dest)
        let args = YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil, intermediateDirectory: sandbox)
        // Everything is written into the sandbox via `-P home:`…
        #expect(pValue(args) == "home:\(sandbox.path(percentEncoded: false))")
        // …with a RELATIVE `-o` — an absolute -o would make yt-dlp IGNORE --paths (the original bug).
        #expect(oValue(args)?.hasPrefix("/") == false)
        #expect(oValue(args)?.contains("%(ext)s") == true)
        // No `temp:` path (home covers intermediates too); only one `-P` (home).
        #expect(args.filter { $0 == "-P" }.count == 1)
        #expect(pValue(args)?.hasPrefix("temp:") == false)

        // With no sandbox, home falls back to the real destination (still relative -o).
        let plain = YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)
        #expect(pValue(plain) == "home:\(dest.path(percentEncoded: false))")
        #expect(oValue(plain)?.hasPrefix("/") == false)
    }

    @Test func promoteFinalMovesOutAndAvoidsNameCollision() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-promote-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func sandboxFile(_ name: String, _ content: String) throws -> URL {
            let box = dir.appendingPathComponent("box-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
            let f = box.appendingPathComponent(name); try Data(content.utf8).write(to: f); return f
        }

        let landed1 = YTDLPService.promoteFinal(from: try sandboxFile("Song.mp3", "a"), to: dir)
        #expect(landed1.lastPathComponent == "Song.mp3")
        #expect(FileManager.default.fileExists(atPath: landed1.path))

        // Same name again → must NOT overwrite; lands as "Song (1).mp3", original intact.
        let landed2 = YTDLPService.promoteFinal(from: try sandboxFile("Song.mp3", "b"), to: dir)
        #expect(landed2.lastPathComponent == "Song (1).mp3")
        #expect(try String(contentsOf: landed1, encoding: .utf8) == "a")
    }

    @Test func promoteFinalKeepsFileInSandboxWhenMoveFails() throws {
        // On a move failure, promoteFinal must return the ORIGINAL sandbox URL (not the would-be target),
        // so the only copy survives and download() keeps the sandbox. A non-existent destination dir makes
        // moveItem throw (missing parent). Sabotage: `catch { return target }` → claims a phantom landing,
        // a later remove sweeps the sandbox and destroys the file → this test fails.
        let box = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-box-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: box, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: box) }
        let sandboxFile = box.appendingPathComponent("Song.mp4")
        try Data("final".utf8).write(to: sandboxFile)
        let missingDest = FileManager.default.temporaryDirectory
            .appendingPathComponent("grabby-gone-\(UUID().uuidString)", isDirectory: true)   // never created

        let landed = YTDLPService.promoteFinal(from: sandboxFile, to: missingDest)
        #expect(landed == sandboxFile)                                    // returned unmoved…
        #expect(FileManager.default.fileExists(atPath: sandboxFile.path)) // …and still on disk
    }

    @Test func homePathIsNotEscaped() {
        // yt-dlp doesn't read `-P` as a template: a `%%` would stay as it is and name another folder. What it
        // really does is checked in RealYTDLPOptionsTests.worksInTheFolderItIsGiven.
        let dest = URL(fileURLWithPath: "/Users/x/100%off", isDirectory: true)
        let request = DownloadRequest(url: "u", kind: .audio, destinationDirectory: dest)
        #expect(pValue(YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil))
                == "home:/Users/x/100%off/")
    }

    // MARK: ADR-0004 — H.264 by default, AV1/VP9 only when the toggle is on.

    @Test func compatModeRestrictsToAvc1() {
        let request = DownloadRequest(url: "u", kind: .video, quality: .p1080,
                                      allowAV1VP9: false, destinationDirectory: Self.tmp)
        #expect(request.formatSelector == "bv*[vcodec^=avc1]+ba[ext=m4a]/b[vcodec^=avc1]/b")
        #expect(request.sortOrder == "vcodec:h264,res:1080,acodec:m4a")
    }

    @Test func fourKModeDropsCodecFilter() {
        let request = DownloadRequest(url: "u", kind: .video, quality: .p2160,
                                      allowAV1VP9: true, destinationDirectory: Self.tmp)
        #expect(request.formatSelector == "bv*+ba/b")
        #expect(request.sortOrder == "res:2160,fps,vcodec,hdr,acodec")
    }

    @Test func audioUsesMp3PostProcessing() {
        let request = DownloadRequest(url: "u", kind: .audio, audioBitrateKbps: 320,
                                      destinationDirectory: Self.tmp)
        let pp = request.postProcessingArguments
        #expect(pp.contains("-x"))
        #expect(pp.contains("mp3"))
        #expect(pp.contains("320K"))
        #expect(request.sortOrder == nil)
    }

    // MARK: ADR-0014 — audio format selector prefers the NATIVE codec (copy, no re-encode).

    /// The `-f` value as it lands in the generated argv (not just `request.formatSelector`), so the
    /// guard also pins that `downloadArguments` wires the selector through verbatim.
    private static func audioFormatSelectorInArgv(_ format: AudioFormat, bitrate: Int = 192) -> String? {
        let args = audioArgs(format, bitrate: bitrate)
        guard let i = args.firstIndex(of: "-f"), args.indices.contains(i + 1) else { return nil }
        return args[i + 1]
    }

    private static func audioArgs(_ format: AudioFormat, bitrate: Int = 192) -> [String] {
        let request = DownloadRequest(url: "u", kind: .audio, audioBitrateKbps: bitrate,
                                      audioFormat: format, destinationDirectory: tmp)
        return YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)
    }

    @Test func audioFormatSelectorPrefersNativeCodec() {
        // Opus/M4A pick the native stream so yt-dlp copies it; the regex string must travel verbatim
        // (single quotes, `^`, `|` intact — it's one argv element, never a shell token). MP3/FLAC/WAV
        // take best audio. Each keeps its `/ba/b` fallback for a video lacking the native codec.
        #expect(Self.audioFormatSelectorInArgv(.opus) == "ba[acodec=opus]/ba/b")
        #expect(Self.audioFormatSelectorInArgv(.m4a)  == "ba[ext=m4a]/ba[acodec~='^(aac|mp4a)']/140/ba/b")
        #expect(Self.audioFormatSelectorInArgv(.mp3)  == "ba/b")
        #expect(Self.audioFormatSelectorInArgv(.flac) == "ba/b")
        #expect(Self.audioFormatSelectorInArgv(.wav)  == "ba/b")
    }

    @Test func onlyMp3CarriesAudioQuality() {
        // MP3 is the only format re-encoded to a lossy target → it carries the selected bitrate.
        let mp3 = Self.audioArgs(.mp3, bitrate: 192)
        if let i = mp3.firstIndex(of: "--audio-quality") {
            #expect(mp3[mp3.index(after: i)] == "192K")
        } else {
            Issue.record("MP3 must carry --audio-quality with the selected bitrate")
        }
        // Opus/M4A copy the native stream; FLAC/WAV are lossless → no --audio-quality at all.
        for format in [AudioFormat.opus, .m4a, .flac, .wav] {
            #expect(!Self.audioArgs(format).contains("--audio-quality"))
        }
    }

    // MARK: SponsorBlock graceful degrade

    /// It travels with a 429, but trying the same again never helped: YouTube refuses that subtitle, not the video.
    @Test func aRefusedSubtitleGetsItsOwnErrorCase() {
        let refused = ProcessError.terminated(code: 1, stderr: "ERROR: Unable to download video subtitles for 'es': HTTP Error 429: Too Many Requests")
        #expect(YTDLPService.mapDownloadError(refused) == .subtitlesUnavailable)
    }

    @Test func sponsorBlockApiFailureGetsItsOwnErrorCase() {
        let sb = ProcessError.terminated(code: 1, stderr:
            "Preprocessing: Unable to communicate with SponsorBlock API: HTTPSConnection(host='sponsor.ajay.app'...")
        #expect(YTDLPService.mapDownloadError(sb) == .sponsorBlockUnavailable)
        // An unrelated failure must NOT be mistaken for a SponsorBlock outage.
        let other = ProcessError.terminated(code: 1, stderr: "ERROR: Video unavailable")
        #expect(YTDLPService.mapDownloadError(other) != .sponsorBlockUnavailable)
    }

    // MARK: ADR-0016 — a truncated file is never delivered as finished

    @Test func missingFragmentsAbortTheDownload() {
        let args = YTDLPService.downloadArguments(
            request: DownloadRequest(url: "u", destinationDirectory: Self.tmp), ffmpegDirectory: nil)
        #expect(args.contains("--abort-on-unavailable-fragments"))
    }

    // MARK: ADR-0021 — transient vs permanent download failures (drives the auto-retry)

    @Test func transientDownloadFailuresAreClassified() {
        // Transient → retried.
        for stderr in ["ERROR: unable to download video data: HTTP Error 403: Forbidden",
                       "ERROR: HTTP Error 429: Too Many Requests",
                       "ERROR: [download] Connection reset by peer",
                       "ERROR: The read operation timed out",
                       "ERROR: Unable to download webpage: <urlopen error [Errno 51] Network is unreachable>",
                       "ERROR: Unable to download webpage: <urlopen error [Errno 8] nodename nor servname provided>",
                       "ERROR: fragment 7 not found, unable to continue"] {
            #expect(YTDLPService.isTransientDownloadFailure(stderr), "should retry: \(stderr)")
        }
        // Permanent → never retried (would only waste attempts).
        for stderr in ["ERROR: Video unavailable", "ERROR: Private video. Sign in if you've been granted access",
                       "ERROR: This video is DRM protected", "ERROR: members-only content"] {
            #expect(!YTDLPService.isTransientDownloadFailure(stderr), "should NOT retry: \(stderr)")
        }
        // A permanent signal wins even when a transient phrase co-occurs.
        #expect(!YTDLPService.isTransientDownloadFailure("Video unavailable: HTTP Error 403: Forbidden"))
    }

    @Test func mapDownloadErrorRoutesTransientToItsOwnCase() {
        let e403 = ProcessError.terminated(code: 1, stderr: "ERROR: HTTP Error 403: Forbidden")
        guard case .transientDownloadError = YTDLPService.mapDownloadError(e403) else {
            Issue.record("403 should map to .transientDownloadError"); return
        }
        // A permanent failure stays a plain .downloadFailed (no auto-retry).
        let perm = ProcessError.terminated(code: 1, stderr: "ERROR: Private video")
        guard case .downloadFailed = YTDLPService.mapDownloadError(perm) else {
            Issue.record("a permanent failure should stay .downloadFailed"); return
        }
    }

    @Test func removingSponsorBlockStripsTheFlagAndItsValue() {
        #expect(YTDLPService.removingSponsorBlock(["--limit-rate", "1000K", "--sponsorblock-remove", "default"])
                == ["--limit-rate", "1000K"])
        #expect(YTDLPService.removingSponsorBlock(["--sponsorblock-remove", "default"]).isEmpty)
        // Nothing to strip → unchanged.
        #expect(YTDLPService.removingSponsorBlock(["--limit-rate", "1000K"]) == ["--limit-rate", "1000K"])
    }

    // MARK: ADR-0020 — album tag injected from the playlist/channel name

    private static func albumArgs(_ album: String?, embedMetadata: Bool = true) -> [String] {
        let request = DownloadRequest(url: "https://youtu.be/x", destinationDirectory: tmp,
                                      embedMetadata: embedMetadata, albumOverride: album)
        return YTDLPService.downloadArguments(request: request, ffmpegDirectory: nil)
    }

    /// The value immediately following the first `--parse-metadata`, or nil if absent.
    private static func parseMetadataValue(in args: [String]) -> String? {
        guard let i = args.firstIndex(of: "--parse-metadata"), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    @Test func albumOverrideEmitsParseMetadataValue() {
        let value = Self.parseMetadataValue(in: Self.albumArgs("DeBÍ TiRAR MáS FOToS"))
        #expect(value == "=DeBÍ TiRAR MáS FOToS=:=%(meta_album)s=")
    }

    @Test func noAlbumArgumentWithoutOverride() {
        #expect(!Self.albumArgs(nil).contains("--parse-metadata"))
        #expect(!Self.albumArgs("").contains("--parse-metadata"))   // empty title → nothing forced
    }

    @Test func noAlbumArgumentWhenMetadataEmbeddingOff() {
        // The tag is only written by --embed-metadata, so without it the parse-metadata is pointless.
        #expect(!Self.albumArgs("My List", embedMetadata: false).contains("--parse-metadata"))
    }

    /// Escaping verified against yt-dlp's MetadataParserPP: `%`→`%%` (output-template literal),
    /// `:`→`\:` (FROM:TO splitter), and `=` sentinels on BOTH sides of the title.
    @Test func albumParseMetadataEscapesAndForcesLiteral() {
        // Colon + percent: both escaped; round-trips back to the original inside yt-dlp.
        #expect(YTDLPService.albumParseMetadata("Mix: 100%") == "=Mix\\: 100%%=:=%(meta_album)s=")
        // A bare-letters title would be a FIELD reference without the sentinel — the leading `=` forces
        // a literal. Sabotage: drop the leading `=` → "Favorites" resolves to an empty field.
        #expect(YTDLPService.albumParseMetadata("Favorites") == "=Favorites=:=%(meta_album)s=")
        // A title ENDING in a backslash must not make the FROM:TO splitter look escaped (yt-dlp aborts
        // the whole-list download otherwise). The trailing `=` sentinel guards it. Sabotage: drop the
        // trailing `=` → "Mixtape\" produces "=Mixtape\:=…" and yt-dlp can't find FROM:TO.
        #expect(YTDLPService.albumParseMetadata("Mixtape\\") == "=Mixtape\\=:=%(meta_album)s=")
    }
}
