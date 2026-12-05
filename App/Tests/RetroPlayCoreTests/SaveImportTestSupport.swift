// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

/// Shared fixture sandbox, file/slot helpers, and FileManager/NSFilePresenter doubles for
/// SaveImport tests.
class SaveImportTestCase: XCTestCase {
    let fm = FileManager.default
    var root: URL!
    var pick: URL!
    var paths: SavePaths!
    var locked: [URL] = []
    private var caseRoot: URL?

    override func setUpWithError() throws {
        FolderSnapshot.removeAll()
        root = fm.temporaryDirectory.appendingPathComponent("rp-save-test-\(UUID().uuidString)", isDirectory: true)
        pick = root.appendingPathComponent("Pick", isDirectory: true)
        try fm.createDirectory(at: pick, withIntermediateDirectories: true)
        paths = SavePaths(fileManager: fm, documentsURL: root.appendingPathComponent("Documents", isDirectory: true))
        try paths.ensureDirectories(fileManager: fm)
    }

    override func tearDownWithError() throws {
        for url in locked { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        locked = []
        FolderWalk.reported = nil
        FolderWalk.listed = nil
        FolderWalk.bulkListing = nil
        FolderSnapshot.take = nil
        FolderSnapshot.removeAll()
        try? fm.removeItem(at: root)
        if let caseRoot { try? fm.removeItem(at: caseRoot) }
        caseRoot = nil
    }

    func game(_ file: String, _ system: SystemID, pspID: String? = nil) -> LibraryGame {
        LibraryGame(displayName: (file as NSString).deletingPathExtension, systemID: system, relativePath: file, pspProductID: pspID)
    }

    func psp(_ name: String, _ id: String) -> LibraryGame {
        LibraryGame(displayName: name, systemID: .psp, relativePath: "\(name).iso", pspProductID: id)
    }

    @discardableResult
    func write(_ relative: String, data: Data, modified: Date? = nil, under base: URL? = nil) throws -> URL {
        let url = (base ?? pick).appendingPathComponent(relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
        if let modified { try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path) }
        return url
    }

    @discardableResult
    func write(_ relative: String, size: Int = 8_192, fill: UInt8 = 0xAB, modified: Date? = nil, under base: URL? = nil) throws -> URL {
        try write(relative, data: Data(repeating: fill, count: size), modified: modified, under: base)
    }

    @discardableResult
    func pspSave(_ relative: String, param: Bool = true, fill: UInt8? = nil, data: String = "DATA", extraFiles: Int = 0, under base: URL? = nil) throws -> URL {
        let url = (base ?? pick).appendingPathComponent(relative, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        if param {
            let sfo = fill.map { Data(repeating: $0, count: 3) } ?? Data("PSF".utf8)
            try sfo.write(to: url.appendingPathComponent("PARAM.SFO"))
        }
        let body = fill.map { Data(repeating: $0, count: 16) } ?? Data(data.utf8)
        try body.write(to: url.appendingPathComponent("DATA.BIN"))
        for index in 0..<extraFiles { try Data([1]).write(to: url.appendingPathComponent("F\(index).BIN")) }
        return url
    }

    func lock(_ url: URL, permissions: Int = 0) throws {
        try fm.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        locked.append(url)
    }

    func plan(_ urls: [URL]? = nil, games: [LibraryGame], limits: SaveScanLimits = SaveScanLimits(), fileManager: FileManager? = nil) -> SaveImportBatch {
        let manager = fileManager ?? fm
        return LibrarySaveImporter().plan(SaveFolderScanner.scan(urls ?? [pick], limits: limits, fileManager: manager), games: games, paths: paths, fileManager: manager)
    }

    func item(for game: LibraryGame, in batch: SaveImportBatch) -> SaveImportItem? {
        batch.items.first { $0.game.id == game.id }
    }

    func skipReason(_ suffix: String, in batch: SaveImportBatch) -> String? {
        batch.skipped.first { $0.name.hasSuffix(suffix) }?.reason
    }

    func leftovers(in directory: URL) throws -> [String] {
        try fm.contentsOfDirectory(atPath: directory.path).filter { $0.hasPrefix(".import") }
    }

    /// Switches `root`, `pick`, and `paths` to a case-sensitive folder, or skips the test.
    func useCaseSensitiveRoot() throws {
        let candidates = [
            ProcessInfo.processInfo.environment["RETROPLAY_CASE_SENSITIVE_ROOT"].map { URL(fileURLWithPath: $0) },
            URL(fileURLWithPath: "/tmp/retroplay-review-case-mount"),
            fm.temporaryDirectory,
        ].compactMap { $0 }
        for base in candidates where fm.fileExists(atPath: base.path) {
            let probe = base.appendingPathComponent("rp-case-\(UUID().uuidString)", isDirectory: true)
            guard (try? fm.createDirectory(at: probe, withIntermediateDirectories: true)) != nil else { continue }
            let pair = probe.appendingPathComponent("case-probe", isDirectory: true)
            let made = (try? fm.createDirectory(at: pair.appendingPathComponent("a"), withIntermediateDirectories: true)) != nil
                && (try? fm.createDirectory(at: pair.appendingPathComponent("A"), withIntermediateDirectories: false)) != nil
            let distinct = made && (try? fm.contentsOfDirectory(atPath: pair.path))?.count == 2
            try? fm.removeItem(at: pair)
            if distinct {
                caseRoot = probe
                root = probe
                pick = probe.appendingPathComponent("Pick", isDirectory: true)
                try fm.createDirectory(at: pick, withIntermediateDirectories: true)
                paths = SavePaths(documentsURL: probe.appendingPathComponent("Documents"))
                try paths.ensureDirectories()
                return
            }
            try? fm.removeItem(at: probe)
        }
        throw XCTSkip("needs a case-sensitive volume")
    }
}

/// Configurable FileManager test double for move failures, copy counting, and listing size checks.
final class TestFileManager: FileManager, @unchecked Sendable {
    var maxAllowedMoves: Int?
    private var moves = 0
    private(set) var copies = 0
    private(set) var largestListing = 0

    init(maxAllowedMoves: Int? = nil) {
        self.maxAllowedMoves = maxAllowedMoves
        super.init()
    }

    override func moveItem(at srcURL: URL, to dstURL: URL) throws {
        moves += 1
        if let maxAllowedMoves, moves > maxAllowedMoves { throw CocoaError(.fileWriteUnknown) }
        try super.moveItem(at: srcURL, to: dstURL)
    }

    override func copyItem(at srcURL: URL, to dstURL: URL) throws {
        copies += 1
        try super.copyItem(at: srcURL, to: dstURL)
    }

    override func contentsOfDirectory(atPath path: String) throws -> [String] {
        let names = try super.contentsOfDirectory(atPath: path)
        largestListing = max(largestListing, names.count)
        return names
    }
}

/// Closure-based NSFilePresenter double for lazy-provider and cancellation tests.
final class TestFilePresenter: NSObject, NSFilePresenter, @unchecked Sendable {
    let presentedItemURL: URL?
    let presentedItemOperationQueue: OperationQueue
    private let onSave: @Sendable (URL) throws -> Void

    init(_ folder: URL, onSave: @escaping @Sendable (URL) throws -> Void) {
        self.presentedItemURL = folder
        self.presentedItemOperationQueue = OperationQueue()
        self.presentedItemOperationQueue.maxConcurrentOperationCount = 1
        self.onSave = onSave
        super.init()
    }

    func savePresentedItemChanges(completionHandler: @escaping (Error?) -> Void) {
        do {
            if let folder = presentedItemURL { try onSave(folder) }
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }
}

/// Counts FolderWalk's folder listings and how many entries each one pulled, while installed.
final class ListingCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [Int] = []

    var listings: Int { lock.withLock { counts.count } }
    var largest: Int { lock.withLock { counts.max() ?? 0 } }

    func install() {
        FolderWalk.listed = { [self] _, pulled in lock.withLock { counts.append(pulled) } }
    }

    func uninstall() { FolderWalk.listed = nil }
}
