//
//  FolderWatcher.swift
//  Grabby
//
//  Watches a set of directories with FSEvents and emits a coalesced "something changed" tick. Used by
//  DownloadManager to notice — in real time — when a finished download is moved or deleted in Finder
//  while Grabby is running, so the library can mark that row "missing on disk" instead of offering
//  Open / Show in Finder / Move to Trash for a file that is no longer there (ADR-0019).
//
//  Design notes:
//  - The tick is mostly PATH-AGNOSTIC: we don't decode which file changed, only that the watched tree
//    changed under a relevant path. The consumer answers the only question that matters — "do my files
//    still exist?" — with one cheap `stat` per finished job. The single exception is an optional
//    `ignoredPathComponent`: events whose every path sits under that component (the per-job download
//    sandbox `.grabby-tmp`, which lives *inside* a watched destination folder — ADR-0016) are dropped,
//    so the heavy fragment churn of an active download doesn't wake a full re-scan it can never affect.
//  - Lifetime/safety: the FSEvents context RETAINS `self` (retain/release callbacks), so a live stream
//    keeps the watcher alive — the unretained-callback use-after-free is impossible, and `deinit` can
//    only run once no stream is alive. All mutable state (`stream`, `watched`) is confined to the
//    private serial `queue`, which also receives the FSEvents callbacks; the AsyncStream continuation
//    is itself `Sendable`. Hence `@unchecked Sendable`.
//  - `nonisolated`: the project defaults types to `@MainActor`; this object lives entirely off the main
//    actor.
//

import Foundation
import CoreServices

nonisolated final class FolderWatcher: @unchecked Sendable {

    /// Ticks on every coalesced filesystem change under the watched directories. Buffers only the
    /// newest tick: a burst (e.g. emptying a folder) collapses into a single re-scan by the consumer.
    let changes: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    /// A path component whose subtree is ignored (e.g. the `.grabby-tmp` download sandbox). An event is
    /// dropped only when ALL of its paths fall under this component; nil disables the filter.
    private let ignoredPathComponent: String?

    /// Serializes all FSEvents lifecycle calls and receives the stream's callbacks.
    private let queue = DispatchQueue(label: "com.raul.Grabby.FolderWatcher")
    private var stream: FSEventStreamRef?      // touched only on `queue`
    private var watched: Set<String> = []      // touched only on `queue`

    init(ignoring ignoredPathComponent: String? = nil) {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self,
                                                            bufferingPolicy: .bufferingNewest(1))
        self.changes = stream
        self.continuation = continuation
        self.ignoredPathComponent = ignoredPathComponent
    }

    /// Point the watcher at a new set of directories. A no-op when unchanged; otherwise the underlying
    /// FSEvents stream is rebuilt for the new set. Safe to call from the main actor.
    func setDirectories(_ directories: Set<String>) {
        queue.async { [self] in
            guard directories != watched else { return }
            watched = directories
            rebuildLocked()
        }
    }

    /// Tear down the FSEvents stream and finish the `changes` sequence (app teardown).
    func stop() {
        queue.async { [self] in
            teardownLocked()
            continuation.finish()
        }
    }

    deinit {
        // The FSEvents context retains `self`, so reaching deinit means no stream is alive (`stream` is
        // nil): a live stream would hold a reference and keep us from being deallocated. Nothing to tear
        // down here but the sequence.
        continuation.finish()
    }

    // MARK: queue-isolated internals

    private func rebuildLocked() {
        teardownLocked()
        guard !watched.isEmpty else { return }

        // RETAIN/RELEASE the watcher through the context so a live stream keeps `self` alive (and so a
        // failed create never leaks: FSEvents only retains once it stores `info`).
        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: { info in
                guard let info else { return nil }
                _ = Unmanaged<FolderWatcher>.fromOpaque(info).retain()
                return info
            },
            release: { info in
                guard let info else { return }
                Unmanaged<FolderWatcher>.fromOpaque(info).release()
            },
            copyDescription: nil)

        // Callback (delivered on `queue`): recover `self`, decode the changed paths, filter, tick.
        let callback: FSEventStreamCallback = { _, info, _, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue()
            let paths = (unsafeBitCast(eventPaths, to: NSArray.self) as? [String]) ?? []
            watcher.handle(paths)
        }

        let flags = FSEventStreamCreateFlags(kFSEventStreamCreateFlagNoDefer
                                             | kFSEventStreamCreateFlagUseCFTypes)
        guard let newStream = FSEventStreamCreate(
            nil,
            callback,
            &context,
            Array(watched) as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            Constants.fileWatcherLatencySeconds,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(newStream, queue)
        FSEventStreamStart(newStream)
        stream = newStream
    }

    private func teardownLocked() {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)   // triggers the context's release callback, balancing the retain
        FSEventStreamRelease(stream)
        self.stream = nil
    }

    /// Decide and tick (reads only immutable state, so it is safe on the callback's `queue`).
    private func handle(_ paths: [String]) {
        if Self.shouldTick(forPaths: paths, ignoring: ignoredPathComponent) { continuation.yield() }
    }

    /// Whether a batch of FSEvents paths warrants a tick: yes, unless EVERY path is confined to the
    /// ignored subtree (the download sandbox). Fails open — an empty/undecodable batch or no filter
    /// ticks — so a re-scan is never wrongly suppressed. Pure, so it is unit-tested without FSEvents.
    static func shouldTick(forPaths paths: [String], ignoring ignored: String?) -> Bool {
        guard let ignored, !paths.isEmpty else { return true }
        return paths.contains {
            !$0.contains("/\(ignored)/") && !$0.hasSuffix("/\(ignored)")
        }
    }
}
