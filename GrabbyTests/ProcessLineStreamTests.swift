//
//  ProcessLineStreamTests.swift
//  GrabbyTests
//
//  R1 guardians: the Process → line-stream teardown. The descriptors are read ONLY from the
//  readability handlers (EOF = an empty read); the termination handler just records the exit status.
//  The stream finishes only once stdout AND stderr have hit EOF AND the process exited, so:
//    - the final, newline-less line is never dropped,
//    - the full output survives teardown in order,
//    - stderr is fully captured before a non-zero exit becomes a `.terminated` error.
//
//  Sabotage (revert R1): finishing from the termination handler / reading the fd there again races
//  the in-flight handler — the trailing line is lost and stderr can come back empty. These fail.
//
//  `/bin/sh` here only GENERATES controlled output; no user input is shelled, so I1 is untouched.
//

import Foundation
import Testing
@testable import Grabby

struct ProcessLineStreamTests {

    private static let shell = URL(fileURLWithPath: "/bin/sh")
    private static let env = ["PATH": "/usr/bin:/bin"]

    private func stream(_ script: String) -> ProcessLineStream {
        ProcessLineStream(executableURL: Self.shell, arguments: ["-c", script], environment: Self.env)
    }

    private func collect(_ s: ProcessLineStream) async throws -> [String] {
        s.run()
        var lines: [String] = []
        for try await line in s.lines { lines.append(line) }
        return lines
    }

    /// The last line, emitted WITHOUT a trailing newline right before exit, must still arrive.
    @Test func deliversTrailingLineWithoutNewline() async throws {
        let lines = try await collect(stream("printf 'a\\nb\\nc'"))   // no newline after "c"
        #expect(lines == ["a", "b", "c"])
    }

    /// A whole burst survives teardown — every line, in order, exactly once.
    @Test func preservesFullOutputThroughTeardown() async throws {
        let n = 500
        let script = "i=1; while [ $i -le \(n) ]; do echo \"line-$i\"; i=$((i+1)); done"
        let lines = try await collect(stream(script))
        #expect(lines == (1...n).map { "line-\($0)" })
    }

    /// CRLF endings are normalized (the carriage return is stripped).
    @Test func stripsCarriageReturns() async throws {
        let lines = try await collect(stream("printf 'x\\r\\ny\\r\\n'"))
        #expect(lines == ["x", "y"])
    }

    /// A non-zero exit surfaces `.terminated` with the FULL stderr captured (drained before finish).
    @Test func nonZeroExitCapturesFullStderr() async throws {
        let s = stream("printf 'boom-on-stderr' 1>&2; exit 7")
        s.run()
        do {
            for try await _ in s.lines {}
            Issue.record("expected the stream to throw on non-zero exit")
        } catch let error as ProcessError {
            guard case .terminated(let code, let stderr) = error else {
                Issue.record("expected .terminated, got \(error)"); return
            }
            #expect(code == 7)
            #expect(stderr.contains("boom-on-stderr"))
        }
    }

    /// N1 guardian: a newline-less final stdout line plus concurrent stderr, with the child exiting
    /// immediately, must never drop the final line — across many runs that hammer the stdout-EOF vs
    /// stderr-EOF vs termination interleaving. Sabotage (mark stdoutAtEOF before yielding the trailing
    /// line) lets another queue finish the stream in the gap, dropping it.
    @Test func finalLineSurvivesTeardownUnderStderrRace() async throws {
        let marker = "[GRABBYFILE]/tmp/grabby/final.mp4"
        for _ in 0..<200 {
            let lines = try await collect(stream("printf 'warn-a\\nwarn-b\\n' 1>&2; printf '\(marker)'"))
            #expect(lines.last == marker)
        }
    }

