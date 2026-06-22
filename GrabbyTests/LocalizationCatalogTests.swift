//
//  LocalizationCatalogTests.swift
//  GrabbyTests
//
//  Guardian for the String Catalog (ADR-0017): a translation must never carry MORE printf specifiers
//  than its source key. The code supplies exactly the key's arguments, so an extra %@/%lld in a
//  translation reads a non-existent argument → crash or garbage at format time.
//  Regression: the es/fr/it/pt of "%lld selected" once kept a leftover %@ from a dropped Spanish ternary,
//  which would crash the bulk-selection bar in those locales.
//
//  Reads the SOURCE .xcstrings (via #filePath) so it covers ALL bundled languages at once — runtime
//  String(localized:) can only resolve the active locale's table.
//

import Foundation
import Testing

struct LocalizationCatalogTests {

    /// Counts argument-consuming printf specifiers (`%@`, `%lld`, `%02d`, `%f`…), ignoring escaped `%%`.
    private func specifierCount(_ s: String) throws -> Int {
        let regex = try Regex(#"%[-+ 0#]*[0-9]*(?:\.[0-9]+)?(?:hh|ll|h|l|q|L|z|t|j)?[@diouxXeEfFgGaAcspn%]"#)
        return s.matches(of: regex).filter { !$0.0.hasSuffix("%") }.count   // drop %% (literal percent)
    }

    private func catalogURL() -> URL {
        URL(filePath: #filePath)
            .deletingLastPathComponent()        // GrabbyTests/
            .deletingLastPathComponent()        // repo root
            .appending(path: "Grabby/Localizable.xcstrings")
    }

    @Test func noTranslationOverReadsFormatArguments() throws {
        let data = try Data(contentsOf: catalogURL())
        let json = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        let strings = try #require(json?["strings"] as? [String: Any])

        var offenders: [String] = []
        for (key, raw) in strings {
            let keyCount = try specifierCount(key)
            let locs = (raw as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            for (lang, locRaw) in locs {
                guard let value = ((locRaw as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                else { continue }
                if try specifierCount(value) > keyCount {
                    offenders.append("\(lang) “\(key)” → “\(value)”")
                }
            }
        }
        #expect(offenders.isEmpty, "Translations over-read format args (crash risk): \(offenders)")
    }
}
