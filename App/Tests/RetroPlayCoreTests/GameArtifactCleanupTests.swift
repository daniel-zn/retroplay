// SPDX-License-Identifier: GPL-3.0-or-later
import XCTest
@testable import RetroPlayCore

final class GameArtifactCleanupTests: XCTestCase {
    func testRemoveUsesSanitizedROMPathNotParentTraversal() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rp-cleanup-safe-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)

        let safeROM = paths.gameROMURL(forRelativePath: "../outside.gba")
        try fm.createDirectory(at: safeROM.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("rom".utf8).write(to: safeROM)

        let outside = root.appendingPathComponent("outside.gba")
        try Data("decoy".utf8).write(to: outside)

        let game = LibraryGame(displayName: "Evil", systemID: .gba, relativePath: "../outside.gba")
        try GameArtifactCleanup.removeArtifacts(for: game, paths: paths, fileManager: fm)

        XCTAssertFalse(fm.fileExists(atPath: safeROM.path))
        XCTAssertTrue(fm.fileExists(atPath: outside.path))
    }

    /// Deleting a cue game keeps a track file that another row uses as its own game file (invariant F3).
    func testDeletingCueGameKeepsTrackThatIsAnotherRowsGame() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rp-cleanup-cue-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)

        // Crash.bin was imported alone; Crash.cue dropped later was renamed Crash-1.cue by the scan.
        let bin = paths.gameROMURL(forRelativePath: "Crash.bin")
        try Data("disc".utf8).write(to: bin)
        let cue = paths.gameROMURL(forRelativePath: "Crash-1.cue")
        try Data("FILE \"Crash.bin\" BINARY\n  TRACK 01 MODE2/2352\n".utf8).write(to: cue)
        let binGame = LibraryGame(displayName: "Crash", systemID: .ps1, relativePath: "Crash.bin")
        let cueGame = LibraryGame(displayName: "Crash", systemID: .ps1, relativePath: "Crash-1.cue")

        try GameArtifactCleanup.removeArtifacts(for: cueGame, paths: paths, otherGames: [binGame, cueGame], fileManager: fm)

        XCTAssertFalse(fm.fileExists(atPath: cue.path))
        XCTAssertTrue(fm.fileExists(atPath: bin.path))
    }

    /// Deleting a game whose file another row's cue sheet names keeps that file.
    func testDeletingGameKeepsFileAnotherCueSheetNames() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rp-cleanup-cue2-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)

        let bin = paths.gameROMURL(forRelativePath: "Crash.bin")
        try Data("disc".utf8).write(to: bin)
        let cue = paths.gameROMURL(forRelativePath: "Crash-1.cue")
        try Data("FILE \"crash.BIN\" BINARY\n".utf8).write(to: cue)
        let binGame = LibraryGame(displayName: "Crash", systemID: .ps1, relativePath: "Crash.bin")
        let cueGame = LibraryGame(displayName: "Crash", systemID: .ps1, relativePath: "Crash-1.cue")

        try GameArtifactCleanup.removeArtifacts(for: binGame, paths: paths, otherGames: [cueGame], fileManager: fm)

        XCTAssertTrue(fm.fileExists(atPath: bin.path))
        XCTAssertTrue(fm.fileExists(atPath: cue.path))
    }
}
