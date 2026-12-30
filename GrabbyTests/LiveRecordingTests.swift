//
//  LiveRecordingTests.swift
//  GrabbyTests
//
//  ADR-0025 guardians: a live recording is never thrown away, however its run ends. A shell script stands
//  in for yt-dlp. Reuses `FakeYTDLPService`.
//

import Foundation
import SwiftData
import Testing
@testable import Grabby

@MainActor
struct LiveRecordingTests {

    /// A fake yt-dlp and a download folder.
    @MainActor private struct Setup {
        let root = FileManager.default.temporaryDirectory.appending(path: "grabby-live-\(UUID().uuidString)")
        let jobID = UUID()
        var folder: URL { root.appending(path: "Downloads") }
        var sandbox: URL { YTDLPService.intermediateDirectory(for: jobID, in: folder) }

        init(script: String = "") throws {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = root.appending(path: "yt-dlp")
            try Data("""
            #!/bin/sh
            for a in "$@"; do case "$a" in home:*) home="${a#home:}";; esac; done
            \(script)
            """.utf8).write(to: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        }

        func service(stall: Duration = .seconds(5), registry: ChildProcessRegistry = ChildProcessRegistry()) -> YTDLPService {
            YTDLPService(locator: BinaryLocator(bundleBinDirectory: nil, overrideDirectory: root, devBinDirectory: nil),
                         recordingStall: stall, registry: registry)
        }

        /// A manager whose library outlives the test, and one job of it.
        func manager(service: (any YTDLPServicing)? = nil, paused: Bool = false) throws -> (DownloadManager, DownloadJob) {
            let container = try ModelContainer(for: DownloadJob.self,
                                               configurations: ModelConfiguration(isStoredInMemoryOnly: true))
            Self.stores.append(container)
            let manager = DownloadManager(modelContext: container.mainContext, service: service ?? FakeYTDLPService(),
                                          paused: paused)
            let request = DownloadRequest(url: "https://example.com/live", destinationDirectory: folder, downloadSubtitles: true)
            return (manager, manager.enqueue(request, title: "Live"))
        }
        private static var stores: [ModelContainer] = []

        /// Leave a job as a quit or a crash in the middle of its recording does.
        func leaveRecording(of job: DownloadJob) throws {
            let sandbox = YTDLPService.intermediateDirectory(for: job.id, in: folder)
            try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
            try Data("recorded".utf8).write(to: sandbox.appending(path: "v.mp4.part"))
            LiveRecording.mark(sandbox, file: "v.mp4")
        }

        /// Run a download, stopping it as soon as it is recording if `stops` > 0. Returns the file delivered.
        func run(_ service: YTDLPService, stops: Int = 0,
                 escalateAfter: Duration = .milliseconds(50)) async throws -> String? {
            var delivered: String?
            let request = DownloadRequest(url: "https://example.com/live", destinationDirectory: folder)
            for try await event in await service.download(request, jobID: jobID, skipSponsorBlock: false) {
                switch event {
                case .recordingStarted:
                    for _ in 0..<stops {
                        await service.cancel(jobID: jobID, escalateAfter: escalateAfter)
                        try await Task.sleep(for: .milliseconds(150))
                    }
                case .producedFile(let path): delivered = URL(fileURLWithPath: path).lastPathComponent
                case .progress, .recordingEnded: break
                }
            }
            return delivered
        }

        /// What the user sees in the folder.
        var visibleFiles: [String] {
            ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { !$0.hasPrefix(".") }.sorted()
        }
        func text(_ name: String) -> String? { try? String(contentsOf: folder.appending(path: name), encoding: .utf8) }

        func leaveInSandbox(_ files: [(name: String, age: TimeInterval)], recording: String? = "v.mp4") throws {
            try FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
            for (name, age) in files {
                let file = sandbox.appending(path: name)
                try Data(name.utf8).write(to: file)
                try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: file.path)
            }
            if let recording { LiveRecording.mark(sandbox, file: sandbox.path + "/" + recording) }   // as yt-dlp says it
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    /// Starts recording and, on the first stop, ends well after a while; a second one aborts it. Every wait of
    /// these scripts is bounded: one that waited forever would outlive a test run that is killed.
    private static func recording(finish: String) -> String {
        """
        trap 'if [ -n "$stop" ]; then exit 1; fi; stop=1' INT
        \(timer)
        printf recorded > "$home/v.mp4.part"
        echo "[GRABBYLIVE]True|$home/v.mp4"
        \(untilStopped)
        \(finish)
        """
    }
    /// The shell of macOS can miss a signal that arrives while it launches a command. So the only one that these
    /// scripts need is launched before they announce anything, and then they just wait for it or for the signal.
    private static let timer = "sleep 10 >/dev/null 2>&1 &"
    private static let untilStopped = #"[ -n "$stop" ] || wait"#

    private static let slowFinish = """
        for i in 1 2 3 4 5 6 7 8 9 10; do sleep 0.08; printf " $i" >> "$home/v.mp4.part"; done
        printf " done" >> "$home/v.mp4.part"; mv "$home/v.mp4.part" "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4"
        """

    // MARK: Stopping

    /// There is no limit while yt-dlp rewrites the recording, even if it takes longer than the stall.
    @Test func finishingIsGivenTheTimeItNeeds() async throws {
        let setup = try Setup(script: Self.recording(finish: """
            mv "$home/v.mp4.part" "$home/v.mp4"
            for i in $(seq 30); do sleep 0.08; printf . >> "$home/v.temp.mp4"; done
            printf done >> "$home/v.temp.mp4"; mv "$home/v.temp.mp4" "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4"
            """))
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service(stall: .milliseconds(1500)), stops: 1) == "v.mp4")
        #expect(setup.text("v.mp4")?.hasSuffix("done") == true)
    }

