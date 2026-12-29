//
//  ComposerManagerStateTests.swift
//  GrabbyTests
//
//  Guardians for three state/UX fixes:
//   R3 — post-processing must clear when a video+audio download starts its audio pass.
//   R6 — analyzing a low-res video then a high-res one must restore the preferred quality.
//   R7 — a failed playlist enumeration in a batch must surface an error, not be swallowed.
//
//  Reuses `FakeYTDLPService` (defined in DownloadManagerConcurrencyTests.swift).
//

import Foundation
import SwiftData
import Testing
@testable import Grabby

@MainActor
struct ComposerManagerStateTests {

    private static let tmp = URL(fileURLWithPath: "/tmp/grabby-tests")

    private func makeManager(limit: Int = 1) throws -> (DownloadManager, FakeYTDLPService, ModelContainer) {
        let container = try ModelContainer(
            for: DownloadJob.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        let fake = FakeYTDLPService()
        let manager = DownloadManager(modelContext: container.mainContext, service: fake, concurrencyLimit: limit)
        return (manager, fake, container)
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool, iterations: Int = 2000) async {
        for _ in 0..<iterations {
            if predicate() { return }
            await Task.yield()
        }
    }

    private func meta(height: Int) -> VideoMetadata {
        let json = "{\"id\":\"x\",\"title\":\"t\",\"formats\":[{\"format_id\":\"f\",\"vcodec\":\"avc1\",\"height\":\(height)}]}"
        return try! YTDLPService.decodeMetadata(from: json)
    }

    // MARK: R3 — post-processing clears on a fresh downloading tick

    @Test func postProcessingClearsWhenAudioStreamResumes() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let request = DownloadRequest(url: "https://youtu.be/dQw4w9WgXcQ", destinationDirectory: Self.tmp)
        let job = manager.enqueue(request, title: "Job")
        await waitUntil { fake.inFlight == 1 }

        fake.emitProgress(jobID: job.id, status: "finished")     // video stream done → "Processing…"
        await waitUntil { manager.isPostProcessing(job.id) }
        #expect(manager.isPostProcessing(job.id))

        fake.emitProgress(jobID: job.id, status: "downloading")  // audio stream starts
        await waitUntil { !manager.isPostProcessing(job.id) }
        #expect(!manager.isPostProcessing(job.id))               // R3: must leave post-processing
    }

    // MARK: R6 — quality restores to preferred before clamping

    @Test func clampQualityRestoresPreferredBeforeClamping() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()   // preferredQuality defaults to .default (1080p)

