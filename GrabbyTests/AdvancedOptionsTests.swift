//
//  AdvancedOptionsTests.swift
//  GrabbyTests
//
//  Round 8: app-wide yt-dlp options — speed limit, SponsorBlock, and the cookie-removal guard.
//

import Foundation
import Testing
@testable import Grabby

struct AdvancedOptionsTests {

    @Test func noOptionsProduceNoArguments() {
        #expect(YTDLPGlobalOptions.arguments(rateLimitKBps: 0).isEmpty)
    }

    @Test func rateLimitArgument() {
        #expect(YTDLPGlobalOptions.arguments(rateLimitKBps: 2048) == ["--limit-rate", "2048K"])
    }

    @Test func bothCombined() {
        #expect(YTDLPGlobalOptions.arguments(rateLimitKBps: 1024, removeSponsorSegments: true)
                == ["--limit-rate", "1024K", "--sponsorblock-remove", "default"])
    }

    @Test func sponsorBlockArgument() {
        #expect(YTDLPGlobalOptions.arguments(rateLimitKBps: 0, removeSponsorSegments: true)
                == ["--sponsorblock-remove", "default"])
        #expect(!YTDLPGlobalOptions.arguments(rateLimitKBps: 0, removeSponsorSegments: false)
                .contains("--sponsorblock-remove"))
    }

    /// The cookies-from-browser "sign in" feature was removed for privacy — Grabby must never read a
    /// browser's cookies again. Sabotage: re-add `--cookies-from-browser` → this fails.
    @Test func neverEmitsCookiesArgument() {
        for rate in [0, 1024] {
            for sponsor in [true, false] {
                let args = YTDLPGlobalOptions.arguments(rateLimitKBps: rate, removeSponsorSegments: sponsor)
                #expect(!args.contains("--cookies-from-browser"))
                #expect(!args.contains { $0.contains("cookies") })
            }
        }
    }

    @Test func rateLimitDisplay() {
        #expect(YTDLPGlobalOptions.displayName(rateLimitKBps: 0) == String(localized: "No limit"))
        #expect(YTDLPGlobalOptions.displayName(rateLimitKBps: 512) == "512 KB/s")
        #expect(YTDLPGlobalOptions.displayName(rateLimitKBps: 2048) == "2 MB/s")
    }
}
