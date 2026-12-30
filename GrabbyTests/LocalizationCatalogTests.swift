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

    /// Which argument each printf specifier reads, and as what: `%2$@` is `[2: "@"]`. Without a number they go in
    /// order, and an escaped `%%` reads none.
    private func arguments(_ s: String) throws -> [Int: String] {
        let regex = try Regex(#"%(?:([0-9]+)\$)?[-+ 0#]*[0-9]*(?:\.[0-9]+)?((?:hh|ll|h|l|q|L|z|t|j)?[@diouxXeEfFgGaAcspn%])"#)
        var result: [Int: String] = [:], next = 1
        for match in s.matches(of: regex) {
            guard let type = match.output[2].substring, type != "%" else { continue }
            let position = match.output[1].substring.flatMap { Int($0) }
            result[position ?? next] = String(type)
            if position == nil { next += 1 }
        }
        return result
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
            let expected = try arguments(key)
            let locs = (raw as? [String: Any])?["localizations"] as? [String: Any] ?? [:]
            for (lang, locRaw) in locs {
                guard let value = ((locRaw as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
                else { continue }
                if try arguments(value).contains(where: { expected[$0.key] != $0.value }) {
                    offenders.append("\(lang) “\(key)” → “\(value)”")
                }
            }
        }
        #expect(offenders.isEmpty, "Translations over-read format args (crash risk): \(offenders)")
    }
}
