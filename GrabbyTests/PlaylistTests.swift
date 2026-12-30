//
//  PlaylistTests.swift
//  GrabbyTests
//
//  Round 5: playlist/channel detection, flat-playlist decoding, and enumeration arguments.
//

import Foundation
import Testing
@testable import Grabby

struct PlaylistTests {

    // MARK: detection

    @Test func detectsPlaylistAndChannelURLs() {
        #expect(YouTubeURL.playlistID(from: "https://www.youtube.com/playlist?list=PLabc") == "PLabc")
        #expect(YouTubeURL.playlistID(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc") == "PLabc")
        #expect(YouTubeURL.isChannel(from: "https://www.youtube.com/@BlenderOfficial/videos"))
        #expect(YouTubeURL.isChannel(from: "https://www.youtube.com/channel/UC123"))
        #expect(YouTubeURL.isChannel(from: "https://www.youtube.com/c/Blender"))
        #expect(!YouTubeURL.isChannel(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ"))
    }

    @Test func playlistOrChannelExcludesSingleVideoWithList() {
        // A watch?v=…&list=… URL is a single video that merely belongs to a playlist.
        #expect(!YouTubeURL.isPlaylistOrChannel(from: "https://www.youtube.com/watch?v=dQw4w9WgXcQ&list=PLabc"))
        // A bare playlist / channel IS enumerated.
        #expect(YouTubeURL.isPlaylistOrChannel(from: "https://www.youtube.com/playlist?list=PLabc"))
        #expect(YouTubeURL.isPlaylistOrChannel(from: "https://www.youtube.com/@Blender"))
    }

    /// They can only fail, one by one. A video that is really called that has a duration.
    @Test func deletedAndPrivateVideosAreLeftOut() throws {
        let playlist = try YTDLPService.decodePlaylist(from: """
            {"title":"Old","entries":[
              {"id":"aaaaaaaaaaa","title":"[Deleted video]","duration":null},
              {"id":"bbbbbbbbbbb","title":"[Private video]"},
              {"id":"ccccccccccc","title":"[Private video]","duration":60},
              {"id":"ddddddddddd","title":"Live now","duration":null}]}
            """)
        #expect(playlist.entries.map(\.videoID) == ["ccccccccccc", "ddddddddddd"])
    }

    @Test func nonYouTubeListURLIsNotAPlaylist() {
        // L6: playlistID / isPlaylistOrChannel must validate the host, not read ?list= from any URL.
        #expect(YouTubeURL.playlistID(from: "https://vimeo.com/album?list=PLabc") == nil)
        #expect(!YouTubeURL.isPlaylistOrChannel(from: "https://vimeo.com/x?list=PLabc"))
        // The real YouTube playlist URL still resolves.
        #expect(YouTubeURL.playlistID(from: "https://www.youtube.com/playlist?list=PLabc") == "PLabc")
    }

    // MARK: decoding (mirrors real `yt-dlp --flat-playlist -J`)

    @Test func decodesFlatPlaylist() throws {
        let json = """
        {
          "_type": "playlist",
          "id": "PLabc",
          "title": "My List",
          "channel": "Chan",
          "webpage_url": "https://www.youtube.com/playlist?list=PLabc",
          "entries": [
            {"_type":"url","id":"DveYH4fQL4w","title":"Vid 1","url":"https://www.youtube.com/watch?v=DveYH4fQL4w","duration":1000.0,"ie_key":"Youtube"},
            {"_type":"url","id":"aaaaaaaaaaa","title":"Vid 2","url":null,"duration":null}
          ]
        }
        """
        let playlist = try YTDLPService.decodePlaylist(from: json)
        #expect(playlist.title == "My List")
        #expect(playlist.count == 2)
        #expect(playlist.entries[0].id == "DveYH4fQL4w")
        #expect(playlist.entries[0].watchURL == "https://www.youtube.com/watch?v=DveYH4fQL4w")
        // Entry without an explicit url falls back to a watch URL built from the id.
        #expect(playlist.entries[1].watchURL == "https://www.youtube.com/watch?v=aaaaaaaaaaa")
    }

