//
//  PlayerClient.swift
//  Grabby
//
//  Which YouTube player yt-dlp impersonates for one run (ADR-0022). Pure + testable.
//

import Foundation

nonisolated enum PlayerClient: Sendable, Equatable {
    /// yt-dlp's own default clients: every quality and codec, but YouTube bot-checks them on a
    /// network it distrusts.
    case standard
    /// YouTube's embedded (iframe) player: still answers on a bot-checked network without signing in,
    /// but only for embeddable videos, only up to 1080p H.264, and only as video+audio in one stream.
    case embedded

    /// Extra yt-dlp arguments selecting this client. Constant strings — never user input (I1).
    var arguments: [String] {
        switch self {
        case .standard: return []
        case .embedded: return ["--extractor-args", "youtube:player_client=web_embedded"]
        }
    }
}