    /// A child interrupted via `cancel()` finishes the stream with `CancellationError`.
    @Test func cancelSurfacesCancellation() async throws {
        let s = stream("sleep 5; echo done")
        s.run()
        s.cancel()
        await #expect(throws: CancellationError.self) {
            for try await _ in s.lines {}
        }
    }

    /// N5: a child killed by an UNREQUESTED signal (a crash) surfaces as a `.terminated` failure
    /// carrying its stderr — not as a clean CancellationError. Sabotage (map any signal to .cancelled)
    /// makes this throw CancellationError instead and fails the .terminated expectation.
    @Test func uncaughtSignalSurfacesAsFailureNotCancellation() async throws {
        let s = stream("printf 'crash-diag' 1>&2; kill -SEGV $$")
        s.run()
        do {
            for try await _ in s.lines {}
            Issue.record("expected a failure on crash")
        } catch let error as ProcessError {
            guard case .terminated(_, let stderr) = error else {
                Issue.record("expected .terminated, got \(error)"); return
            }
            #expect(stderr.contains("crash-diag"))
        } catch {
            Issue.record("expected ProcessError.terminated, got \(error)")
        }
    }

    /// N2: runCollectingOutput abandons a hung child at the timeout instead of waiting for an EOF
    /// that never comes. Sabotage (let the timeout only throw without abandon) leaves the collector
    /// stuck and the call hangs until the child exits on its own (~30s), failing the <5s bound.
    @Test func runCollectingOutputAbandonsHungChild() async throws {
        struct TimedOut: Error {}
        let s = stream("sleep 30")
        let start = Date()
        await #expect(throws: TimedOut.self) {
            _ = try await s.runCollectingOutput(timeout: .milliseconds(300), timeoutError: { TimedOut() })
        }
        #expect(Date().timeIntervalSince(start) < 5)
    }

    /// Up to 10 s, well under the 30 s these children live: on a busy Mac no fixed pause is long enough.
    private func waitUntil(_ predicate: () -> Bool) async throws {
        for _ in 0..<200 where !predicate() { try await Task.sleep(for: .milliseconds(50)) }
    }

    /// T7: abandon() force-kills a child that IGNORES SIGTERM, so a timed-out probe can't keep its
    /// pipe fds (and the object) alive. The `trap` makes the child survive SIGTERM, and the SIGINT that
    /// ending the stream sends; only the SIGKILL in abandon ends it. Sabotage (revert abandon to
    /// process.terminate()/SIGTERM) leaves it running and this fails.
    @Test func abandonForceKillsChildIgnoringSigterm() async throws {
        struct TimedOut: Error {}
        let s = stream("trap '' INT TERM; sleep 30")
        _ = try? await s.runCollectingOutput(timeout: .milliseconds(300), timeoutError: { TimedOut() })
        try await waitUntil { !s.isRunning }
        #expect(!s.isRunning)
    }

    /// N15: captured stderr is bounded — emitting far more than the cap retains at most the cap.
    @Test func stderrIsCappedToBound() async throws {
        let s = stream("head -c 200000 /dev/zero | tr '\\0' 'x' 1>&2; exit 1")
        s.run()
        do { for try await _ in s.lines {} } catch { /* non-zero exit expected */ }
        #expect(s.capturedStderrString().utf8.count <= Constants.maxCapturedStderrBytes)
    }

    /// N6: descendants(of:) finds the whole process tree, so teardown can kill grandchildren
    /// (ffmpeg/deno) that yt-dlp spawns — not just the direct child. `sh -c "sleep 30; :"` forces sh
    /// to FORK `sleep` (the trailing `:` defeats the exec-the-last-command optimization).
    @Test func descendantsFindsTheProcessTree() async throws {
        let proc = Process()
        proc.executableURL = Self.shell
        proc.arguments = ["-c", "sleep 30; :"]
        proc.environment = Self.env
        try proc.run()
        defer { proc.terminate() }
        // Wait for sh to fork its child: on a busy Mac that can take longer than any fixed pause.
        try await waitUntil { !ChildProcessRegistry.descendants(of: proc.processIdentifier).isEmpty }

        let descendants = ChildProcessRegistry.descendants(of: proc.processIdentifier)
        #expect(!descendants.isEmpty)                    // the `sleep` grandchild is discovered
        #expect(descendants.allSatisfy { $0.start > 0 }) // each carries its start time (identity)
        for d in descendants { kill(d.pid, SIGKILL) }    // clean up the tree
    }

    /// V1: app-quit teardown escalates to SIGKILL, so a registered child that IGNORES SIGTERM is still
    /// killed (not left to reparent to launchd). Uses an isolated registry instance, not the shared
    /// singleton, to avoid touching other tests' processes. Sabotage (SIGTERM only) leaves it running.
    @Test func terminateAllSigkillsSigtermIgnoringChild() async throws {
        let registry = ChildProcessRegistry()
        let proc = Process()
        proc.executableURL = Self.shell
        proc.arguments = ["-c", "trap '' TERM; sleep 30; :"]
        proc.environment = Self.env
        try proc.run()
        let pid = proc.processIdentifier
        defer { kill(pid, SIGKILL) }
        registry.register(pid)
        try await waitUntil { !ChildProcessRegistry.descendants(of: pid).isEmpty }   // its trap is already set

        registry.terminateAll()                          // SIGTERM (trapped) → grace → SIGKILL
        try await waitUntil { !proc.isRunning }
        #expect(!proc.isRunning)
    }

    /// T8: a signal is sent only when the PID's start time still matches — a recycled PID (modelled by
    /// a wrong start time) is not signalled. Sabotage (drop the start-time check in signalIfSame) lets
    /// the mismatched call signal a live PID and this fails. Uses signal 0 (a no-op liveness probe).
    @Test func signalIfSameGuardsAgainstPidReuse() async throws {
        let proc = Process()
        proc.executableURL = Self.shell
        proc.arguments = ["-c", "sleep 30"]
        proc.environment = Self.env
        try proc.run()
        defer { proc.terminate() }
        let pid = proc.processIdentifier
        try? await Task.sleep(for: .milliseconds(200))

        let realStart = ChildProcessRegistry.startTime(of: pid)
        #expect(realStart != nil)
        #expect(ChildProcessRegistry.signalIfSame(pid, expectedStart: realStart!, signal: 0))   // identity matches
        #expect(!ChildProcessRegistry.signalIfSame(pid, expectedStart: 1, signal: 0))            // stale identity → no signal
    }

    /// A binary that cannot launch finishes with `.launchFailed` on first iteration.
    @Test func launchFailureSurfacesError() async throws {
        let s = ProcessLineStream(executableURL: URL(fileURLWithPath: "/nonexistent/grabby-binary"),
                                  arguments: [], environment: Self.env)
        s.run()
        do {
            for try await _ in s.lines {}
            Issue.record("expected a launch failure")
        } catch let error as ProcessError {
            guard case .launchFailed = error else { Issue.record("expected .launchFailed, got \(error)"); return }
        }
    }

    /// I3: once the app's teardown began, no new child may start — it would outlive Grabby.
    @Test func nothingIsLaunchedAfterTeardownBegan() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "grabby-late-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: marker) }
        let registry = ChildProcessRegistry()
        registry.terminateAll()
        #expect(!registry.register(1))
        let stream = ProcessLineStream(executableURL: URL(fileURLWithPath: "/usr/bin/touch"),
                                       arguments: [marker.path], environment: [:], registry: registry)
        stream.run()
        await #expect(throws: CancellationError.self) { for try await _ in stream.lines {} }
        #expect(!FileManager.default.fileExists(atPath: marker.path))
    }
}
