//
//  SubtitleLanguage.swift
//  Grabby
//
//  The short list of subtitle languages offered in the UI. yt-dlp accepts any code via --sub-langs;
//  this is just a friendly picker. Shared by FormatPicker and SettingsView.
//

import Foundation

nonisolated struct SubtitleLanguage: Identifiable, Sendable, Hashable {
    let code: String
    let name: String
    var id: String { code }

    static let common: [SubtitleLanguage] = [
        .init(code: "en", name: "English"),
        .init(code: "es", name: "Español"),
        .init(code: "fr", name: "Français"),
        .init(code: "de", name: "Deutsch"),
        .init(code: "pt", name: "Português"),
        .init(code: "it", name: "Italiano"),
        .init(code: "ja", name: "日本語"),
        .init(code: "ko", name: "한국어"),
        .init(code: "ru", name: "Русский"),
        .init(code: "zh", name: "中文"),
    ]
}
