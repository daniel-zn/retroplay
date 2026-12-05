// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Save import, checked over generated folder layouts rather than the few real ones the
/// regression tests copy: every save is found wherever it sits, also when folders list empty
/// (an SMB share) and are read from their zipped copy, and nothing is dropped silently at a
/// limit. PARAM.SFO is read from any bytes without reading past them.
final class SaveImportPropertyTests: SaveImportTestCase {
    // MARK: Generated layouts

    private struct Expected: Hashable {
        let displayPath: String
        let kind: String
        let depth: Int
    }

    private struct Layout {
        let pick: URL
        var expected: [Expected] = []
        var folders: [String] = []
        var entries = 0
    }

    private static let nameAlphabet = "abcdefghijklmnopqrstuvwxyz0123456789 -_()éüß漢"
    private static let otherExtensions = ["txt", "png", "iso", "gba", "zip", "7z", "state", "state1", "ppst", "ss0", "json"]
    /// Sorted: a set's order changes from run to run, and a seed must draw the same case.
    private static let batteryExtensions = SaveFormat.batteryExtensions.sorted()
    private static let productIDs = ["ULUS10041", "UCUS98648", "NPJH50001", "ULES00151", "UCJS10001"]

    private func makeLayout(_ g: inout PropertyGenerator) throws -> Layout {
        var counter = 0
        func unique(_ base: String) -> String { counter += 1; return "z\(base)\(counter)" }
        var layout = Layout(pick: root.appendingPathComponent(unique("Pick"), isDirectory: true))
        try fm.createDirectory(at: layout.pick, withIntermediateDirectories: true)

        func fill(_ folder: URL, path: [String], depth: Int) throws {
            layout.folders.append(folder.lastPathComponent)
            var taken = Set<String>()
            func free(_ name: String) -> Bool { taken.insert(name.lowercased()).inserted }
            for _ in 0..<g.int(0...5) {
                layout.entries += 1
                switch g.int(0...9) {
                case 0...1 where depth < 4:
                    let name = unique(g.string(0...8, from: Self.nameAlphabet))
                    let sub = folder.appendingPathComponent(name, isDirectory: true)
                    try fm.createDirectory(at: sub, withIntermediateDirectories: false)
                    try fill(sub, path: path + [name], depth: depth + 1)
                case 2...4:
                    let ext = g.pick(Self.batteryExtensions)
                    let name = g.string(1...12, from: Self.nameAlphabet) + "." + (g.bool() ? ext : ext.uppercased())
                    guard free(name) else { continue }
                    let size = g.int(1...700)
                    try Data(g.bytes(size)).write(to: folder.appendingPathComponent(name))
                    layout.expected.append(Expected(displayPath: (path + [name]).joined(separator: "/"), kind: "file \(ext.lowercased()) \(size)", depth: depth))
                case 5:
                    let name = g.string(1...12, from: Self.nameAlphabet) + "." + g.pick(Self.otherExtensions)
                    guard free(name) else { continue }
                    try Data(g.bytes(g.int(0...64))).write(to: folder.appendingPathComponent(name))
                case 6:
                    let name = "." + g.string(1...8, from: Self.nameAlphabet) + ".sav"
                    guard free(name) else { continue }
                    try Data(g.bytes(16)).write(to: folder.appendingPathComponent(name))
                case 7...8:
                    var name = g.pick(Self.productIDs)
                    if g.bool(0.8) { name += g.string(1...12, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") }
                    let hasParam = g.bool(0.85)
                    if hasParam, g.bool(0.3) { name = String(name.map { g.bool() ? Character($0.lowercased()) : $0 }) }
                    guard free(name) else { continue }
                    let slot = folder.appendingPathComponent(name, isDirectory: true)
                    try fm.createDirectory(at: slot, withIntermediateDirectories: false)
                    layout.folders.append(name)
                    if hasParam {
                        try Data("\0PSF synthetic".utf8).write(to: slot.appendingPathComponent(g.bool() ? "PARAM.SFO" : "param.sfo"))
                        layout.expected.append(Expected(displayPath: (path + [name]).joined(separator: "/"), kind: "psp \(name)", depth: depth + 1))
                    }
                    try Data(g.bytes(g.int(1...300))).write(to: slot.appendingPathComponent("DATA.BIN"))
                    try Data(g.bytes(32)).write(to: slot.appendingPathComponent("SLOT.SAV"))
                    layout.entries += 3
                default:
                    let name = unique(g.string(0...6, from: Self.nameAlphabet))
                    try fm.createDirectory(at: folder.appendingPathComponent(name, isDirectory: true), withIntermediateDirectories: false)
                }
            }
        }
        try fill(layout.pick, path: [layout.pick.lastPathComponent], depth: 0)
        return layout
    }

    private func found(_ result: SaveScanResult) -> [Expected] {
        result.candidates.map { candidate in
            let kind = switch candidate.kind {
            case .file(let ext, let size): "file \(ext) \(size)"
            case .pspFolder(let name): "psp \(name)"
            }
            return Expected(displayPath: candidate.displayPath, kind: kind, depth: 0)
        }
    }

    private func describe(_ items: [Expected]) -> Set<String> { Set(items.map { "\($0.displayPath) | \($0.kind)" }) }

    /// In any folder layout the scan finds every battery save and every PSP slot (any case), each once, and nothing else.
    func testScanFindsEverySaveInAnyFolderLayout() throws {
        try forAll(count: 60) { g in
            let layout = try makeLayout(&g)
            defer { try? fm.removeItem(at: layout.pick) }
            let result = SaveFolderScanner.scan([layout.pick])
            XCTAssertFalse(result.truncated)
            XCTAssertEqual(describe(found(result)), describe(layout.expected))
            XCTAssertEqual(result.candidates.count, layout.expected.count, "a save found twice")
            for candidate in result.candidates {
                XCTAssertTrue(candidate.url.standardizedFileURL.path.hasPrefix(layout.pick.standardizedFileURL.path + "/"),
                              "\(candidate.url.path) is outside the pick")
            }
        }
    }

    /// Whichever folders iOS lists as empty (an SMB share), each is read from its zipped copy and the scan finds the same saves.
    func testFoldersListedEmptyAreReadFromTheirZippedCopy() throws {
        try forAll(count: 20) { g in
            let layout = try makeLayout(&g)
            defer { try? fm.removeItem(at: layout.pick) }
            let empty = Set(g.subset(layout.folders))
            FolderWalk.bulkListing = { empty.contains($0.lastPathComponent) ? [] : nil }
            defer { FolderWalk.bulkListing = nil; FolderSnapshot.removeAll() }
            let result = SaveFolderScanner.scan([layout.pick])
            XCTAssertEqual(describe(found(result)), describe(layout.expected), "listed empty: \(empty.sorted())")
            XCTAssertFalse(result.skipped.contains { $0.reason.hasPrefix("Couldn't read") }, "\(result.skipped)")
        }
    }

    /// Under any depth, entry and save limits a save is either found or the scan says it stopped at a limit: never dropped silently.
    func testNoSaveIsMissedSilentlyUnderAnyLimits() throws {
        try forAll(count: 60) { g in
            let layout = try makeLayout(&g)
            defer { try? fm.removeItem(at: layout.pick) }
            let limits = SaveScanLimits(maxDepth: g.int(1...5), maxEntries: g.int(1...max(1, layout.entries + 8)), maxCandidates: g.int(1...12))
            let result = SaveFolderScanner.scan([layout.pick], limits: limits)
            let got = describe(found(result))
            let extra = got.subtracting(describe(layout.expected))
            XCTAssertTrue(extra.isEmpty, "unexpected \(extra) under \(limits) (truncated=\(result.truncated))")
            if got != describe(layout.expected) {
                XCTAssertTrue(result.truncated, "missed \(describe(layout.expected).subtracting(got)) under \(limits)")
            }
            if limits.maxEntries > layout.entries + 1, limits.maxCandidates >= layout.expected.count {
                for save in layout.expected where save.depth < limits.maxDepth {
                    XCTAssertTrue(got.contains("\(save.displayPath) | \(save.kind)"), "\(save.displayPath) under \(limits)")
                }
            }
        }
    }

    /// Any real save name after a game's product ID, in any case, belongs to that game, and to no other game.
    func testASlotBelongsToItsGameInAnyCase() {
        forAll { g in
            let id = g.pick(Self.productIDs)
            let other = g.pick(Self.productIDs.filter { $0 != id })
            var folder = id + g.string(0...23, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
            folder = String(folder.map { g.bool() ? Character($0.lowercased()) : $0 })
            XCTAssertTrue(SaveGameImporter.pspSaveFolder(folder, belongsTo: id), folder)
            XCTAssertTrue(SaveGameImporter.pspSaveFolder(folder, belongsTo: id.lowercased()), folder)
            XCTAssertFalse(SaveGameImporter.pspSaveFolder(folder, belongsTo: other), "\(folder) for \(other)")
        }
    }

    /// A PARAM.SFO naming any valid product ID, written in any case with or without its hyphen, gives that ID upper-case without hyphen.
    func testParamSFOGivesTheProductIDItNames() {
        forAll { g in
            let letters = g.pick(["UL", "UC", "NP", "EP"]) + g.string(2...2, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            let digits = g.string(5...5, from: "0123456789")
            var written = letters + (g.bool() ? "-" : "") + digits
            if g.bool() { written = written.lowercased() }
            XCTAssertEqual(PSPParamSFO.discID(from: DiscImageFixtures.makeParamSFO(discID: written)), letters + digits)
        }
    }

    /// Any bytes (cut short, corrupted anywhere, or noise) parse without crashing and give either nil or a valid product ID.
    func testParamSFOSurvivesAnyBytes() {
        forAll(count: 500) { g in
            var bytes = [UInt8](DiscImageFixtures.makeParamSFO(discID: g.pick(Self.productIDs)))
            switch g.int(0...3) {
            case 0: bytes = g.bytes(g.int(0...200))
            case 1: bytes = Array(bytes.prefix(g.int(0...bytes.count)))
            default:
                for _ in 0..<g.int(1...8) where !bytes.isEmpty {
                    bytes[g.int(0..<bytes.count)] = g.bool() ? g.byte() : 0xFF
                }
            }
            let data = Data(bytes)
            if let id = PSPParamSFO.discID(from: data) { XCTAssertTrue(SaveGameImporter.isValidPSPGameID(id), id) }
            _ = PSPParamSFO.title(from: data)
        }
    }
}
