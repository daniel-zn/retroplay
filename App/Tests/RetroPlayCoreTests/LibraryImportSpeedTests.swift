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
        let index = LibraryStore.DuplicateIndex(library.map { .init(url: $0) })

        for pick in picks {
            XCTAssertFalse(index.contains(pick))
        }
        XCTAssertEqual(index.fingerprintReads, 200)
    }

    /// DuplicateIndex ignores same-name-different-bytes files, flags true byte matches under any name, and tracks files added mid-batch (invariant F12).
    func testDuplicateCheckFindsContentMatchesAndIgnoresNameOnlyMatches() throws {
        let library = try sameSizeFiles("lib", count: 3)
        let index = LibraryStore.DuplicateIndex(library.map { .init(url: $0) })

        let sameNameDifferentBytesDir = root.appendingPathComponent("same-name", isDirectory: true)
        try fm.createDirectory(at: sameNameDifferentBytesDir, withIntermediateDirectories: true)
        let sameNameDifferentBytes = sameNameDifferentBytesDir.appendingPathComponent(library[0].lastPathComponent)
        let originalSize = try Data(contentsOf: library[0]).count
        try Data(repeating: 0xAB, count: originalSize).write(to: sameNameDifferentBytes)
        XCTAssertFalse(index.contains(sameNameDifferentBytes))

        let renamed = root.appendingPathComponent("Renamed.gba")
        try fm.copyItem(at: library[1], to: renamed)
        XCTAssertTrue(index.contains(renamed))
        XCTAssertTrue(index.contains(library[2]))

        let fresh = try sameSizeFiles("fresh", count: 2)
        XCTAssertFalse(index.contains(fresh[0]))
        index.add(.init(url: fresh[0]))
        let again = root.appendingPathComponent("Again.gba")
        try fm.copyItem(at: fresh[0], to: again)
        XCTAssertTrue(index.contains(again))
    }

    /// Discs larger than 64 MB use the sampled head/middle/tail fingerprint without full byte comparison while still distinguishing edits inside sampled windows (invariant F12).
    func testDuplicateCheckUsesSampledHashAbove64MB() throws {
        let discSize: UInt64 = 65 << 20
        let window: UInt64 = 64 * 1024
        let middleOffset = (discSize - window) / 2

        func makeSparseDisc(named name: String, patchAt offset: UInt64? = nil, byte: UInt8 = 0xAA) throws -> URL {
            let url = root.appendingPathComponent(name)
            fm.createFile(atPath: url.path, contents: nil)
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.truncate(atOffset: discSize)
            try handle.seek(toOffset: 0)
            try handle.write(contentsOf: Data("DISC-HEAD".utf8))
            try handle.seek(toOffset: middleOffset)
            try handle.write(contentsOf: Data("DISC-MID".utf8))
            try handle.seek(toOffset: discSize - 16)
            try handle.write(contentsOf: Data("DISC-TAIL".utf8))
            if let offset {
                try handle.seek(toOffset: offset)
                try handle.write(contentsOf: Data([byte]))
            }
            return url
        }

        let base = try makeSparseDisc(named: "Base.iso")
        let unsampledPatch = try makeSparseDisc(named: "UnsampledPatch.iso", patchAt: 128 * 1024, byte: 0xCC)
        let middlePatch = try makeSparseDisc(named: "MiddlePatch.iso", patchAt: middleOffset + 32, byte: 0xDD)

        let index = LibraryStore.DuplicateIndex([.init(url: base)])
        XCTAssertTrue(index.contains(unsampledPatch), "Files over 64 MB stay on the sampled hash")
        XCTAssertFalse(index.contains(middlePatch), "Difference in the middle 64 KB window must not match")
    }

    /// Benchmark: the duplicate check for a 50-file batch against a 200-file library.
    func testDuplicateCheckSpeed() throws {
        let library = try sameSizeFiles("lib", count: 200)
        let picks = try sameSizeFiles("new", count: 50)
        let existing = library.map { LibraryStore.ExistingFile(url: $0) }
        measure {
            let index = LibraryStore.DuplicateIndex(existing)
            for pick in picks { _ = index.contains(pick) }
        }
    }
}