        fake.stubMetadata = meta(height: 480)
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)
        #expect(composer.quality == .p480)        // clamped down to what the 480p video offers

        fake.stubMetadata = meta(height: 2160)
        composer.urlText = "https://youtu.be/e-j2QHsc8P8"
        await composer.analyze(using: manager)
        #expect(composer.quality == .default)     // R6: restored to 1080p, NOT pinned at 480p
    }

    /// The analyzed video's own limit must not reach what is downloaded next: its whole list, another
    /// playlist, or a batch.
    @Test func aLowResolutionVideoDoesNotLowerListsOrBatches() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        let list = try oneEntryPlaylist()
        fake.stubMetadata = meta(height: 480)
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)
        #expect(composer.makeRequest(destination: Self.tmp)?.quality == .p480)
        #expect(composer.playlistOptions.quality == .p1080)
        #expect(composer.playlistItems(list, destination: Self.tmp).first?.request.quality == .p1080)

        composer.reset()
        #expect(composer.makeRequest(forURL: "https://youtu.be/e-j2QHsc8P8", destination: Self.tmp).quality == .p1080)
    }

    /// A link with parameters absorbs what is typed after it, so the pair still normalizes to the first
    /// video. It must drop its preview all the same, or its limit would rule the batch.
    @Test func addingASecondLinkDropsTheAnalyzedVideo() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        fake.stubMetadata = meta(height: 480)
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ?si=abc"
        await composer.analyze(using: manager)
        #expect(composer.quality == .p480)
        composer.urlText += " https://youtu.be/e-j2QHsc8P8"
        #expect(composer.isBatch && composer.metadata == nil)
        #expect(composer.quality == .p1080)
        composer.quality = .p2160
        #expect(composer.makeRequest(forURL: composer.batchURLs[1], destination: Self.tmp).quality == .p2160)
    }

    /// A quality picked by hand is a wish, like every other option: it stays for lists and later videos.
    @Test func aPickedQualityIsKept() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        fake.stubMetadata = meta(height: 2160)
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)
        composer.quality = .p2160
        composer.reset()
        #expect(composer.quality == .p2160)
        #expect(composer.playlistOptions.quality == .p2160)

        fake.stubMetadata = meta(height: 720)
        composer.urlText = "https://youtu.be/e-j2QHsc8P8"
        await composer.analyze(using: manager)
        #expect(composer.quality == .p720)          // the best this one has…
        #expect(composer.playlistOptions.quality == .p2160)
        composer.quality = .p480
        #expect(composer.playlistOptions.quality == .p480)
        composer.quality = .p720                    // …and going back to it only undoes the 480p
        #expect(composer.playlistOptions.quality == .p1080)
    }

    // MARK: Settings — a changed default reaches the open window, and only that one

    @Test func aChangedDefaultAppliesWithoutTouchingOtherChoices() async throws {
        let suite = "grabby-test-\(UUID().uuidString)"
        let preferences = Preferences(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        composer.applyDefaults(from: preferences)
        composer.videoContainer = .mkv              // a choice for the current link

        fake.stubMetadata = meta(height: 480)
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)

        let before = preferences.downloadDefaults
        preferences.filenameScheme = .titleOnly
        preferences.defaultQuality = .p2160
        composer.applyDefaults(preferences.downloadDefaults, replacing: before)

        #expect(composer.filenameScheme == .titleOnly)
        #expect(composer.videoContainer == .mkv)
        #expect(composer.quality == .p480)          // still what this video offers
        #expect(composer.playlistOptions.quality == .p2160)
    }

    /// Every default is wired: change them all and each one must arrive.
    @Test func everyDefaultReachesTheComposer() throws {
        let suite = "grabby-test-\(UUID().uuidString)"
        let preferences = Preferences(defaults: try #require(UserDefaults(suiteName: suite)))
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let composer = Composer()
        composer.applyDefaults(from: preferences)
        let before = preferences.downloadDefaults
        preferences.defaultKind = .audio
        preferences.defaultQuality = .p720
        preferences.defaultAllowAV1VP9.toggle()
        preferences.defaultAudioBitrateKbps = 320
        preferences.defaultAudioFormat = .flac
        preferences.defaultVideoContainer = .mkv
        preferences.filenameScheme = .titleOnly
        preferences.defaultEmbedThumbnail.toggle()
        preferences.defaultEmbedMetadata.toggle()
        preferences.defaultDownloadSubtitles.toggle()
        preferences.subtitleLanguage = "ja"
        composer.applyDefaults(preferences.downloadDefaults, replacing: before)
        #expect(composer.currentOptions == preferences.downloadDefaults)
    }

    // MARK: R7 — batch playlist failures are surfaced, successes enqueue

    @Test func batchPlaylistFailureIsSurfaced() async throws {
        let (manager, _, container) = try makeManager()
        _ = container
        let composer = Composer()   // fake.stubPlaylist nil ⇒ fetchPlaylist throws

        await composer.enqueuePlaylists(["https://www.youtube.com/@Private"],
                                        using: manager, destination: Self.tmp)
        #expect(composer.errorMessage != nil)                       // R7: not swallowed
        #expect(composer.errorMessage?.contains("@Private") == true)   // names the offending URL (locale-agnostic)
    }

    private func oneEntryPlaylist() throws -> PlaylistMetadata {
        try YTDLPService.decodePlaylist(from: """
        {"_type":"playlist","title":"L","entries":[
          {"id":"DveYH4fQL4w","title":"V","url":"https://www.youtube.com/watch?v=DveYH4fQL4w"}]}
        """)
    }

    // MARK: ADR-0020 — list entries are stamped with the list title as their album

    @Test func playlistItemsStampAlbumWithListTitle() throws {
        let composer = Composer()
        let items = composer.playlistItems(try oneEntryPlaylist(), destination: Self.tmp)   // title "L"
        #expect(items.count == 1)
        #expect(items.first?.request.albumOverride == "L")
    }

    @Test func playlistWithoutTitleStampsNoAlbum() throws {
        let composer = Composer()
        let untitled = try YTDLPService.decodePlaylist(from: """
        {"_type":"playlist","entries":[
          {"id":"DveYH4fQL4w","title":"V","url":"https://www.youtube.com/watch?v=DveYH4fQL4w"}]}
        """)
        let items = composer.playlistItems(untitled, destination: Self.tmp)
        #expect(items.first?.request.albumOverride == nil)   // no title/channel/uploader → no forced album
    }

    // MARK: N9 — analyze discards a result whose URL was edited away during the await

    @Test func analyzeDiscardsResultWhenURLChangedDuringAwait() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        fake.stubMetadata = meta(height: 1080)
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        fake.onFetchMetadata = { composer.urlText = "https://youtu.be/e-j2QHsc8P8" }  // user edits mid-fetch
        await composer.analyze(using: manager)
        #expect(composer.metadata == nil)   // N9: stale metadata for the OLD url is not applied
    }

    // MARK: V4 — analyze()'s error path is also staleness-guarded

    @Test func analyzeDiscardsStaleErrorWhenURLChanged() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()   // stubMetadata nil ⇒ fetchMetadata throws
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        fake.onFetchMetadata = { composer.urlText = "https://youtu.be/e-j2QHsc8P8" }  // edit mid-fetch
        await composer.analyze(using: manager)
        #expect(composer.errorMessage == nil)   // V4: stale error not shown on the new context
    }

    @Test func analyzeShowsErrorWhenURLUnchanged() async throws {
        let (manager, _, container) = try makeManager()
        _ = container
        let composer = Composer()   // stubMetadata nil ⇒ fetchMetadata throws, URL not touched
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"
        await composer.analyze(using: manager)
        #expect(composer.errorMessage != nil)   // the error IS surfaced when the context is still current
    }

    // MARK: a video belonging to a playlist enumerates that list EAGERLY (so its videos are shown
    // before "download the whole list"), and a plain video does NOT.

    @Test func videoInPlaylistEnumeratesMembershipEagerly() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        fake.stubMetadata = meta(height: 1080)        // the single video
        fake.stubPlaylist = try oneEntryPlaylist()    // the list it belongs to
        composer.urlText = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123"
        await composer.analyze(using: manager)

        #expect(composer.metadata != nil)             // the video preview shows immediately
        #expect(composer.partOfPlaylistURL != nil)     // detected as part of a list
        await waitUntil { composer.playlistMembership != nil }   // enumerated detached, fills in below
        #expect(composer.playlistMembership?.count == 1)
    }

    @Test func plainVideoDoesNotEnumerateMembership() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        fake.stubMetadata = meta(height: 1080)
        fake.stubPlaylist = try oneEntryPlaylist()    // available, but must NOT be fetched here
        composer.urlText = "https://youtu.be/dQw4w9WgXcQ"   // no list=
        await composer.analyze(using: manager)

        #expect(composer.metadata != nil)
        #expect(composer.partOfPlaylistURL == nil)
        for _ in 0..<20 { await Task.yield() }        // let any (wrongly) spawned task run…
        #expect(composer.playlistMembership == nil)   // …it stays nil — no list= means no enumeration
    }

    // T1: a stale membership enumeration must not clobber a context the user has moved on from.
    @Test func staleMembershipDiscardedWhenURLChanged() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()
        fake.stubMetadata = meta(height: 1080)
        fake.stubPlaylist = try oneEntryPlaylist()
        // The user edits the URL WHILE the (detached) list enumeration is in flight — bumps the context.
        fake.onFetchPlaylist = { composer.urlText = "https://youtu.be/e-j2QHsc8P8" }
        composer.urlText = "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc123"
        await composer.analyze(using: manager)

        for _ in 0..<50 { await Task.yield() }        // let the detached membership task finish…
        #expect(composer.playlistMembership == nil)   // …its result is discarded (stale context)
    }

    // MARK: N10 — playlist enumeration uses the options as they were when it started

    @Test func enqueuePlaylistsSnapshotsOptionsBeforeAwait() async throws {
        let (manager, fake, container) = try makeManager()
        let composer = Composer()
        composer.kind = .video
        composer.quality = .p1080
        fake.stubPlaylist = try oneEntryPlaylist()
        fake.onFetchPlaylist = { composer.quality = .p480 }   // user lowers quality during enumeration
        await composer.enqueuePlaylists(["https://www.youtube.com/@Chan"], using: manager, destination: Self.tmp)
        let job = try container.mainContext.fetch(FetchDescriptor<DownloadJob>()).first
        #expect(job?.qualityHeight == 1080)   // N10: snapshot quality, not the 480 set mid-fetch
    }

    // MARK: N11 — every batch failure is surfaced, not just the last

    @Test func enqueuePlaylistsSurfacesAllFailures() async throws {
        let (manager, _, container) = try makeManager()
        _ = container
        let composer = Composer()   // stubPlaylist nil ⇒ both fetches throw
        await composer.enqueuePlaylists(["https://www.youtube.com/@Alpha", "https://www.youtube.com/@Beta"],
                                        using: manager, destination: Self.tmp)
        #expect(composer.errorMessage?.contains("@Alpha") == true)
        #expect(composer.errorMessage?.contains("@Beta") == true)
    }

    // MARK: T1 — a stale failure doesn't clobber a composer the user has moved on to

    @Test func enqueuePlaylistsSkipsStaleErrorBanner() async throws {
        let (manager, fake, container) = try makeManager()
        _ = container
        let composer = Composer()   // stubPlaylist nil ⇒ the fetch throws (would set errorMessage)
        // The user edits the field mid-enumeration, bumping the context generation.
        fake.onFetchPlaylist = { composer.urlText = "https://youtu.be/dQw4w9WgXcQ" }
        await composer.enqueuePlaylists(["https://www.youtube.com/@Stale"], using: manager, destination: Self.tmp)
        #expect(composer.errorMessage == nil)   // T1: not surfaced on the superseded context
    }

    @Test func batchPlaylistSuccessEnqueuesVideoEntries() async throws {
        let (manager, fake, container) = try makeManager()
        let composer = Composer()
        fake.stubPlaylist = try YTDLPService.decodePlaylist(from: """
        {"_type":"playlist","title":"L","entries":[
          {"id":"DveYH4fQL4w","title":"V1","url":"https://www.youtube.com/watch?v=DveYH4fQL4w"},
          {"id":"e-j2QHsc8P8","title":"V2","url":"https://www.youtube.com/watch?v=e-j2QHsc8P8"}
        ]}
        """)

        await composer.enqueuePlaylists(["https://www.youtube.com/@Chan"],
                                        using: manager, destination: Self.tmp)
        #expect(composer.errorMessage == nil)
        let count = try container.mainContext.fetchCount(FetchDescriptor<DownloadJob>())
        #expect(count == 2)
    }
}