    /// ffmpeg's second pass over an MP4 doesn't change its size, and a disk may date files to the second.
    @Test func anyWriteCountsAsActivity() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        try setup.leaveInSandbox([("v.temp.mp4", 60)])
        let file = setup.sandbox.appending(path: "v.temp.mp4"), date = Date(timeIntervalSince1970: 1_700_000_000)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let before = LiveRecording.activity(in: setup.sandbox)
        #expect(LiveRecording.activity(in: setup.sandbox) == before)

        try FileManager.default.setAttributes([.modificationDate: date + 1], ofItemAtPath: file.path)
        #expect(LiveRecording.activity(in: setup.sandbox) != before)

        try Data("something longer".utf8).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        #expect(LiveRecording.activity(in: setup.sandbox) != before)
    }

    @Test func stoppingTwiceDoesNotAbortTheFinishing() async throws {
        let setup = try Setup(script: Self.recording(finish: Self.slowFinish))
        defer { setup.cleanUp() }
        _ = try await setup.run(setup.service(stall: .seconds(60)), stops: 2)
        #expect(setup.text("v.mp4")?.hasSuffix("done") == true)
    }

    /// Patience ends when nothing is written any more, or a hung yt-dlp would hold its slot forever (M3),
    /// whether the recording was stopped or the stream had ended by itself.
    @Test(arguments: [false, true])
    func aHungFinishIsKilledAndTheRecordingSaved(streamHadEnded: Bool) async throws {
        let hang = """
            trap '' TERM
            for i in $(seq 10); do sleep 0.05; printf . >> "$home/v.temp.mp4"; done
            for i in $(seq 80); do sleep 0.05; done; printf late > "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4"
            """
        let setup = try Setup(script: streamHadEnded
            ? "printf recorded > \"$home/v.mp4\"; echo \"[GRABBYLIVE]True|$home/v.mp4\"\n\(hang)"
            : Self.recording(finish: "mv \"$home/v.mp4.part\" \"$home/v.mp4\"\n\(hang)"))
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service(stall: .milliseconds(200)), stops: 1) == "v.mp4")
        #expect(setup.text("v.mp4") == "recorded")
    }

    /// Once the stream has ended by itself, a stop would only abort the processing.
    @Test func stoppingAfterTheStreamEndedDoesNotAbortTheProcessing() async throws {
        let setup = try Setup(script: """
            trap 'exit 1' INT
            printf recorded > "$home/v.mp4"
            echo "[GRABBYLIVE]True|$home/v.mp4"
            for i in 1 2 3 4 5 6 7 8; do sleep 0.08; printf " $i" >> "$home/v.temp.mp4"; done
            printf "recorded done" > "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4"
            """)
        defer { setup.cleanUp() }
        _ = try await setup.run(setup.service(), stops: 1)
        #expect(setup.text("v.mp4") == "recorded done")
    }

    /// A page can hold several streams, and yt-dlp takes the stop as the end of just one.
    @Test func stoppingEndsAPageWithSeveralStreams() async throws {
        let setup = try Setup(script: Self.recording(finish: """
            \(Self.slowFinish)
            printf other > "$home/w.mp4.part"; echo "[GRABBYLIVE]True|$home/w.mp4"
            for i in $(seq 80); do sleep 0.05; printf . >> "$home/w.mp4.part"; done
            mv "$home/w.mp4.part" "$home/w.mp4"; echo "[GRABBYFILE]$home/w.mp4"
            """))
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service(stall: .seconds(60)), stops: 1) == "v.mp4")
        #expect(setup.visibleFiles == ["v.mp4"])
    }

    /// A stop that comes before the recording, and that yt-dlp missed, must not leave it recording for good.
    @Test func aStopBeforeTheRecordingPreventsIt() async throws {
        let setup = try Setup(script: """
            trap 'stop=1' INT
            \(Self.timer)
            echo "[GRABBY]|finished|1|1|NA|NA|NA"
            \(Self.untilStopped)
            printf recorded > "$home/v.mp4.part"; echo "[GRABBYLIVE]True|$home/v.mp4"; for i in $(seq 80); do sleep 0.05; done
            """)
        defer { setup.cleanUp() }
        let service = setup.service()
        let request = DownloadRequest(url: "https://example.com/live", destinationDirectory: setup.folder)
        await #expect(throws: CancellationError.self) {
            for try await event in await service.download(request, jobID: setup.jobID, skipSponsorBlock: false) {
                if case .progress = event { await service.cancel(jobID: setup.jobID, escalateAfter: .milliseconds(300)) }
            }
        }
        #expect(setup.visibleFiles.isEmpty)
    }

    /// yt-dlp missed the stop while recording: writing more of it is not finishing it.
    @Test func aMissedStopStillEndsTheRecording() async throws {
        let setup = try Setup(script: """
            trap '' INT
            printf recorded > "$home/v.mp4.part"; echo "[GRABBYLIVE]True|$home/v.mp4"
            for i in $(seq 80); do sleep 0.05; printf . >> "$home/v.mp4.part"; done
            printf late >> "$home/v.mp4.part"
            """)
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service(stall: .milliseconds(400)), stops: 1) == "v.mp4")
        #expect(setup.text("v.mp4")?.hasSuffix("late") == false)
    }

    /// Without a recording there is nothing to spare the signal for.
    @Test func aStopWithNothingRecordedIsSignalled() async throws {
        let setup = try Setup(script: """
            trap ': > "$home/../../interrupted"; exit 1' INT
            \(Self.timer)
            echo "[GRABBYLIVE]True|$home/v.mp4"; wait
            """)
        defer { setup.cleanUp() }
        await #expect(throws: YTDLPError.self) {
            try await setup.run(setup.service(), stops: 1, escalateAfter: .seconds(60))
        }
        #expect(setup.visibleFiles == ["interrupted"])
    }

    /// Nor to be patient for, if yt-dlp misses it.
    @Test func aStopWithNothingRecordedDoesNotWait() async throws {
        let setup = try Setup(script: """
            trap '' INT; echo "[GRABBYLIVE]True|$home/v.mp4"
            for i in $(seq 80); do sleep 0.05; done; printf late > "$home/v.mp4.part"
            """)
        defer { setup.cleanUp() }
        await #expect(throws: CancellationError.self) { try await setup.run(setup.service(stall: .seconds(60)), stops: 1) }
        #expect(setup.visibleFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: setup.sandbox.path))
    }

    /// Only a recording is spared the signal while it is processed.
    @Test func anOrdinaryDownloadIsInterruptedEvenWhileProcessing() async throws {
        let setup = try Setup(script: """
            trap 'printf x > "$home/../../interrupted"; exit 1' INT
            \(Self.timer)
            printf x > "$home/v.mp4"; echo "[GRABBY]|finished|1|1|NA|NA|NA"; wait
            """)
        defer { setup.cleanUp() }
        let service = setup.service()
        let request = DownloadRequest(url: "https://example.com/v", destinationDirectory: setup.folder)
        _ = try? await {
            for try await event in await service.download(request, jobID: setup.jobID, skipSponsorBlock: false) {
                if case .progress = event { await service.cancel(jobID: setup.jobID, escalateAfter: .seconds(60)) }
            }
        }()
        #expect(setup.visibleFiles == ["interrupted"])
    }

    /// The page's next video failing doesn't make the saved recording a failure, whether stopped or not, and
    /// whether yt-dlp delivered it or gave up on it and went on.
    @Test(arguments: [0, 1], ["[GRABBYFILE]$home/v.mp4", "[GRABBYLIVE]False|$home/w.mp4"])
    func aRecordingIsTheResultEvenIfThePageFailsLater(stops: Int, next: String) async throws {
        let setup = try Setup(script: (stops == 0 ? "stop=1\n" : "") + Self.recording(finish: """
            mv "$home/v.mp4.part" "$home/v.mp4"; echo "\(next)"; echo 'ERROR: next one' >&2; exit 1
            """))
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service(), stops: stops) == "v.mp4")
    }

    // MARK: Ending badly

    /// yt-dlp goes on with the page after failing to process a recording, and never mentions it again.
    @Test func aRecordingThatFailedIsSavedBeforeTheNextOne() async throws {
        let setup = try Setup(script: """
            echo "[GRABBYLIVE]True|$home/v.mp4"; printf first > "$home/v.mp4"; sleep 0.1
            echo "[GRABBYLIVE]True|$home/w.mp4"; sleep 0.2; printf second > "$home/w.mp4"; echo "[GRABBYFILE]$home/w.mp4"
            exit 1
            """)
        defer { setup.cleanUp() }
        _ = try await setup.run(setup.service())
        #expect(setup.visibleFiles == ["v.mp4", "w.mp4"])
    }

    @Test func aRecordingAfterAnotherVideoOfThePageIsSavedToo() async throws {
        let setup = try Setup(script: """
            printf clip > "$home/clip.mp4"; echo "[GRABBYFILE]$home/clip.mp4"; sleep 0.1
            printf recorded > "$home/v.mp4.part"; echo "[GRABBYLIVE]True|$home/v.mp4"; sleep 0.1; exit 1
            """)
        defer { setup.cleanUp() }
        _ = try await setup.run(setup.service())
        #expect(setup.visibleFiles == ["clip.mp4", "v.mp4"])
    }

    /// A crash of yt-dlp, a failed step after recording, or Grabby quitting all look like this.
    @Test func aRunThatFailsStillDeliversTheRecording() async throws {
        let packets = #"for i in 1 2 3; do printf G; head -c 187 /dev/zero; done > "$home/v.mp4.part""#
        let setup = try Setup(script: "\(packets); echo \"[GRABBYLIVE]True|$home/v.mp4\"; echo 'ERROR: boom' >&2; exit 1")
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service()) == "v.ts")          // named after what it really is
        #expect(setup.visibleFiles == ["v.ts"])
        #expect(!FileManager.default.fileExists(atPath: setup.sandbox.path))
    }

    /// Once delivered, what is left of the recording in the sandbox isn't another one.
    @Test func aDeliveredRecordingIsNotSavedTwice() async throws {
        let setup = try Setup(script: """
            printf x > "$home/v.f1.mp4"; printf recorded > "$home/v.mp4"
            echo "[GRABBYLIVE]True|$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4"
            """)
        defer { setup.cleanUp() }
        #expect(try await setup.run(setup.service()) == "v.mp4")
        #expect(setup.visibleFiles == ["v.mp4"])
    }

    /// Any other download can be repeated, so its partial file is still thrown away (ADR-0016). Most sites
    /// don't say whether it is live, and yt-dlp prints NA. An empty file isn't a recording either.
    @Test(arguments: [("x", "False"), ("x", "NA"), ("", "True")])
    func aFailureWithNothingRecordedLeavesNothing(content: String, isLive: String) async throws {
        let setup = try Setup(script: "printf '\(content)' > \"$home/v.mp4.part\"; echo \"[GRABBYLIVE]\(isLive)|$home/v.mp4\"; exit 1")
        defer { setup.cleanUp() }
        await #expect(throws: YTDLPError.self) { try await setup.run(setup.service()) }
        #expect(setup.visibleFiles.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: setup.sandbox.path))
    }

    /// A live stream that recorded nothing doesn't turn the page's next video into a recording, not even if both
    /// have the same file name: half of it would be delivered as if it were whole.
    @Test func theNextVideoOfThePageIsNotARecording() async throws {
        let setup = try Setup(script: """
            wait_until() { n=0; until "$@" || [ $n -ge 80 ]; do sleep 0.05; n=$((n+1)); done; }
            echo "[GRABBYLIVE]True|$home/v.mp4"; wait_until [ -e "$home/.live" ]
            echo "[GRABBYLIVE]False|$home/v.mp4"; wait_until [ ! -e "$home/.live" ]
            printf x > "$home/v.mp4.part"; exit 1
            """)
        defer { setup.cleanUp() }
        await #expect(throws: YTDLPError.self) { try await setup.run(setup.service()) }
        #expect(setup.visibleFiles.isEmpty)
    }

    /// Nor does a video that failed before the stream: it isn't delivered, with the recording or instead of it.
    @Test(arguments: [true, false])
    func aVideoThatFailedBeforeTheStreamIsNotTheRecording(recorded: Bool) async throws {
        let setup = try Setup(script: """
            echo "[GRABBYLIVE]False|$home/clip.mp4"; printf half > "$home/clip.mp4.part"; sleep 0.1
            echo "[GRABBYLIVE]True|$home/v.mp4"; \(recorded ? "printf recorded > \"$home/v.mp4\"" : ":"); exit 1
            """)
        defer { setup.cleanUp() }
        if recorded {
            #expect(try await setup.run(setup.service()) == "v.mp4")
        } else {
            await #expect(throws: YTDLPError.self) { try await setup.run(setup.service()) }
        }
        #expect(setup.visibleFiles == (recorded ? ["v.mp4"] : []))
    }

    /// The folder can't be written to any more: the only copy stays in the sandbox until it can, also if the
    /// page goes on with another video.
    @Test(arguments: ["exit 1", "sleep 0.1; echo \"[GRABBYLIVE]False|$home/w.mp4\"; exit 1"])
    func aRecordingThatCannotBeMovedIsKept(ending: String) async throws {
        let setup = try Setup(script: """
            printf recorded > "$home/v.mp4.part"; chmod 555 "$home/../.."; echo "[GRABBYLIVE]True|$home/v.mp4"; \(ending)
            """)
        func allowWriting() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: setup.folder.path)
        }
        defer { allowWriting(); setup.cleanUp() }
        let kept = setup.sandbox.appending(path: "v.mp4")
        #expect(try await setup.run(setup.service()) == "v.mp4")
        #expect(FileManager.default.fileExists(atPath: kept.path))
        #expect(LiveRecording.clear(setup.sandbox, savingTo: setup.folder)?.path == kept.path)
        #expect(FileManager.default.fileExists(atPath: kept.path))

        allowWriting()
        LiveRecording.clear(setup.sandbox, savingTo: setup.folder)
        #expect(setup.text("v.mp4") == "recorded")
    }

    /// With a recording stuck there, a stop still ends the page's next video: at once, or by force if yt-dlp
    /// misses it. What that video writes is not the recording being finished.
    @Test(arguments: [false, true])
    func aStopEndsThePageAfterAStuckRecording(missed: Bool) async throws {
        let setup = try Setup(script: """
            trap '\(missed ? "" : #": > "$home/interrupted"; exit 1"#)' INT
            \(Self.timer)
            printf recorded > "$home/v.mp4"; chmod 555 "$home/../.."; echo "[GRABBYLIVE]True|$home/v.mp4"
            echo "[GRABBYFILE]$home/v.mp4"; echo "[GRABBYLIVE]False|$home/w.mp4"
            \(missed ? #"for i in $(seq 80); do sleep 0.05; printf . >> "$home/w.mp4.part"; done"# : "wait"); : > "$home/late"
            """)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: setup.folder.path)
            setup.cleanUp()
        }
        let service = setup.service(stall: .seconds(60))
        let request = DownloadRequest(url: "https://example.com/live", destinationDirectory: setup.folder)
        for try await event in await service.download(request, jobID: setup.jobID, skipSponsorBlock: false) {
            if case .recordingEnded = event {
                await service.cancel(jobID: setup.jobID, escalateAfter: missed ? .milliseconds(50) : .seconds(60))
            }
        }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: setup.sandbox.appending(path: name).path) }
        #expect(exists("v.mp4") && exists("interrupted") == !missed && !exists("late"))
    }

    /// The folder can be written to again while the page goes on: the stuck recording is saved too.
    @Test func aStuckRecordingIsSavedAsSoonAsItCanBe() async throws {
        let setup = try Setup(script: """
            printf recorded > "$home/v.mp4"; chmod 555 "$home/../.."; echo "[GRABBYLIVE]True|$home/v.mp4"
            echo "[GRABBYFILE]$home/v.mp4"; echo "[GRABBYLIVE]False|$home/w.mp4"
            n=0; until [ -w "$home/../.." ] || [ $n -ge 80 ]; do sleep 0.05; n=$((n+1)); done
            printf other > "$home/w.mp4"; echo "[GRABBYFILE]$home/w.mp4"
            """)
        func allowWriting() {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: setup.folder.path)
        }
        defer { allowWriting(); setup.cleanUp() }
        let request = DownloadRequest(url: "https://example.com/live", destinationDirectory: setup.folder)
        var delivered: [String] = []
        for try await event in await setup.service().download(request, jobID: setup.jobID, skipSponsorBlock: false) {
            if event == .recordingEnded { allowWriting() }                // it has already tried to move it, twice
            if case .producedFile(let path) = event { delivered.append(path) }
        }
        #expect(delivered.first?.contains(YTDLPService.intermediateDirName) == true)
        #expect(delivered.last == setup.folder.appending(path: "v.mp4").path)
        #expect(setup.visibleFiles == ["v.mp4", "w.mp4"])
    }

    /// Grabby quit or crashed while recording: the next run of that job must not wipe what it left.
    @Test func aRecordingLeftBehindIsSavedBeforeStartingAgain() async throws {
        let setup = try Setup(script: #"printf new > "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4""#)
        defer { setup.cleanUp() }
        try setup.leaveInSandbox([("old.mp4.part", 60)], recording: "old.mp4")
        #expect(try await setup.run(setup.service()) == "v.mp4")
        #expect(setup.visibleFiles == ["old.mp4", "v.mp4"])
    }

    @Test func removingAnInterruptedJobSavesItsRecording() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job) = try setup.manager(paused: true)
        try setup.leaveRecording(of: job)
        manager.remove(job.id)
        #expect(setup.visibleFiles == ["v.mp4"])
    }

    // MARK: Quitting

    /// The service leaves the file where it is: only the manager can also complete the job.
    @Test func whenQuittingTheServiceLeavesTheRecordingToTheManager() async throws {
        let setup = try Setup(script: Self.recording(finish: ""))
        defer { setup.cleanUp() }
        let registry = ChildProcessRegistry()
        let service = setup.service(registry: registry)
        let request = DownloadRequest(url: "https://example.com/live", destinationDirectory: setup.folder)
        _ = try? await {
            for try await event in await service.download(request, jobID: setup.jobID, skipSponsorBlock: false)
            where event == .recordingStarted { registry.terminateAll() }
        }()
        #expect(setup.visibleFiles.isEmpty)
        #expect(LiveRecording.isMarked(setup.sandbox))
        #expect(LiveRecording.clear(setup.sandbox, savingTo: setup.folder)?.lastPathComponent == "v.mp4")
    }

    /// yt-dlp dying as Grabby quits looks like an error the other player client could fix (ADR-0022), but a
    /// second run would take the recording away before the manager completes the job.
    @Test func quittingDoesNotTryTheOtherPlayerClient() async throws {
        let setup = try Setup(script: """
            if [ -z "$home" ]; then echo "ERROR: Sign in to confirm you're not a bot" >&2; exit 1; fi
            \(Self.recording(finish: ""))
            """)
        defer { setup.cleanUp() }
        let registry = ChildProcessRegistry()
        let service = setup.service(registry: registry)
        let url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        await #expect(throws: YTDLPError.botCheck) { try await service.fetchMetadata(url: url) }
        _ = try? await {
            for try await event in await service.download(DownloadRequest(url: url, destinationDirectory: setup.folder),
                                                          jobID: setup.jobID, skipSponsorBlock: false)
            where event == .recordingStarted { registry.terminateAll() }
        }()
        #expect(setup.visibleFiles.isEmpty)
        #expect(LiveRecording.isMarked(setup.sandbox))
    }

    /// Not even if the page had a live stream before that recorded nothing.
    @Test(arguments: ["", "echo \"[GRABBYLIVE]True|$home/v.mp4\""])
    func quittingLeavesNothingOfAnOrdinaryDownload(before: String) async throws {
        let setup = try Setup(script: """
            \(before)
            \(Self.timer)
            echo "[GRABBYLIVE]False|$home/w.mp4"; printf x > "$home/w.mp4.part"; echo "[GRABBY]|downloading|1|2|NA|NA|NA"
            \(Self.untilStopped)
            """)
        defer { setup.cleanUp() }
        let registry = ChildProcessRegistry()
        let request = DownloadRequest(url: "https://example.com/v", destinationDirectory: setup.folder)
        await #expect(throws: YTDLPError.self) {
            for try await event in await setup.service(registry: registry)
                .download(request, jobID: setup.jobID, skipSponsorBlock: false) {
                if case .progress = event { registry.terminateAll() }
            }
        }
        #expect(!FileManager.default.fileExists(atPath: setup.sandbox.path))
    }

    @Test func quittingCompletesTheJobWithItsRecording() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, _) = try await recordingJob(setup)
        try setup.leaveRecording(of: job)
        manager.saveRecordingsBeforeQuitting()
        #expect(job.state == .completed)
        #expect(job.outputPath == setup.folder.appending(path: "v.mp4").path)
        #expect(job.fileSizeBytes == 8 && job.completedAt != nil)
        #expect(setup.visibleFiles == ["v.mp4"])
        // What the next launch will read.
        let container = try #require(job.modelContext?.container)
        #expect(try ModelContext(container).fetch(FetchDescriptor<DownloadJob>()).map(\.state) == [.completed])
    }

    /// Its file was still being finished. Back in the list, it would even be recorded again if it had none.
    @Test(arguments: [false, true])
    func quittingDoesNotBringBackARemovedRecording(recorded: Bool) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, _) = try await recordingJob(setup)
        let container = try #require(job.modelContext?.container)
        if recorded { try setup.leaveRecording(of: job) }
        manager.remove(job.id)
        manager.saveRecordingsBeforeQuitting()
        #expect(setup.visibleFiles == (recorded ? ["v.mp4"] : []))
        #expect(try ModelContext(container).fetch(FetchDescriptor<DownloadJob>()).isEmpty)
    }

    /// While its file is being finished, a stopped recording is saved like any other. Stopped before anything was
    /// recorded, there is nothing to save, but it must not record by itself later. A pause, instead, leaves it for
    /// when the queue goes on.
    @Test(arguments: [(true, false, DownloadState.completed), (false, false, .cancelled), (false, true, .downloading)])
    func quittingAfterAStopDoesNotRecordAgain(recorded: Bool, byPausing: Bool, stored: DownloadState) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, _) = try await recordingJob(setup)
        if recorded { try setup.leaveRecording(of: job) }
        if byPausing { manager.setPaused(true) } else { manager.cancel(job.id) }
        manager.saveRecordingsBeforeQuitting()
        let container = try #require(job.modelContext?.container)
        #expect(try ModelContext(container).fetch(FetchDescriptor<DownloadJob>()).map(\.state) == [stored])
        #expect((job.completedAt != nil) == stored.isTerminal)            // it orders the history
    }

    /// After a crash. Recording again, unattended, a stream the user may have stopped would be worse.
    @Test func reopeningCompletesAnInterruptedRecordingInsteadOfStartingAgain() throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job) = try setup.manager(paused: true)
        job.state = .downloading
        try setup.leaveRecording(of: job)
        manager.resumeInterruptedJobs()
        #expect(job.state == .completed)
        #expect(job.outputPath == setup.folder.appending(path: "v.mp4").path)
    }

    // MARK: Which file is the recording

    @Test func onlyTheRecordingIsSaved() throws {
        // Still recording: the partial file, next to the cover art.
        let during = try Setup()
        defer { during.cleanUp() }
        try during.leaveInSandbox([("v.jpg", 90), ("v.mp4.part", 60)])
        #expect(LiveRecording.rescue(from: during.sandbox, to: during.folder)?.lastPathComponent == "v.mp4")
        #expect(during.visibleFiles == ["v.mp4"])

        // Killed while converting it: the source, not the half-written results, even if something was still
        // added to the source. The cover may still have the format of the site, and be older than the recording.
        let after = try Setup()
        defer { after.cleanUp() }
        try after.leaveInSandbox([("v.avif", 90), ("v.mp3", 5), ("v.temp.mp4", 5), ("v.mp4", 60)])
        LiveRecording.clear(after.sandbox, savingTo: after.folder)
        #expect(after.visibleFiles == ["v.mp4"])
        #expect(after.text("v.mp4") == "v.mp4")
        #expect(!FileManager.default.fileExists(atPath: after.sandbox.path))

        // A disk that dates files to the second: the last write tells the source from the result and, if that
        // ties too, the size. Both ways round, because on a tie the order of the folder would decide.
        for (source, result, lastWrite) in [("v.m4a", "v.mp4", 30.0), ("v.mp4", "v.m4a", 30),
                                            ("v.f1.m4a", "v.mp4", 1), ("v.f1.mp4", "v.m4a", 1)] {
            let coarse = try Setup()
            defer { coarse.cleanUp() }
            try coarse.leaveInSandbox([(source, 60), (result, 60)])
            for (name, age) in [(source, lastWrite), (result, 1.0)] {
                try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_100 - age),
                                                       .creationDate: Date(timeIntervalSince1970: 1_700_000_000)],
                                                      ofItemAtPath: coarse.sandbox.appending(path: name).path)
            }
            #expect(LiveRecording.rescue(from: coarse.sandbox, to: coarse.folder)?.lastPathComponent == source)
        }

        // Radio streams and the like: any format yt-dlp knows.
        let radio = try Setup()
        defer { radio.cleanUp() }
        try radio.leaveInSandbox([("v.wma.part", 60)])
        #expect(LiveRecording.rescue(from: radio.sandbox, to: radio.folder)?.lastPathComponent == "v.wma")

        // yt-dlp's own suffix only counts where yt-dlp puts it.
        for name in ["My.temp.show.mp4.part", "My.temp.show.mp4"] {
            let titled = try Setup()
            defer { titled.cleanUp() }
            try titled.leaveInSandbox([(name, 60)], recording: "My.temp.show.mp4")
            #expect(LiveRecording.rescue(from: titled.sandbox, to: titled.folder)?.lastPathComponent == "My.temp.show.mp4")
        }

        // An invisible character that titles pasted from other programs can begin with, and that reading a text
        // file as such drops.
        let pasted = try Setup()
        defer { pasted.cleanUp() }
        try pasted.leaveInSandbox([("\u{FEFF}v.mp4.part", 60)], recording: "\u{FEFF}v.mp4")
        LiveRecording.clear(pasted.sandbox, savingTo: pasted.folder)
        #expect(pasted.visibleFiles.count == 1)

        // Half a subtitle isn't a recording in progress.
        let subtitled = try Setup()
        defer { subtitled.cleanUp() }
        try subtitled.leaveInSandbox([("v.en.vtt.part", 90), ("v.mp4", 60)])
        #expect(LiveRecording.hasEnded(in: subtitled.sandbox))
        LiveRecording.clear(subtitled.sandbox, savingTo: subtitled.folder)
        #expect(subtitled.visibleFiles == ["v.mp4"])

        // Another video of the page that failed before the stream began: half way, with one of its two tracks, or
        // with a name that begins like the recording's.
        for leftover in ["clip.mp4.part", "clip.f137.mp4", "v 2.mp4"] {
            let mixed = try Setup()
            defer { mixed.cleanUp() }
            try mixed.leaveInSandbox([(leftover, 90), ("v.mp4", 60)])
            #expect(LiveRecording.hasEnded(in: mixed.sandbox))
            LiveRecording.clear(mixed.sandbox, savingTo: mixed.folder)
            #expect(mixed.visibleFiles == ["v.mp4"])
        }

        // Video and audio recorded apart: neither is thrown away.
        let apart = try Setup()
        defer { apart.cleanUp() }
        try apart.leaveInSandbox([("v.f1.mp4.part", 60), ("v.f2.m4a.part", 30)])
        LiveRecording.clear(apart.sandbox, savingTo: apart.folder)
        #expect(apart.visibleFiles == ["v.f1.mp4", "v.f2.m4a"])

        let ordinary = try Setup()
        defer { ordinary.cleanUp() }
        try ordinary.leaveInSandbox([("v.mp4.part", 60)], recording: nil)
        LiveRecording.clear(ordinary.sandbox, savingTo: ordinary.folder)
        #expect(ordinary.visibleFiles.isEmpty)
    }

    /// MPEG-TS under another name doesn't open, and neither does anything else called `.ts`.
    @Test func aRescuedRecordingIsNamedAfterWhatItIs() throws {
        let packets = Data((0..<3).flatMap { _ in [0x47] + [UInt8](repeating: 0, count: 187) })
        let other = Data([0x47] + [UInt8](repeating: 0xFF, count: 563))
        for (name, content, expected) in [("v.mp4.part", packets, "v.ts"), ("v.mp4", packets, "v.ts"), ("v.mp3.part", other, "v.mp3")] {
            let setup = try Setup()
            defer { setup.cleanUp() }
            try setup.leaveInSandbox([(name, 60)])
            try content.write(to: setup.sandbox.appending(path: name))
            #expect(LiveRecording.rescue(from: setup.sandbox, to: setup.folder)?.lastPathComponent == expected)
        }
    }

    // MARK: Asking yt-dlp and telling the user

    @Test func everyDownloadAsksWhetherItIsLive() {
        let args = YTDLPService.downloadArguments(
            request: DownloadRequest(url: "u", destinationDirectory: URL(fileURLWithPath: "/tmp")), ffmpegDirectory: nil)
        #expect(args.contains("before_dl:[GRABBYLIVE]%(is_live)s|%(filename)s"))
    }

    /// A job that is recording and whose finishing takes until the test says so.
    private func recordingJob(_ setup: Setup) async throws -> (DownloadManager, DownloadJob, FakeYTDLPService) {
        let fake = FakeYTDLPService()
        fake.cancelEndsTheStream = false
        let (manager, job) = try setup.manager(service: fake)
        await waitUntil { fake.isInFlight(job.id) }
        fake.emitProgress(jobID: job.id, status: "finished")              // subtitles, before the recording
        await waitUntil { manager.isPostProcessing(job.id) }
        #expect(manager.isPostProcessing(job.id) && !manager.isFinishingRecording(job.id))
        fake.emit(.recordingStarted, jobID: job.id)
        await waitUntil { manager.recordingSince[job.id] != nil }
        #expect(manager.recordingSince[job.id] != nil)
        return (manager, job, fake)
    }

    /// The bar can't say how much is left of a live stream: it would stay at 0% for hours.
    @Test func thereIsNoBarWhileOnlyRecording() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        #expect(manager.overallFraction == nil)
        manager.setConcurrencyLimit(2)                                    // a download next to it does have an end
        let next = manager.enqueue(DownloadRequest(url: "https://example.com/next", destinationDirectory: setup.folder), title: "Next")
        await waitUntil { fake.isInFlight(next.id) }
        #expect(manager.isActive(next.id) && manager.overallFraction != nil)
        fake.complete(jobID: next.id)
        await waitUntil { !manager.isActive(next.id) }
        #expect(manager.overallFraction == nil)
        fake.emit(.recordingEnded, jobID: job.id)                         // the page goes on with a video
        await waitUntil { manager.recordingSince.isEmpty }
        #expect(manager.overallFraction != nil)
    }

    @Test func aStreamThatEndsByItselfIsBeingFinishedToo() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        #expect(!manager.isFinishingRecording(job.id))
        fake.emitProgress(jobID: job.id, status: "finished")
        await waitUntil { manager.isPostProcessing(job.id) }
        #expect(manager.isFinishingRecording(job.id))
    }

    /// The page goes on with a video that isn't live: stopping it now would keep nothing of it. After a stop,
    /// instead, the row goes on saying that it is finishing until everything ends.
    @Test(arguments: [0, 1])
    func aVideoAfterTheRecordingIsNotShownAsOne(stops: Int) async throws {
        let setup = try Setup(script: (stops == 0 ? "stop=1\n" : "") + Self.recording(finish: """
            mv "$home/v.mp4.part" "$home/v.mp4"; echo "[GRABBYFILE]$home/v.mp4"; echo "[GRABBYLIVE]False|$home/w.mp4"
            """))
        defer { setup.cleanUp() }
        let service = setup.service(), request = DownloadRequest(url: "https://example.com/live", destinationDirectory: setup.folder)
        var events: [DownloadEvent] = []
        for try await event in await service.download(request, jobID: setup.jobID, skipSponsorBlock: false) {
            events.append(event)
            if event == .recordingStarted, stops > 0 { await service.cancel(jobID: setup.jobID) }
        }
        #expect(events.first == .recordingStarted && events.contains(.recordingEnded) == (stops == 0))

        let (manager, job, fake) = try await recordingJob(setup)
        fake.emit(.recordingEnded, jobID: job.id)
        fake.emitProgress(jobID: job.id, status: "finished")
        await waitUntil { manager.isPostProcessing(job.id) }
        #expect(manager.isPostProcessing(job.id) && manager.recordingSince.isEmpty)
    }

    /// Nothing was recorded and Grabby tries again: until it records, the row can't say that it does.
    @Test(arguments: [YTDLPError.transientDownloadError("403"), .sponsorBlockUnavailable, .subtitlesUnavailable])
    func anAutomaticRetryIsNotRecordingYet(error: YTDLPError) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        fake.failStream(jobID: job.id, error: error)
        await waitUntil { manager.recordingSince.isEmpty }
        #expect(manager.recordingSince.isEmpty && job.state == .downloading)
    }

    /// Nor when it is the service that tries again, with the other player client (ADR-0022).
    @Test func theOtherPlayerClientIsNotRecordingYet() async throws {
        let setup = try Setup(script: """
            if [ -z "$home" ]; then echo "ERROR: Sign in to confirm you're not a bot" >&2; exit 1; fi
            case "$*" in *web_embedded*) echo "[GRABBYLIVE]True|$home/v.mp4";; esac; exit 1
            """)
        defer { setup.cleanUp() }
        let service = setup.service(), url = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        await #expect(throws: YTDLPError.botCheck) { try await service.fetchMetadata(url: url) }
        var events: [DownloadEvent] = []
        await #expect(throws: YTDLPError.self) {
            for try await event in await service.download(DownloadRequest(url: url, destinationDirectory: setup.folder),
                                                          jobID: setup.jobID, skipSponsorBlock: false) { events.append(event) }
        }
        #expect(events == [.recordingStarted, .recordingEnded])
    }

    @Test func cancellingAnOrdinaryDownloadIsNotFinishingARecording() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let fake = FakeYTDLPService()
        fake.cancelEndsTheStream = false
        let (manager, job) = try setup.manager(service: fake)
        await waitUntil { fake.isInFlight(job.id) }
        manager.cancel(job.id)
        #expect(!manager.isFinishingRecording(job.id))
    }

    /// The row is the only thing that leads to the file if Grabby crashes meanwhile.
    @Test(arguments: [false, true])
    func removingARecordingWaitsUntilItIsSaved(inBatch: Bool) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        let id = job.id
        manager.enqueue(DownloadRequest(url: "https://example.com/next", destinationDirectory: setup.folder), title: "Next")
        if inBatch { manager.remove([id]) } else { manager.remove(id) }
        #expect(manager.job(for: id) != nil && manager.isFinishingRecording(id))
        fake.completeWithPath(jobID: id, path: setup.folder.appending(path: "v.mp4").path)
        await waitUntil { manager.job(for: id) == nil }
        #expect(manager.job(for: id) == nil)
        #expect(manager.batchProgress?.done == 0 && manager.batchProgress?.total == 1)   // only the next one
    }

    /// Nothing was recorded, so a pause would put it back in the queue, and record it later.
    @Test func aRemovedRecordingDoesNotComeBackWithAPause() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        let id = job.id
        manager.remove(id)
        manager.setPaused(true)
        fake.failStream(jobID: id, error: CancellationError())
        await waitUntil { manager.job(for: id) == nil }
        #expect(manager.job(for: id) == nil)
    }

    @Test func pausingWithNothingRecordedKeepsTheJobInTheQueue() async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        manager.setPaused(true)
        fake.failStream(jobID: job.id, error: CancellationError())
        await waitUntil { job.state == .queued }
        #expect(job.state == .queued && manager.recordingSince.isEmpty)
    }

    /// Pausing the queue ends and saves a recording too, instead of leaving it to be recorded again.
    @Test(arguments: [false, true])
    func theRowKnowsWhenItRecordsAndWhenItIsFinishing(byPausing: Bool) async throws {
        let setup = try Setup()
        defer { setup.cleanUp() }
        let (manager, job, fake) = try await recordingJob(setup)
        #expect(!manager.isPostProcessing(job.id) && !manager.isFinishingRecording(job.id))
        #expect(manager.progress(for: job.id) == nil)                     // the row would show it instead
        fake.emitProgress(jobID: job.id, status: "finished")              // a radio stream does report some
        await waitUntil { manager.isPostProcessing(job.id) }
        fake.emitProgress(jobID: job.id, status: "downloading")
        await waitUntil { !manager.isPostProcessing(job.id) }
        #expect(manager.progress(for: job.id) == nil)

        if byPausing { manager.setPaused(true) } else { manager.cancel(job.id) }
        #expect(manager.isFinishingRecording(job.id))
        fake.completeWithPath(jobID: job.id, path: "/tmp/grabby/v.mp4")
        await waitUntil { job.state.isTerminal }
        #expect(job.state == .completed)                                  // neither cancelled nor queued
        #expect(manager.recordingSince.isEmpty && !manager.isFinishingRecording(job.id))
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool) async {
        for _ in 0..<2000 {
            if predicate() { return }
            await Task.yield()
        }
    }
}
