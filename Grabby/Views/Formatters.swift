//
//  Formatters.swift
//  Grabby
//
//  Small display helpers for the download UI.
//

import Foundation

nonisolated enum Display {

    static func bytes(_ count: Int?) -> String {
        guard let count else { return "—" }
        return ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Double?) -> String {
        guard let bytesPerSecond, bytesPerSecond > 0 else { return "" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
        return "\(formatted)/s"
    }

    static func eta(_ seconds: Int?) -> String {
        guard let seconds, seconds >= 0 else { return "" }
        let h = seconds / 3600, m = (seconds % 3600) / 60, s = seconds % 60
        if h > 0 { return String(format: String(localized: "%d:%02d:%02d remaining"), h, m, s) }
        return String(format: String(localized: "%d:%02d remaining"), m, s)
    }

    /// `YYYYMMDD` → a friendly date, or the raw string if it doesn't parse.
    static func uploadDate(_ raw: String?) -> String? {
        guard let raw, raw.count == 8 else { return raw }
        let formatter = DateFormatter()
        // Fixed-format parsing must pin a POSIX/Gregorian calendar — otherwise a non-Gregorian system
        // region (Buddhist/Japanese) reads `yyyy` in that calendar and mis-parses the year (Apple QA1480).
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyyMMdd"
        guard let date = formatter.date(from: raw) else { return raw }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    static func viewCount(_ count: Int?) -> String? {
        guard let count else { return nil }
        return count.formatted(.number.notation(.compactName)) + String(localized: " views")
    }
}
