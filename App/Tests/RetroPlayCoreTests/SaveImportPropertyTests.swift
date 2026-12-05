// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Save import, checked over generated folder layouts rather than the few real ones the
/// regression tests copy: every save is found wherever it sits, also when folders list empty
/// (an SMB share) and are read from their zipped copy, and nothing is dropped silently at a
/// limit. PARAM.SFO is read from any bytes without reading past them.
final class SaveImportPropertyTests: XCTestCase {
    private let fm = FileManager.default
    private var root: URL!

    override func setUpWithError() throws {
        FolderSnapshot.removeAll()
        root = fm.temporaryDirectory.appendingPathComponent("rp-save-property-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        FolderWalk.bulkListing = nil
        FolderSnapshot.removeAll()
        try? fm.removeItem(at: root)
    }

    // MARK: Generated layouts

    /// What the scan should find: a battery file or a PSP save slot, by where it sits in the pick.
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

    /// A picked folder holding saves at any depth among other files, other folders, hidden
    /// files, save states and archives, PSP slots in any case (whose own files aren't saves) and
    /// slot-shaped folders without PARAM.SFO. Folder names are unique so a test can pick them out.
    private func makeLayout(_ g: inout PropertyGenerator) throws -> Layout {
        var counter = 0
        func unique(_ base: String) -> String {
            counter += 1
            // Starts with "z": never a PSP product ID, a Vita title or a Wii U account.
            return "z\(base)\(counter)"
        }
        var layout = Layout(pick: root.appendingPathComponent(unique("Pick"), isDirectory: true))
        try fm.createDirectory(at: layout.pick, withIntermediateDirectories: true)

        func fill(_ folder: URL, path: [String], depth: Int) throws {
            layout.folders.append(folder.lastPathComponent)
            var taken = Set<String>() // the file system may not tell case apart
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
                    layout.expected.append(Expected(displayPath: (path + [name]).joined(separator: "/"),
                                                    kind: "file \(ext.lowercased()) \(size)", depth: depth))
                case 5:
                    let name = g.string(1...12, from: Self.nameAlphabet) + "." + g.pick(Self.otherExtensions)
                    guard free(name) else { continue }
                    try Data(g.bytes(g.int(0...64))).write(to: folder.appendingPathComponent(name))
                case 6:
                    // Hidden, even with a save's extension.
                    let name = "." + g.string(1...8, from: Self.nameAlphabet) + ".sav"
                    guard free(name) else { continue }
                    try Data(g.bytes(16)).write(to: folder.appendingPathComponent(name))
                case 7...8:
                    var name = g.pick(Self.productIDs)
                    if g.bool(0.8) { name += g.string(1...12, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") }
                    let hasParam = g.bool(0.85)
                    // A slot is a slot in any case; one without PARAM.SFO is skipped only when
                    // upper-case (in another case it's an ordinary folder).
                    if hasParam, g.bool(0.3) { name = String(name.map { g.bool() ? Character($0.lowercased()) : $0 }) }
                    guard free(name) else { continue }
                    let slot = folder.appendingPathComponent(name, isDirectory: true)
                    try fm.createDirectory(at: slot, withIntermediateDirectories: false)
                    layout.folders.append(name)
                    if hasParam {
                        try Data("\0PSF synthetic".utf8).write(to: slot.appendingPathComponent(g.bool() ? "PARAM.SFO" : "param.sfo"))
                        layout.expected.append(Expected(displayPath: (path + [name]).joined(separator: "/"),
                                                        kind: "psp \(name)", depth: depth + 1))
                    }
                    // Its files are the slot's, never saves of their own.
                    try Data(g.bytes(g.int(1...300))).write(to: slot.appendingPathComponent("DATA.BIN"))
                    try Data(g.bytes(32)).write(to: slot.appendingPathComponent("SLOT.SAV"))
                    layout.entries += 3
                default:
                    // An empty folder.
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
            let kind: String
            switch candidate.kind {
            case .file(let ext, let size): kind = "file \(ext) \(size)"
            case .pspFolder(let name): kind = "psp \(name)"
            }
            return Expected(displayPath: candidate.displayPath, kind: kind, depth: 0)
        }
    }

    private func paths(_ items: [Expected]) -> Set<String> { Set(items.map { "\($0.displayPath) | \($0.kind)" }) }

    // MARK: Finding saves (6065653, a941cd3, 0029df1, 6bcc886)

    /// In any folder layout the scan finds every battery save and every PSP slot (any case), each once, and nothing else: not hidden files, save states, archives, other files, or the files inside a slot.
    func testScanFindsEverySaveInAnyFolderLayout() throws {
        try forAll(count: 60) { g in
            let layout = try makeLayout(&g)
            defer { try? fm.removeItem(at: layout.pick) }
            let result = SaveFolderScanner.scan([layout.pick])
            XCTAssertFalse(result.truncated)
            XCTAssertEqual(paths(found(result)), paths(layout.expected))
            XCTAssertEqual(result.candidates.count, layout.expected.count, "a save found twice")
            for candidate in result.candidates {
                XCTAssertTrue(candidate.url.standardizedFileURL.path.hasPrefix(layout.pick.standardizedFileURL.path + "/"),
                              "\(candidate.url.path) is outside the pick")
            }
        }
    }

    /// Whichever folders iOS lists as empty (an SMB share), each is read from its zipped copy and the scan finds exactly the saves a full listing finds (d478dce, 653816c, 8bdfc50, a57907e).
    func testFoldersListedEmptyAreReadFromTheirZippedCopy() throws {
        try forAll(count: 20) { g in
            let layout = try makeLayout(&g)
            defer { try? fm.removeItem(at: layout.pick) }
            let empty = Set(g.subset(layout.folders))
            FolderWalk.bulkListing = { empty.contains($0.lastPathComponent) ? [] : nil }
            defer { FolderWalk.bulkListing = nil; FolderSnapshot.removeAll() }
            let result = SaveFolderScanner.scan([layout.pick])
            XCTAssertEqual(paths(found(result)), paths(layout.expected), "listed empty: \(empty.sorted())")
            // Nothing reported unreadable: every folder listed empty was read from its copy.
            XCTAssertFalse(result.skipped.contains { $0.reason.hasPrefix("Couldn't read") }, "\(result.skipped)")
        }
    }

    /// Under any depth, entry and save limits a save is either found or the scan says it stopped at a limit: never dropped silently, and nothing that isn't a save is found.
    func testNoSaveIsMissedSilentlyUnderAnyLimits() throws {
        try forAll(count: 60) { g in
            let layout = try makeLayout(&g)
            defer { try? fm.removeItem(at: layout.pick) }
            let limits = SaveScanLimits(maxDepth: g.int(1...5), maxEntries: g.int(1...max(1, layout.entries + 8)),
                                        maxCandidates: g.int(1...12))
            let result = SaveFolderScanner.scan([layout.pick], limits: limits)
            let got = paths(found(result))
            let extra = got.subtracting(paths(layout.expected))
            XCTAssertTrue(extra.isEmpty, "unexpected \(extra) under \(limits) (truncated=\(result.truncated))")
            if got != paths(layout.expected) {
                XCTAssertTrue(result.truncated, "missed \(paths(layout.expected).subtracting(got)) under \(limits)")
            }
            // Within the depth limit, with room for every entry and save, nothing is missed.
            if limits.maxEntries > layout.entries + 1, limits.maxCandidates >= layout.expected.count {
                for save in layout.expected where save.depth < limits.maxDepth {
                    XCTAssertTrue(got.contains("\(save.displayPath) | \(save.kind)"), "\(save.displayPath) under \(limits)")
                }
            }
        }
    }

    // MARK: PSP names (6bcc886, a941cd3)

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

    // MARK: PARAM.SFO (0029df1, a57907e)

    /// A PARAM.SFO naming any valid product ID, written in any case with or without its hyphen, gives that ID, upper-case without the hyphen.
    func testParamSFOGivesTheProductIDItNames() {
        forAll { g in
            let letters = g.pick(["UL", "UC", "NP", "EP"]) + g.string(2...2, from: "ABCDEFGHIJKLMNOPQRSTUVWXYZ")
            let digits = g.string(5...5, from: "0123456789")
            var written = letters + (g.bool() ? "-" : "") + digits
            if g.bool() { written = written.lowercased() }
            XCTAssertEqual(PSPParamSFO.discID(from: PSPProductIDTests.makeParamSFO(discID: written)), letters + digits)
        }
    }

    /// Any bytes (a PARAM.SFO cut short, corrupted anywhere, or noise) are read without a crash or a read past their end, and give either nothing or a valid product ID.
    func testParamSFOSurvivesAnyBytes() {
        forAll(count: 500) { g in
            var bytes = [UInt8](PSPProductIDTests.makeParamSFO(discID: g.pick(Self.productIDs)))
            switch g.int(0...3) {
            case 0: bytes = g.bytes(g.int(0...200))
            case 1: bytes = Array(bytes.prefix(g.int(0...bytes.count)))
            default:
                for _ in 0..<g.int(1...8) where !bytes.isEmpty {
                    let at = g.int(0..<bytes.count)
                    // Offsets and lengths blown up are the bytes most likely to send a reader astray.
                    bytes[at] = g.bool() ? g.byte() : 0xFF
                }
            }
            let data = Data(bytes)
            if let id = PSPParamSFO.discID(from: data) {
                XCTAssertTrue(SaveGameImporter.isValidPSPGameID(id), id)
            }
            _ = PSPParamSFO.title(from: data)
        }
    }
}