    @Test func channelRootGetsVideosTab() {
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender")
                == "https://www.youtube.com/@Blender/videos")
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/channel/UC123")
                == "https://www.youtube.com/channel/UC123/videos")
        // Already a tab → unchanged.
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender/videos")
                == "https://www.youtube.com/@Blender/videos")
        // Not a channel → unchanged.
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/playlist?list=PLabc")
                == "https://www.youtube.com/playlist?list=PLabc")
    }

    @Test func channelVideosURLPreservesTrackingQuery() {
        // The Share button emits `?si=…`. `/videos` must go on the path, NOT swallow the query.
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender?si=AbCdEf")
                == "https://www.youtube.com/@Blender/videos?si=AbCdEf")
        // A trailing slash before the query collapses correctly too.
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/channel/UC123/?si=x")
                == "https://www.youtube.com/channel/UC123/videos?si=x")
    }

    @Test func nonVideoChannelTabsRedirectToVideos() {
        // N8: /playlists, /featured, /community, /live aren't video listings — redirect to /videos so
        // enumeration returns actual videos instead of sub-playlists/posts (which get filtered to 0).
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender/playlists")
                == "https://www.youtube.com/@Blender/videos")
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender/featured")
                == "https://www.youtube.com/@Blender/videos")
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/channel/UC123/community")
                == "https://www.youtube.com/channel/UC123/videos")
        // /streams and /shorts DO list videos directly → unchanged.
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender/streams")
                == "https://www.youtube.com/@Blender/streams")
        #expect(YouTubeURL.channelVideosURL(from: "https://www.youtube.com/@Blender/shorts")
                == "https://www.youtube.com/@Blender/shorts")
    }

    @Test func channelRootURLStripsAnyTab() {
        // ADR-0013: the /videos fallback — the bare channel root (any tab stripped) lets yt-dlp
        // enumerate a channel that has no /videos tab.
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/channel/UC123/videos")
                == "https://www.youtube.com/channel/UC123")
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/@Blender/streams")
                == "https://www.youtube.com/@Blender")
        // The legacy /c/ and /user/ identifier forms (2 path segments) strip their tab too.
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/c/SomeName/videos")
                == "https://www.youtube.com/c/SomeName")
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/user/SomeName/shorts")
                == "https://www.youtube.com/user/SomeName")
        // Already a bare root → unchanged.
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/channel/UC123")
                == "https://www.youtube.com/channel/UC123")
        // A tracking query is preserved (root rebuilt via URLComponents.path).
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/@Blender/videos?si=AbCdEf")
                == "https://www.youtube.com/@Blender?si=AbCdEf")
        // Non-channel URL → returned unchanged (no spurious "root").
        #expect(YouTubeURL.channelRootURL(from: "https://www.youtube.com/playlist?list=PLabc")
                == "https://www.youtube.com/playlist?list=PLabc")
    }

    @Test func keepsEntryWithUrlButNullId() throws {
        // T6: an entry with id==null but a valid url is downloadable — keep it; drop only the entry
        // with neither id nor url.
        let json = """
        {"_type":"playlist","title":"L","entries":[
          {"id":null,"title":"V","url":"https://youtu.be/realvideo12"},
          {"id":null,"title":"gone"}
        ]}
        """
        let playlist = try YTDLPService.decodePlaylist(from: json)
        #expect(playlist.count == 1)
        #expect(playlist.entries[0].watchURL == "https://youtu.be/realvideo12")
    }

    @Test func decodeCountMatchesEnqueuableEntries() throws {
        // V2: only entries resolving to a real video id are kept, so the preview "Download all (N)"
        // count equals what actually enqueues. A bare-id url is rescued; a videoseries entry is dropped.
        let json = """
        {"_type":"playlist","title":"L","entries":[
          {"id":"DveYH4fQL4w","url":"DveYH4fQL4w"},
          {"id":null,"url":"https://www.youtube.com/watch?v=videoseries"},
          {"id":"aaaaaaaaaaa","url":"https://youtu.be/aaaaaaaaaaa"}
        ]}
        """
        let playlist = try YTDLPService.decodePlaylist(from: json)
        #expect(playlist.count == 2)
        #expect(playlist.entries.allSatisfy { YouTubeURL.videoID(from: $0.watchURL) != nil })
    }

    @Test func downloadAllLabelIsPluralized() throws {
        func playlist(_ n: Int) throws -> PlaylistMetadata {
            let entries = (0..<n).map { i -> String in
                let id = String(format: "vid%08d", i)   // 11-char id so it survives the decode filter
                return "{\"id\":\"\(id)\",\"url\":\"https://youtu.be/\(id)\"}"
            }
            return try YTDLPService.decodePlaylist(from: "{\"entries\":[\(entries.joined(separator: ","))]}")
        }
        #expect(try playlist(1).downloadAllLabel == String(localized: "Download 1 video"))
        #expect(try playlist(5).downloadAllLabel == String(localized: "Download all \(5) videos"))
    }

    @Test func entryDisplayNameNeverShowsRawURL() throws {
        // V7: a titleless, id-less entry must display a video id, never the raw URL.
        let json = """
        {"_type":"playlist","title":"L","entries":[
          {"id":null,"title":null,"url":"https://youtu.be/realvideo12"},
          {"id":"DveYH4fQL4w","title":"Real Title","url":"https://youtu.be/DveYH4fQL4w"}
        ]}
        """
        let playlist = try YTDLPService.decodePlaylist(from: json)
        #expect(playlist.entries[0].displayName == "realvideo12")
        #expect(playlist.entries[1].displayName == "Real Title")
        #expect(playlist.entries.allSatisfy { !$0.displayName.contains("://") })
    }

    @Test func lossyDecodeSkipsUnavailableEntries() throws {
        // A deleted/private video can serialize without a usable id — it must be skipped, not abort
        // enumeration of the whole playlist.
        let json = """
        {"_type":"playlist","title":"L","entries":[
          {"id":"DveYH4fQL4w","title":"ok","url":"https://www.youtube.com/watch?v=DveYH4fQL4w"},
          {"id":null,"title":"deleted"},
          {"title":"no id either"}
        ]}
        """
        let playlist = try YTDLPService.decodePlaylist(from: json)
        #expect(playlist.count == 1)
        #expect(playlist.entries[0].id == "DveYH4fQL4w")
    }

    // MARK: enumeration arguments

    @Test func playlistArgumentsAreFlatCappedAndSafe() {
        let nasty = "https://www.youtube.com/playlist?list=PL`whoami`"
        let args = YTDLPService.playlistArguments(url: nasty)
        #expect(args.last == nasty)                       // I1: url is the single final element
        #expect(args.contains("--flat-playlist"))
        #expect(args.contains("-J"))
        if let i = args.firstIndex(of: "--playlist-end") {
            #expect(args[args.index(after: i)] == "\(Constants.maxPlaylistItems)")
        } else {
            Issue.record("--playlist-end missing")
        }
    }
}
