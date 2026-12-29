//
//  YTDLPVersion.swift
//  Grabby
//
//  The version of a yt-dlp zipapp, read from the file without running it: a launch takes about half a
//  second, and `BinaryLocator` needs the answer every time it picks which copy to use (ADR-0006).
//

import Foundation

nonisolated struct YTDLPVersion: Comparable, Sendable {
    /// `2026.12.12`, or `2026.12.12.232813` for a nightly.
    let components: [Int]

    init?(_ string: String) {
        let parts = string.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        guard parts.count >= 3, !parts.contains(nil) else { return nil }
        components = parts.compactMap(\.self)
    }

    /// nil when the file isn't a zipapp or doesn't declare its version where yt-dlp does.
    init?(zipApp url: URL) {
        guard let archive = try? Data(contentsOf: url, options: .mappedIfSafe),
              let module = Self.entry("yt_dlp/version.py", in: archive),
              let line = String(decoding: module, as: UTF8.self)
                .split(whereSeparator: \.isNewline).first(where: { $0.hasPrefix("__version__") }),
              let value = line.split(whereSeparator: { "'\"".contains($0) }).dropFirst().first
        else { return nil }
        self.init(String(value))
    }

    static func < (lhs: Self, rhs: Self) -> Bool { lhs.components.lexicographicallyPrecedes(rhs.components) }

    /// Contents of one file of a ZIP that may have something before it (here, the `#!` line). Every read
    /// is bounds-checked: a truncated file gives nil.
    private static func entry(_ name: String, in archive: Data) -> Data? {
        let bytes = [UInt8](archive)
        func number(_ offset: Int, _ size: Int) -> Int? {
            guard offset >= 0, offset + size <= bytes.count else { return nil }
            return (0..<size).reduce(0) { $0 | Int(bytes[offset + $1]) << (8 * $1) }
        }

        // The end record is the last 22 bytes, or a little earlier if the archive has a comment.
        guard bytes.count >= 22,
              let end = stride(from: bytes.count - 22, through: max(0, bytes.count - 22 - 0xFFFF), by: -1)
                .first(where: { number($0, 4) == 0x0605_4B50 }),
              let directorySize = number(end + 12, 4), let directoryOffset = number(end + 16, 4)
        else { return nil }
        // Offsets count from the start of the ZIP, which isn't the start of the file.
        let start = end - directorySize - directoryOffset

        let wanted = Array(name.utf8)
        var header = end - directorySize
        while number(header, 4) == 0x0201_4B50,
              let method = number(header + 10, 2), let size = number(header + 20, 4),
              let nameLength = number(header + 28, 2), let extraLength = number(header + 30, 2),
              let commentLength = number(header + 32, 2), let local = number(header + 42, 4),
              header + 46 + nameLength <= bytes.count {
            if bytes[(header + 46)..<(header + 46 + nameLength)].elementsEqual(wanted) {
                guard number(start + local, 4) == 0x0403_4B50,
                      let localName = number(start + local + 26, 2), let localExtra = number(start + local + 28, 2)
                else { return nil }
                let first = start + local + 30 + localName + localExtra
                guard first + size <= bytes.count else { return nil }
                let content = Data(bytes[first..<(first + size)])
                // 0 = stored; 8 = deflate, which Foundation calls `.zlib`.
                return method == 0 ? content : try? (content as NSData).decompressed(using: .zlib) as Data
            }
            header += 46 + nameLength + extraLength + commentLength
        }
        return nil
    }
}
