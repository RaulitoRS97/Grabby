//
//  ProcessLineStream.swift
//  Grabby
//
//  Bridges a Foundation `Process` to an `AsyncThrowingStream<String, Error>` of stdout lines.
//
//  Why not `FileHandle.bytes.lines`? It performs blocking reads on Swift Concurrency's cooperative
//  thread pool and deadlocks/hangs when driven from a Task (confirmed gotcha). Instead we drain the
//  pipe with a `readabilityHandler` and split on "\n" ourselves.
//
//  Teardown (the subtle part): a descriptor must never be read from two places at once. We detect
//  EOF *inside* the readability handler (an empty `availableData`) and finish the stream only once
//  stdout AND stderr have reached EOF AND the process has exited — so the last (possibly
//  newline-less) line and the full stderr are captured. The termination handler only records the
//  exit status; it never reads the descriptors (doing so would race the in-flight readability
//  handler on the same fd — dropping/reordering the last line, or crashing with a double read).
//
//  Strict concurrency: `Process`, `Pipe` and `FileHandle` are non-Sendable, while the readability
//  and termination handlers are `@Sendable`. We keep every non-Sendable object behind this
//  `@unchecked Sendable` type and guard its mutable state with a lock, so the handlers can touch it
//  safely. `AsyncThrowingStream.Continuation` is itself Sendable, so it can be stored.
//

import Foundation
import Darwin   // proc_listchildpids (libproc) — process-tree teardown (N6)

/// Failure surfaced through the line stream.
nonisolated enum ProcessError: Error, Sendable, Equatable {
    /// `process.run()` itself failed (binary missing / not executable).
    case launchFailed(String)
    /// The child exited with a non-zero status. `stderr` carries its captured diagnostics.
    case terminated(code: Int32, stderr: String)
}

/// Synchronous, thread-safe registry of live child PIDs, so `applicationWillTerminate` can kill them
/// all without hopping to an actor (invariant I3). Children would otherwise be reparented to launchd
/// and keep running after Grabby quits.
nonisolated final class ChildProcessRegistry: @unchecked Sendable {
    static let shared = ChildProcessRegistry()
    private let lock = NSLock()
    private var pids: Set<pid_t> = []

    /// Set once teardown began. The app's actors keep running while it waits, so without this a child
    /// launched after the snapshot below (e.g. the second client of ADR-0022) would outlive Grabby.
    private var shuttingDown = false

    var isShuttingDown: Bool { lock.withLock { shuttingDown } }

    /// Returns false when teardown already began: the caller must kill the child itself.
    @discardableResult
    func register(_ pid: pid_t) -> Bool {
        lock.withLock {
            guard !shuttingDown else { return false }
            pids.insert(pid)
            return true
        }
    }
    func unregister(_ pid: pid_t) { lock.withLock { _ = pids.remove(pid) } }

    /// SIGTERM every live child **and its descendants**. yt-dlp spawns ffmpeg/deno as grandchildren
    /// that aren't registered here; killing only the direct pid would reparent them to launchd and
    /// leave them running after Grabby quits (I3 / N6). Called from app teardown.
    func terminateAll() {
        let snapshot = lock.withLock { shuttingDown = true; return pids }
        var trees: [(pid: pid_t, start: UInt64, descendants: [Descendant])] = []
        for pid in snapshot where pid > 0 {
            guard let start = Self.startTime(of: pid) else { continue }
            let descendants = Self.descendants(of: pid)
            for d in descendants { Self.signalIfSame(d.pid, expectedStart: d.start, signal: SIGTERM) }
            Self.signalIfSame(pid, expectedStart: start, signal: SIGTERM)
            trees.append((pid, start, descendants))
        }
        // Escalate: a child that ignores SIGTERM would reparent to launchd and outlive Grabby (I3).
        // After a short grace for clean exits, SIGKILL any survivor. signalIfSame skips PIDs that
        // already exited (start time gone), so we never signal a recycled PID (V1).
        guard !trees.isEmpty else { return }
        usleep(UInt32(Constants.teardownGraceMilliseconds) * 1000)
        for t in trees {
            for d in t.descendants { Self.signalIfSame(d.pid, expectedStart: d.start, signal: SIGKILL) }
            Self.signalIfSame(t.pid, expectedStart: t.start, signal: SIGKILL)
        }
    }

    /// A descendant PID paired with its start time, so a signal can be gated on identity (T8).
    typealias Descendant = (pid: pid_t, start: UInt64)

    /// All transitive descendants of `pid`, grandchildren first (so a tree is torn down leaf-up),
    /// each captured with its start time for the PID-reuse guard.
    static func descendants(of pid: pid_t) -> [Descendant] {
        var result: [Descendant] = []
        for child in childPIDs(of: pid) {
            result.append(contentsOf: descendants(of: child))
            if let start = startTime(of: child) { result.append((child, start)) }
        }
        return result
    }

    /// Send `signal` to `pid` ONLY if it is still the same process we identified (start time
    /// unchanged), so a PID recycled between enumeration and kill isn't signalled (T8). This narrows
    /// the reuse window to the gap between this start-time read and the kill — macOS has no atomic
    /// check-and-signal primitive (no `pidfd`), so the residual window can't be closed without process
    /// groups; accepted as negligible for teardown-only signalling (V6). `signal == 0` is a no-op
    /// liveness probe. Returns whether the signal was sent.
    @discardableResult
    static func signalIfSame(_ pid: pid_t, expectedStart: UInt64, signal: Int32) -> Bool {
        guard pid > 0, startTime(of: pid) == expectedStart else { return false }
        return kill(pid, signal) == 0
    }

    /// Process start time in microseconds (identity beyond the recyclable PID), or nil if it's gone.
    static func startTime(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return UInt64(info.pbi_start_tvsec) * 1_000_000 + UInt64(info.pbi_start_tvusec)
    }

    /// Immediate child PIDs of `pid` via libproc. With a real buffer, `proc_listchildpids` returns the
    /// number of PIDs written (one `pid_t` each), not a byte count.
    private static func childPIDs(of pid: pid_t) -> [pid_t] {
        // Grow the buffer if the kernel fills it: a full buffer may have truncated a wide tree, which
        // would leave descendants un-killed at teardown (an I3 hole). Start small (real trees are
        // tiny) and double up to a sane ceiling rather than assuming a fixed 4096 cap (N2).
        var capacity = 1024
        let ceiling = 1 << 18   // 262144 — far beyond any tree yt-dlp/ffmpeg/deno could produce
        while true {
            var buffer = [pid_t](repeating: 0, count: capacity)
            let returned = proc_listchildpids(pid, &buffer, Int32(capacity * MemoryLayout<pid_t>.stride))
            guard returned > 0 else { return [] }
            let count = min(Int(returned), capacity)
            if count < capacity || capacity >= ceiling {
                return Array(buffer.prefix(count)).filter { $0 > 0 }
            }
            capacity *= 2   // buffer was full → possibly truncated; retry larger
        }
    }
}

