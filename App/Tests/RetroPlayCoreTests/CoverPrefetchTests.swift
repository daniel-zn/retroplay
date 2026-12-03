// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit
import XCTest
@testable import RetroPlayCore

/// Covers read ahead of time off the main thread: `decodedCover` gives the same picture the
/// library shows, already decoded, and the read-ahead order starts at the cover in view.
final class CoverPrefetchTests: XCTestCase {
    private let fm = FileManager.default
    private lazy var root: URL = {
        let url = fm.temporaryDirectory.appendingPathComponent("rp-cover-prefetch-\(UUID().uuidString)", isDirectory: true)
        try? fm.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }()

    private func jpeg(width: CGFloat = 346, height: CGFloat = 600) -> Data {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format)
            .jpegData(withCompressionQuality: 0.82) {
                UIColor.blue.setFill(); $0.fill(CGRect(x: 0, y: 0, width: width, height: height))
            }
    }

    /// Box art and the player's own picture decode as whole box covers at their stored size;
    /// art from the game file decodes too but is not box art; a game with no cover, or with
    /// the old screenshot marker, has none.
    func testDecodedCoverMatchesWhatTheLibraryShows() throws {
        let store = CoverArtStore(fileManager: fm, documentsDirectoryURL: root)
        let boxArt = UUID(), custom = UUID(), rom = UUID(), none = UUID(), frame = UUID()
        XCTAssertTrue(try store.installBoxArt(jpeg(), forGameID: boxArt))
        XCTAssertTrue(try store.installCustom(jpeg(width: 200, height: 300), forGameID: custom))
        try store.ensureDirectory()
        try jpeg(width: 32, height: 32).write(to: store.coverURL(forGameID: rom))
        try "rom".write(to: store.originURL(forGameID: rom), atomically: true, encoding: .utf8)
        try jpeg().write(to: store.coverURL(forGameID: frame))
        try "frame".write(to: store.originURL(forGameID: frame), atomically: true, encoding: .utf8)

        let box = try XCTUnwrap(store.decodedCover(forGameID: boxArt))
        XCTAssertTrue(box.isBoxArt)
        XCTAssertEqual(box.image.height, 600)
        XCTAssertEqual(Double(box.image.width), 346, accuracy: 1)
        XCTAssertEqual(try XCTUnwrap(store.decodedCover(forGameID: custom)).isBoxArt, true)
        let icon = try XCTUnwrap(store.decodedCover(forGameID: rom))
        XCTAssertFalse(icon.isBoxArt)
        XCTAssertEqual(icon.image.width, 32)
        XCTAssertNil(store.decodedCover(forGameID: none))
        XCTAssertNil(store.decodedCover(forGameID: frame))
    }

    /// The covers next to the one in view come first, the following one before the one before,
    /// and the order stays inside the list at both ends.
    func testPrefetchOrderStartsAtTheCoverInView() {
        XCTAssertEqual(CoverArtStore.prefetchOrder(around: 5, count: 20, reach: 2), [5, 6, 4, 7, 3])
        XCTAssertEqual(CoverArtStore.prefetchOrder(around: 0, count: 20, reach: 3), [0, 1, 2, 3])
        XCTAssertEqual(CoverArtStore.prefetchOrder(around: 19, count: 20, reach: 2), [19, 18, 17])
        XCTAssertEqual(CoverArtStore.prefetchOrder(around: 30, count: 3, reach: 8), [2, 1, 0])
        XCTAssertEqual(CoverArtStore.prefetchOrder(around: 0, count: 0, reach: 4), [])
    }

    /// Benchmark: reading and decoding 24 stored box covers, the work moved off the main thread
    /// (it ran in the middle of a scroll, one cover per new tile).
    func testDecodedCoverSpeed() throws {
        let store = CoverArtStore(fileManager: fm, documentsDirectoryURL: root)
        let ids = (0..<24).map { _ in UUID() }
        for id in ids { XCTAssertTrue(try store.installBoxArt(jpeg(), forGameID: id)) }
        measure {
            for id in ids { XCTAssertNotNil(store.decodedCover(forGameID: id)) }
        }
    }
}
