//
//  FolderWatcherTests.swift
//  GrabbyTests
//
//  Guardian for the FSEvents watcher's path filter (ADR-0019). The watcher aims at the download
//  folders, but the per-job sandbox `.grabby-tmp` lives INSIDE one of them (ADR-0016): an active
//  download writes fragments there every few hundred ms. Without the filter, that churn would wake a
//  full library re-scan ~twice a second for the whole download — work that can never affect a finished
//  file. `shouldTick` drops events confined to the sandbox subtree while still ticking on any real
//  change to a watched folder.
//

import Foundation
import Testing
@testable import Grabby

struct FolderWatcherTests {

    private let dl = "/Users/me/Downloads"
    private var sandboxRoot: String { "\(dl)/\(YTDLPService.intermediateDirName)" }
    private var sandboxJob: String { "\(sandboxRoot)/2B1F-UUID" }

    // MARK: events confined to the sandbox don't tick

    @Test func sandboxOnlyEventsAreDropped() {
        // A download writing fragments: FSEvents reports the sandbox dirs only.
        #expect(FolderWatcher.shouldTick(forPaths: [sandboxJob],
                                         ignoring: YTDLPService.intermediateDirName) == false)
        #expect(FolderWatcher.shouldTick(forPaths: [sandboxRoot, sandboxJob],
                                         ignoring: YTDLPService.intermediateDirName) == false)
    }

    // MARK: a real change to the watched folder ticks

    @Test func realFolderEventTicks() {
        // The user deletes a finished file → FSEvents reports the destination folder itself.
        #expect(FolderWatcher.shouldTick(forPaths: [dl],
                                         ignoring: YTDLPService.intermediateDirName) == true)
    }

    // MARK: a mixed batch (promote moves a file OUT of the sandbox into the folder) ticks

    @Test func mixedBatchTicks() {
        #expect(FolderWatcher.shouldTick(forPaths: [sandboxJob, dl],
                                         ignoring: YTDLPService.intermediateDirName) == true)
    }

    // MARK: fail-open — no filter, or an empty/undecodable batch, always ticks

    @Test func failsOpenWithoutFilterOrPaths() {
        #expect(FolderWatcher.shouldTick(forPaths: [sandboxJob], ignoring: nil) == true)
        #expect(FolderWatcher.shouldTick(forPaths: [], ignoring: YTDLPService.intermediateDirName) == true)
    }
}
