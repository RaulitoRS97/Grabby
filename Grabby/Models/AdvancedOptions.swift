//
//  AdvancedOptions.swift
//  Grabby
//
//  App-wide yt-dlp options that aren't per-download: a global download speed limit and SponsorBlock
//  segment removal. Applied to every yt-dlp invocation (metadata, playlist, download) via the
//  service's global arguments.
//
//  NOTE: cookies-from-browser ("sign in") was intentionally removed — Grabby never reads the user's
//  browser cookies. `neverEmitsCookiesArgument` guards that it stays gone.
//

import Foundation

/// Builds the global (per-invocation) yt-dlp arguments. Pure + testable. All values come from
/// app settings (numbers, bools) — never raw user text — so invariant I1 is preserved.
nonisolated enum YTDLPGlobalOptions {

    /// Download rate-limit presets in KB/s (0 = unlimited).
    static let rateLimitPresetsKBps = [0, 512, 1024, 2048, 5120, 10240]

    static func displayName(rateLimitKBps: Int) -> String {
        switch rateLimitKBps {
        case 0: return String(localized: "No limit")
        case ..<1024: return "\(rateLimitKBps) KB/s"
        default: return "\(rateLimitKBps / 1024) MB/s"
        }
    }

    static func arguments(
        rateLimitKBps: Int,
        removeSponsorSegments: Bool = false
    ) -> [String] {
        var arguments: [String] = []
        if rateLimitKBps > 0 {
            arguments += ["--limit-rate", "\(rateLimitKBps)K"]
        }
        if removeSponsorSegments {
            // "default" = sponsor + selfpromo + interaction — the segments safe to cut.
            arguments += ["--sponsorblock-remove", "default"]
        }
        return arguments
    }
}