nonisolated final class ProcessLineStream: @unchecked Sendable {

    /// stdout, line by line (newline-stripped). Finishes when the child exits 0; throws
    /// `ProcessError.terminated` on non-zero exit, `ProcessError.launchFailed` if launch failed,
    /// or `CancellationError` if the child was interrupted via `cancel()`.
    let lines: AsyncThrowingStream<String, Error>

    private let process: Process
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let continuation: AsyncThrowingStream<String, Error>.Continuation

    /// How the child finished, recorded by the termination handler.
    private enum ExitOutcome { case cancelled, success, failure(code: Int32) }

    private let lock = NSLock()
    private var stdoutBuffer = Data()
    private var stderrData = Data()
    // Teardown coordination — all guarded by `lock`.
    private var stdoutAtEOF = false
    private var stderrAtEOF = false
    private var exitOutcome: ExitOutcome?     // non-nil ⇒ the process has exited
    private var didFinish = false
    /// Whether this child's PID is currently in `ChildProcessRegistry`. Guarded by `lock` so `register`
    /// (in `run()`) and `unregister` (in the termination handler, on another queue) can't race a
    /// fast-exiting child into leaving a dead PID stranded in the registry forever.
    private var registered = false
    /// True once we (not the OS) asked the child to stop — via cancel()/terminate()/abandon(). Lets
    /// us tell a requested interrupt apart from a crash (uncaught SIGSEGV/SIGBUS/OOM kill).
    private var userInterrupted = false

    /// Injectable so tests can simulate the app's teardown without ending the shared registry's life.
    private let registry: ChildProcessRegistry

    init(executableURL: URL, arguments: [String], environment: [String: String],
         registry: ChildProcessRegistry = .shared) {
        self.registry = registry
        let process = Process()
        process.executableURL = executableURL
        process.arguments = arguments
        process.environment = environment
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
        self.process = process

        var captured: AsyncThrowingStream<String, Error>.Continuation!
        self.lines = AsyncThrowingStream(bufferingPolicy: .unbounded) { captured = $0 }
        self.continuation = captured

        // stdout: emit complete lines as they arrive; an empty read is EOF — flush the trailing
        // partial line and mark stdout done. Reads happen ONLY here (FileHandle serializes a single
        // handle's callbacks), so the descriptor is never read concurrently.
        stdoutPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                // Yield the trailing (possibly newline-less) line BEFORE marking stdoutAtEOF, so no
                // other queue can satisfy finalizeIfReady() and finish the continuation in the gap —
                // which would turn these yields into no-ops and drop the last line.
                let trailing = lock.withLock { extractLinesLocked(flushPartial: true) }
                for line in trailing { continuation.yield(line) }
                lock.withLock { stdoutAtEOF = true }
                finalizeIfReady()
            } else {
                for line in ingestStdout(chunk) { continuation.yield(line) }
            }
        }
        // stderr: accumulate for the error message; an empty read is EOF.
        stderrPipe.fileHandleForReading.readabilityHandler = { [self] handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                lock.withLock { stderrAtEOF = true }
                finalizeIfReady()
            } else {
                lock.withLock {
                    stderrData.append(chunk)
                    // Keep only the most recent slice — the tail carries the actual error (N15). Trim
                    // only past a high-water mark (2× the cap) so the O(n) front-shift amortises instead
                    // of running on every over-cap read of a chatty child; the retained tail stays
                    // between `cap` and `2·cap`, so memory is still bounded (L8).
                    let cap = Constants.maxCapturedStderrBytes
                    if stderrData.count > cap * 2 { stderrData.removeFirst(stderrData.count - cap) }
                }
            }
        }

        process.terminationHandler = { [self] proc in
            lock.withLock {
                // Unregister inside the same lock that gates registration, so a child that exits in the
                // window before run() registers it doesn't strand a dead PID (unregister only if we
                // actually registered; a not-yet-registered exit flips exitOutcome so run() skips it).
                if registered {
                    registry.unregister(proc.processIdentifier)
                    registered = false
                }
                if proc.terminationReason == .uncaughtSignal {
                    // A signal death is a clean cancel ONLY if we requested it; an unrequested signal
                    // (SIGSEGV/SIGBUS/OOM kill) is a crash → surface it as a failure with the stderr,
                    // never as a silent cancellation. 128+signal is the conventional exit code.
                    exitOutcome = userInterrupted ? .cancelled : .failure(code: 128 + proc.terminationStatus)
                } else if proc.terminationStatus == 0 {
                    exitOutcome = .success
                } else {
                    exitOutcome = .failure(code: proc.terminationStatus)
                }
            }
            finalizeIfReady()
        }

        // If the consumer stops iterating (e.g. its Task is cancelled), interrupt the child.
        continuation.onTermination = { [self] _ in cancel() }
    }

    /// Launch the child. If launching fails, the stream finishes with `ProcessError.launchFailed`
    /// (so the consumer learns on its first iteration).
    func run() {
        // The app is quitting: launch nothing (I3).
        guard !registry.isShuttingDown else { return abandon(throwing: CancellationError()) }
        do {
            try process.run()
            let refused = lock.withLock { () -> Bool in
                // Skip registration if the child already exited (its termination handler ran first) —
                // registering then would insert an already-dead PID that nothing ever removes.
                guard exitOutcome == nil else { return false }
                registered = registry.register(process.processIdentifier)
                return !registered
            }
            if refused { abandon(throwing: CancellationError()) }   // teardown began during the launch
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            process.terminationHandler = nil
            let shouldFinish = lock.withLock { () -> Bool in
                guard !didFinish else { return false }
                didFinish = true
                return true
            }
            if shouldFinish {
                continuation.finish(throwing: ProcessError.launchFailed(error.localizedDescription))
            }
        }
    }

    /// Gracefully stop the child (SIGINT, like Ctrl-C) so yt-dlp cleans up its partial files.
    func cancel() {
        lock.withLock { userInterrupted = true }
        if process.isRunning { process.interrupt() }
    }

    /// Forcefully terminate (SIGTERM) — used for app-quit teardown (invariant I3). Kills the child's
    /// descendants (ffmpeg/deno) too so they don't outlive Grabby (N6).
    ///
    /// Note: this is SIGTERM only and does NOT escalate to SIGKILL or finish the stream — a child that
    /// traps SIGTERM would survive this call alone. The hard guarantee for I3 comes from
    /// `ChildProcessRegistry.terminateAll()` (called from `applicationWillTerminate`), which does the
    /// SIGTERM → grace → SIGKILL escalation over the whole tree. For a deterministic stop OUTSIDE
    /// app-quit (e.g. a timeout), use `abandon(throwing:)`, which SIGKILLs the tree and finishes the
    /// stream (N1).
    func terminate() {
        lock.withLock { userInterrupted = true }
        if process.isRunning {
            for d in ChildProcessRegistry.descendants(of: process.processIdentifier) {
                ChildProcessRegistry.signalIfSame(d.pid, expectedStart: d.start, signal: SIGTERM)
            }
            process.terminate()   // direct child: Foundation owns it (no PID-reuse risk)
        }
    }

    /// Force the stream to finish NOW, without waiting for EOF — used by timeouts so a stalled child
    /// (or a grandchild holding the pipe open) can't block the consumer forever. We've given up on this
    /// child, so SIGKILL the whole tree: a child that ignores SIGTERM would never be reaped, pinning
    /// `self` (via the terminationHandler) and leaking the pipe fds until app exit (T7). SIGKILL can't
    /// be trapped, so the child dies, is reaped, and our descriptors are released at dealloc — safely,
    /// without racing an in-flight readability handler on close().
    func abandon(throwing error: Error) {
        let shouldFinish = lock.withLock { () -> Bool in
            guard !didFinish else { return false }
            didFinish = true
            userInterrupted = true
            return true
        }
        guard shouldFinish else { return }
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        if process.isRunning {
            let pid = process.processIdentifier
            for d in ChildProcessRegistry.descendants(of: pid) {
                ChildProcessRegistry.signalIfSame(d.pid, expectedStart: d.start, signal: SIGKILL)
            }
            kill(pid, SIGKILL)   // direct child: Foundation owns it (no PID-reuse risk)
        }
        continuation.finish(throwing: error)
    }

    /// Run the child and collect all of stdout, giving up after `timeout` (abandon) so a stalled
    /// child / pipe-holding grandchild can't hang the caller. Throws the child's `ProcessError` on
    /// non-zero exit, or `timeoutError()` if it didn't finish in time.
    func runCollectingOutput(timeout: Duration,
                             timeoutError: @escaping @Sendable () -> Error) async throws -> String {
        run()
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                var output = ""
                for try await line in self.lines { output += line }
                return output
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                let error = timeoutError()
                self.abandon(throwing: error)
                throw error
            }
            defer { group.cancelAll(); self.abandon(throwing: CancellationError()) }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    var isRunning: Bool { process.isRunning }

    /// Captured stderr text (best-effort UTF-8), bounded to the last `maxCapturedStderrBytes`. The
    /// in-memory buffer is trimmed only past a 2× high-water mark to amortise the front-shift (L8), so
    /// the final tail is clamped here at read-out to honour the documented cap.
    func capturedStderrString() -> String {
        let data = lock.withLock { stderrData }
        let cap = Constants.maxCapturedStderrBytes
        let tail = data.count > cap ? data.suffix(cap) : data
        return String(decoding: tail, as: UTF8.self)
    }

    // MARK: - Private

    /// Finish the stream exactly once, only after both descriptors hit EOF and the process exited —
    /// so the final line and the full stderr are already captured. Called from the stdout/stderr
    /// EOF callbacks and the termination handler (different queues); the decision is taken under the
    /// lock, the actual `finish` outside it.
    private func finalizeIfReady() {
        let outcome: ExitOutcome? = lock.withLock {
            guard stdoutAtEOF, stderrAtEOF, let exitOutcome, !didFinish else { return nil }
            didFinish = true
            return exitOutcome
        }
        switch outcome {
        case .none:
            return
        case .cancelled:
            continuation.finish(throwing: CancellationError())
        case .success:
            continuation.finish()
        case .failure(let code):
            continuation.finish(throwing: ProcessError.terminated(code: code,
                                                                  stderr: capturedStderrString()))
        }
    }

    private func ingestStdout(_ chunk: Data) -> [String] {
        lock.withLock {
            stdoutBuffer.append(chunk)
            return extractLinesLocked(flushPartial: false)
        }
    }

    /// Caller must hold `lock`. Splits the buffer on `\n`; when `flushPartial` is true, also yields
    /// any trailing line that lacks a terminating newline.
    private func extractLinesLocked(flushPartial: Bool) -> [String] {
        var out: [String] = []
        while let nl = stdoutBuffer.firstIndex(of: 0x0A) {
            let lineData = stdoutBuffer[stdoutBuffer.startIndex..<nl]
            stdoutBuffer.removeSubrange(stdoutBuffer.startIndex...nl)
            out.append(decodeLine(lineData))
        }
        if flushPartial, !stdoutBuffer.isEmpty {
            out.append(decodeLine(stdoutBuffer))
            stdoutBuffer.removeAll(keepingCapacity: false)
        }
        return out
    }

    private func decodeLine(_ data: Data) -> String {
        var s = String(decoding: data, as: UTF8.self)
        if s.hasSuffix("\r") { s.removeLast() }
        return s
    }
}
