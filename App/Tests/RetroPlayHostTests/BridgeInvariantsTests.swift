// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import XCTest

/// Regression tests for C/ObjC++ bridge lifetime, cleanup, and non-finite input invariants
/// across PPSSPP, melonDS, N64, and libretro hosts (docs/invariants.md B8, B10-B14, D6, D7).
final class BridgeInvariantsTests: XCTestCase {
    private var root: URL!
    private let fm = FileManager.default

    override func setUpWithError() throws {
        root = fm.temporaryDirectory.appendingPathComponent("rp-host-inv2-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        if let root { try? fm.removeItem(at: root) }
    }

    /// A failed melonDS ROM load leaves no stale romPath or savePath so reset and flush stay safe no-ops.
    func testMelonDSFailedLoadLeavesCleanStateForResetAndFlush() throws {
        let handle = try XCTUnwrap(MelonDS_Create())
        defer { MelonDS_Destroy(handle) }

        let badROM = root.appendingPathComponent("corrupt.nds")
        try Data("not a valid nds rom".utf8).write(to: badROM)
        let savePath = root.appendingPathComponent("corrupt.sav")

        let loaded = badROM.withUnsafeFileSystemRepresentation { romPath in
            savePath.withUnsafeFileSystemRepresentation { savPath in
                MelonDS_LoadROM(handle, romPath, savPath)
            }
        }
        XCTAssertFalse(loaded)
        MelonDS_Reset(handle)
        MelonDS_FlushSave(handle)
        XCTAssertFalse(fm.fileExists(atPath: savePath.path))
    }

    /// N64, libretro, and PPSSPP analog setters guard NaN and infinity inputs without undefined behaviour (invariant B8).
    func testBridgesGuardNonFiniteAnalogInputs() throws {
        let n64 = try XCTUnwrap(N64Host_Create())
        defer { N64Host_Destroy(n64) }
        N64Host_SetKeys(n64, 0, .nan, .infinity)
        N64Host_SetKeys(n64, 0, -.infinity, .nan)

        let saveDir = root.appendingPathComponent("psp-save", isDirectory: true)
        let cacheDir = root.appendingPathComponent("psp-cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let psp = saveDir.withUnsafeFileSystemRepresentation { s in
            cacheDir.withUnsafeFileSystemRepresentation { c in
                rp_ppsspp_create(s, c)
            }
        }
        let bridge = try XCTUnwrap(psp)
        defer { rp_ppsspp_destroy(bridge) }
        rp_ppsspp_set_analog(bridge, .nan, .infinity)
        rp_ppsspp_set_analog(bridge, -.infinity, .nan)
    }

    /// Repeated PPSSPP create/failed-load/destroy cycles clean up VFS and ParamSFO without crashing or leaking state (invariants D6, D7).
    func testPPSSPPRepeatedFailedLoadsCleanUpParamSFOAndVFS() throws {
        let saveDir = root.appendingPathComponent("psp-memstick", isDirectory: true)
        let cacheDir = root.appendingPathComponent("psp-cache", isDirectory: true)
        try fm.createDirectory(at: saveDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let missingISO = root.appendingPathComponent("missing.iso")

        for _ in 0..<2 {
            let bridge = try XCTUnwrap(saveDir.withUnsafeFileSystemRepresentation { s in
                cacheDir.withUnsafeFileSystemRepresentation { c in
                    rp_ppsspp_create(s, c)
                }
            })
            defer { rp_ppsspp_destroy(bridge) }
            var err = [CChar](repeating: 0, count: 256)
            let ok = missingISO.withUnsafeFileSystemRepresentation { path in
                rp_ppsspp_load(bridge, path, &err, err.count)
            }
            XCTAssertFalse(ok)
            var discID = [CChar](repeating: 0, count: 64)
            var fileLoading = true
            XCTAssertFalse(rp_ppsspp_debug_loaded_game(bridge, &discID, discID.count, &fileLoading))
        }
    }

    /// N64Host refuses truncated or malformed state files and handles failed ROM loads cleanly.
    func testN64HostRejectsMissingROMAndMalformedState() throws {
        let n64 = try XCTUnwrap(N64Host_Create())
        defer { N64Host_Destroy(n64) }
        let missing = root.appendingPathComponent("missing.z64")
        let ok = missing.withUnsafeFileSystemRepresentation { path in
            N64Host_LoadROM(n64, path, nil)
        }
        XCTAssertFalse(ok)
        let tinyState = root.appendingPathComponent("tiny.state")
        try Data([1, 2, 3]).write(to: tinyState)
        let loadedState = tinyState.withUnsafeFileSystemRepresentation { path in
            N64Host_LoadState(n64, path)
        }
        XCTAssertFalse(loadedState)
    }
}
