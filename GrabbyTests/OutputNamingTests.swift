//
//  OutputNamingTests.swift
//  GrabbyTests
//
//  Guardian for `outputFilenameMaxTitleBytes` — byte-aware truncation boundary and constant binding.
//  See CLAUDE.md test index and docs/invariantes.md (Tabla 2).
//

import Foundation
import Testing
@testable import Grabby

struct OutputNamingTests {

    // MARK: boundary — a 201-byte title truncates to 200 bytes.

    @Test func asciiTitleTruncatesAtTwoHundredBytes() {
        let title = String(repeating: "a", count: 201)
        let truncated = OutputNaming.byteTruncated(title)
        #expect(truncated.utf8.count == 200)
    }

    @Test func titleAtTheLimitIsUntouched() {
        let title = String(repeating: "a", count: 200)
        #expect(OutputNaming.byteTruncated(title) == title)
    }

    /// Sabotage detector: truncating by *characters* instead of *bytes* would keep 200 multibyte
    /// characters (= 400 bytes). Byte truncation keeps 100 characters (= 200 bytes) and never splits
    /// one. Reverting `byteTruncated` to `String(prefix:)` makes this test fail.
    @Test func multibyteTitleTruncatesByBytesNotCharacters() {
        let title = String(repeating: "ñ", count: 101)   // 202 bytes
        let truncated = OutputNaming.byteTruncated(title)
        #expect(truncated.utf8.count == 200)
        #expect(truncated.count == 100)
        #expect(title.hasPrefix(truncated))              // never split a character
    }

    // MARK: binding — the (relative) output template reads the constant, not a re-inlined literal.
    // (N7 %-escaping of the destination now lives in YTDLPService.downloadArguments' `-P home:` and is
    // pinned by YTDLPArgumentsTests.homePathEscapesPercentForTemplateSafety, since `-o` is now relative.)

    @Test func filenameTemplateUsesTheConstant() {
        let template = OutputNaming.filenameTemplate()
        #expect(template.contains(".\(Constants.outputFilenameMaxTitleBytes)B"))
        #expect(template.contains("%(id)s"))
        #expect(template.contains("%(ext)s"))
        #expect(!template.hasPrefix("/"))   // relative — an absolute -o would make yt-dlp ignore --paths
    }

    @Test func filenameTemplateByteLimitIsParameterized() {
        // A different limit produces a different template — proves the value is read, not hardcoded.
        #expect(OutputNaming.filenameTemplate(maxTitleBytes: 123).contains(".123B"))
    }
}
