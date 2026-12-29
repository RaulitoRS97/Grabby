//
//  BinaryLocatorTests.swift
//  GrabbyTests
//
//  The child environment must keep Python's bytecode OUT of the app bundle: writing it next to the
//  sources modifies sealed resources and invalidates the notarized app's signature (ADR-0015).
//

import Foundation
import Testing
@testable import Grabby

struct BinaryLocatorTests {

    @Test func pythonBytecodeIsWrittenOutsideTheBundle() throws {
        let bundle = URL(fileURLWithPath: "/Applications/Grabby.app/Contents/Resources/bin")
        let locator = BinaryLocator(bundleBinDirectory: bundle, overrideDirectory: URL(fileURLWithPath: "/nowhere"),
                                    devBinDirectory: nil)
        let environment = locator.childEnvironment(base: ["PATH": "/usr/bin"])
        let cache = try #require(environment["PYTHONPYCACHEPREFIX"])
        #expect(cache.hasPrefix(URL.cachesDirectory.path(percentEncoded: false)))
        #expect(!cache.contains(".app/"))
        #expect(environment["PATH"]?.contains(bundle.path) == true)
    }
}
