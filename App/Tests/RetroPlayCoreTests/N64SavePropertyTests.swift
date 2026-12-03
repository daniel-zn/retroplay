// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Loose N64 saves (.eep, .mpk, .sra, .fla) merged into the core's one combined save (37beb24),
/// checked for any contents, any mix of parts and either byte order.
final class N64SavePropertyTests: XCTestCase {
    private typealias Save = N64CombinedSave

    private func formattedPak(_ g: inout PropertyGenerator) -> Data {
        var pak = [UInt8](Save.formattedPak(serial: (0..<6).map { _ in UInt32.random(in: .min ... .max, using: &g) }))
        // Notes past the index pages: whatever the game wrote.
        for i in 0x300..<pak.count where g.bool(0.1) { pak[i] = g.byte() }
        return Data(pak)
    }

    private func part(_ region: Save.Region, _ g: inout PropertyGenerator) -> Save.Part {
        switch region {
        case .eeprom: Save.Part(region: region, bytes: Data(g.bytes(g.bool() ? 0x200 : 0x800)))
        case .controllerPak: Save.Part(region: region, bytes: formattedPak(&g))
        default: Save.Part(region: region, bytes: Data(g.bytes(region.length)))
        }
    }

    private static let regions: [Save.Region] = [.eeprom, .controllerPak(1), .controllerPak(2), .controllerPak(3),
                                                 .controllerPak(4), .sram, .flashRAM]

    /// Merging any parts over any combined save writes each part into its own region and leaves every other byte as it was (a short EEPROM leaves the rest of its region).
    func testMergeWritesOnlyItsRegions() {
        forAll(count: 60) { g in
            let existing = Data(g.bytes(Save.size))
            let parts = g.subset(Self.regions).map { part($0, &g) }
            let merged = Save.merge(g.shuffled(parts), into: existing)
            XCTAssertEqual(merged.count, Save.size)
            var expected = existing
            for part in parts {
                expected.replaceSubrange(part.region.offset..<part.region.offset + part.bytes.count, with: part.bytes)
            }
            XCTAssertEqual(merged, expected, "parts \(parts.map(\.region.title))")
        }
    }

    /// The regions tile the combined save in the core's order: each starts where the one before it ends, from 0 to the whole size.
    func testRegionsTileTheCombinedSave() {
        var end = 0
        for region in Self.regions.sorted() {
            XCTAssertEqual(region.offset, end, region.title)
            end = region.offset + region.length
        }
        XCTAssertEqual(end, Save.size)
    }

    /// Swapping 32-bit words twice gives back any bytes, and keeps their length.
    func testSwappingWordsTwiceIsNoChange() {
        forAll { g in
            let data = Data(g.bytes(g.int(0...64)))
            XCTAssertEqual(Save.swappingWords(data).count, data.count)
            XCTAssertEqual(Save.swappingWords(Save.swappingWords(data)), data)
        }
    }

    /// Any formatted Controller Pak is read into the core's order whichever byte order the file keeps it in, and pak files named "…_2", " 3" or "-4" go to that pak, the title before it.
    func testAPakIsReadInEitherByteOrder() throws {
        try forAll(count: 60) { g in
            let pak = formattedPak(&g)
            let title = g.string(1...20, from: "Mario Kart 64 Zelda abc_-")
            let index = g.int(1...4)
            let name = title + g.pick([" ", "_", "-"]) + String(index)
            let stored = g.bool() ? pak : Save.swappingWords(pak)
            let parts = try Save.parts(extension: g.pick(["mpk", "MPK"]), data: stored, name: name, folders: [])
            XCTAssertEqual(parts, [Save.Part(region: .controllerPak(index), bytes: pak)])
            XCTAssertEqual(Save.pakTitle(fromName: name), title)
        }
    }

    /// A four-pak file gives exactly its formatted slots, each in the core's order, and a file with none formatted is refused.
    func testAFourPakFileGivesItsFormattedSlots() {
        forAll(count: 40) { g in
            var file = Data()
            var expected: [Save.Part] = []
            for index in 1...Save.pakCount {
                if g.bool() {
                    let pak = formattedPak(&g)
                    file += g.bool() ? pak : Save.swappingWords(pak)
                    expected.append(Save.Part(region: .controllerPak(index), bytes: pak))
                } else {
                    file += Data(count: Save.pakSize)
                }
            }
            do {
                let parts = try Save.parts(extension: "mpk", data: file, name: "Game", folders: [])
                XCTAssertEqual(parts, expected)
            } catch {
                XCTAssertTrue(expected.isEmpty, "\(error)")
                XCTAssertEqual(error as? Save.ImportError, .notAControllerPak)
            }
        }
    }

    /// SRAM and FlashRAM keep the emulator's order (saying it was assumed) unless a folder above names a flash cart, in any case, when their words are swapped.
    func testSRAMAndFlashFollowTheirFolder() throws {
        try forAll(count: 40) { g in
            let ext = g.pick(["sra", "fla"])
            let region: Save.Region = ext == "sra" ? .sram : .flashRAM
            let data = Data(g.bytes(region.length))
            let cart = g.bool()
            var folders = g.subset(["saves", "N64", "Backups"])
            if cart {
                let hint = g.pick(Save.flashCartFolderHints)
                folders.insert(g.bool() ? hint.uppercased() : "My \(hint) card", at: g.int(0...folders.count))
            }
            let parts = try Save.parts(extension: ext, data: data, name: "Game", folders: folders)
            XCTAssertEqual(parts, cart ? [Save.Part(region: region, bytes: Save.swappingWords(data))]
                                       : [Save.Part(region: region, bytes: data, note: Save.assumedOrderNote)])
        }
    }

    /// A loose file of any size but its own is refused, never merged as a part.
    func testWrongSizesAreRefused() throws {
        // In a fixed order, so a seed draws the same case on every run.
        let sizes: [(ext: String, sizes: [Int])] = [("eep", [0x200, 0x800]), ("mpk", [Save.pakSize, Save.pakCount * Save.pakSize]),
                                                    ("sra", [Save.sramSize]), ("fla", [Save.flashSize])]
        try forAll { g in
            let (ext, right) = g.pick(sizes)
            var count = g.bool() ? g.int(0...0x30000) : g.pick(right) + g.pick([-4, -1, 1, 4])
            if right.contains(count) { count += 1 }
            XCTAssertThrowsError(try Save.parts(extension: ext, data: Data(count: max(count, 0)), name: "Game", folders: []),
                                 "\(ext) of \(count) bytes")
        }
    }
}
