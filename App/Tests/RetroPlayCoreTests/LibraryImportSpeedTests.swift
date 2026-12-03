// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// How much disk work an import batch's duplicate check does. Games share a handful of sizes
/// (GBA and DS carts are powers of two), so the check must read each library file's fingerprint
/// at most once per batch, not once per picked file.
final class LibraryImportSpeedTests: XCTestCase {
    private let fm = FileManager.default
    private lazy var root: URL = {
        let url = fm.temporaryDirectory.appendingPathComponent("rp-import-speed-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    /// `count` files of one size, each with its own contents.
    private func sameSizeFiles(_ prefix: String, count: Int) throws -> [URL] {
        let dir = root.appendingPathComponent(prefix, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return try (0..<count).map { index in
            let url = dir.appendingPathComponent("\(prefix) \(index).gba")
            try Data(String(format: "%@-%08d", prefix, index).utf8).write(to: url)
            return url
        }
    }

    /// 50 new picks against 200 library files of the same size: every library file's fingerprint
    /// is read once (200), not once per pick (10,000), and nothing new counts as a duplicate.
    func testDuplicateCheckReadsEachLibraryFingerprintOnce() throws {
        let library = try sameSizeFiles("lib", count: 200)
        let picks = try sameSizeFiles("new", count: 50)
        let index = LibraryStore.DuplicateIndex(library.map { .init(url: $0, name: $0.lastPathComponent) })

        for pick in picks {
            XCTAssertFalse(index.contains(pick, originalName: pick.lastPathComponent))
        }
        XCTAssertEqual(index.fingerprintReads, 200)
    }

    /// The index still finds both kinds of duplicate: same size and name, or same contents
    /// under another name; and a file added mid-batch counts for the picks after it.
    func testDuplicateCheckFindsNameAndContentMatches() throws {
        let library = try sameSizeFiles("lib", count: 3)
        let index = LibraryStore.DuplicateIndex(library.map { .init(url: $0, name: $0.lastPathComponent) })

        let renamed = root.appendingPathComponent("Renamed.gba")
        try fm.copyItem(at: library[1], to: renamed)
        XCTAssertTrue(index.contains(renamed, originalName: "Renamed.gba"))
        XCTAssertTrue(index.contains(library[2], originalName: library[2].lastPathComponent))

        let fresh = try sameSizeFiles("fresh", count: 2)
        XCTAssertFalse(index.contains(fresh[0], originalName: "Fresh.gba"))
        index.add(.init(url: fresh[0], name: "Fresh.gba"))
        let again = root.appendingPathComponent("Again.gba")
        try fm.copyItem(at: fresh[0], to: again)
        XCTAssertTrue(index.contains(again, originalName: "Again.gba"))
    }

    /// Benchmark: the duplicate check for a 50-file batch against a 200-file library.
    func testDuplicateCheckSpeed() throws {
        let library = try sameSizeFiles("lib", count: 200)
        let picks = try sameSizeFiles("new", count: 50)
        let existing = library.map { LibraryStore.ExistingFile(url: $0, name: $0.lastPathComponent) }
        measure {
            let index = LibraryStore.DuplicateIndex(existing)
            for pick in picks { _ = index.contains(pick, originalName: pick.lastPathComponent) }
        }
    }
}
