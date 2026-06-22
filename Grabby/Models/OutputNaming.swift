//
//  OutputNaming.swift
//  Grabby
//
//  Builds yt-dlp's `-o` output template and mirrors its byte-limited title truncation.
//  The byte limit (`Constants.outputFilenameMaxTitleBytes`) keeps filenames under the APFS 255-byte
//  cap — see docs/invariantes.md (Tabla 2) and ADR-0001.
//

import Foundation

/// User-selectable filename layout (the "plantilla de nombre" setting). The title field is always
/// byte-limited; only the surrounding layout changes, so users can't produce an invalid template.
nonisolated enum FilenameScheme: String, CaseIterable, Codable, Sendable, Identifiable {
    case titleAndId
    case titleOnly
    case titleAndDate

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .titleAndId: return String(localized: "Title [id]")
        case .titleOnly: return String(localized: "Title")
        case .titleAndDate: return String(localized: "Title (date)")
        }
    }

    /// The part of the template before `.%(ext)s`, with the title field carrying the byte limit.
    func titleComponent(maxTitleBytes: Int) -> String {
        let title = "%(title).\(maxTitleBytes)B"
        switch self {
        case .titleAndId: return "\(title) [%(id)s]"
        case .titleOnly: return title
        case .titleAndDate: return "\(title) (%(upload_date>%Y-%m-%d)s)"
        }
    }
}

nonisolated enum OutputNaming {

    /// The RELATIVE `-o` template (filename only, no directory), with the chosen `scheme` and the title
    /// truncated to `maxTitleBytes` UTF-8 bytes via the `.NB` modifier. Used with `-P home:<dir>` (the
    /// destination is passed there, %-escaped, by `YTDLPService.downloadArguments`) because yt-dlp
    /// IGNORES `--paths` when the `-o` template is an absolute path (ADR-0016). The title/id/date fields
    /// are intentional template syntax. e.g. `%(title).200B [%(id)s].%(ext)s`.
    static func filenameTemplate(
        scheme: FilenameScheme = .titleAndId,
        maxTitleBytes: Int = Constants.outputFilenameMaxTitleBytes
    ) -> String {
        "\(scheme.titleComponent(maxTitleBytes: maxTitleBytes)).%(ext)s"
    }

    /// Truncate `string` to at most `maxBytes` UTF-8 bytes **without splitting a character** —
    /// mirrors yt-dlp's `.NB` modifier. Used to predict/validate output names. For pure ASCII this
    /// equals a character truncation; for multibyte text it does not (the boundary guardian relies
    /// on that distinction).
    static func byteTruncated(
        _ string: String,
        maxBytes: Int = Constants.outputFilenameMaxTitleBytes
    ) -> String {
        guard string.utf8.count > maxBytes else { return string }
        var result = ""
        var used = 0
        for character in string {
            let width = String(character).utf8.count
            if used + width > maxBytes { break }
            result.append(character)
            used += width
        }
        return result
    }
}
