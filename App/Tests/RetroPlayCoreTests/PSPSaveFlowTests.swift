// SPDX-License-Identifier: GPL-3.0-or-later
import CryptoKit
import XCTest
@testable import RetroPlayCore

final class PSPSaveFlowTests: XCTestCase {
    /// The PSP memory stick folders exist after setup and stay apart from quick states.
    func testMemstickSavedataIsNotTheQuickStateFolder() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("rp-psp-save-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let paths = SavePaths(fileManager: fm, documentsURL: root)
        try paths.ensureDirectories(fileManager: fm)

        XCTAssertTrue(paths.pspSavedataDirectory.path.hasSuffix("/Saves/psp-memstick/PSP/SAVEDATA"))
        XCTAssertTrue(fm.fileExists(atPath: paths.pspSavedataDirectory.path))
        XCTAssertTrue(fm.fileExists(atPath: paths.pspGameDirectory.path))
        XCTAssertTrue(fm.fileExists(atPath: paths.pspSystemDirectory.path))

        let gameID = UUID()
        let quick = try SaveStateStore.quickSaveURL(system: .psp, gameID: gameID, paths: paths)
        XCTAssertTrue(quick.path.contains("/States/psp/"))
        XCTAssertFalse(quick.path.contains("/SAVEDATA/"))
        XCTAssertFalse(quick.path.hasPrefix(paths.pspSavedataDirectory.path))
    }

    /// `sceUtilitySavedata` draws labels and button icons through PPGe. Upstream
    /// `__PPGeInit` skips `ppge_atlas.zim` when `SYSPROP_IS_HEADLESS` is true.
    /// Official iOS and libretro report that property false; only the headless
    /// harness returns true. `CoreParameter.headLess` must stay true so RetroPlay
    /// does not tick the PPSSPP XMB (`NativeFrame` stays a no-op).
    func testSavedataDialogPPGeAtlasIsLoadedWithoutStartingTheFrontend() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let stub = try String(
            contentsOf: root.appendingPathComponent("AppHost/Sources/RetroPlayPPSSPPSystemStubs.mm"),
            encoding: .utf8
        )
        XCTAssertFalse(
            stub.contains("SYSPROP_IS_HEADLESS: return true"),
            "Headless=true skips the PPGe atlas, so SAVEDATA create/load text and button icons never draw"
        )
        XCTAssertTrue(stub.contains("case SYSPROP_IS_HEADLESS:"))
        XCTAssertTrue(stub.contains("void NativeFrame(GraphicsContext *) {}"))

        let bridge = try String(
            contentsOf: root.appendingPathComponent("AppHost/Sources/RetroPlayPPSSPPBridge.mm"),
            encoding: .utf8
        )
        XCTAssertTrue(bridge.contains("param.headLess = true"))
        XCTAssertTrue(bridge.contains("retroPlayBundledPPSSPPAssetsDirectory"))
        XCTAssertTrue(bridge.contains("ppge_atlas.zim"))
        // PPGe splits the 2048 atlas into 512 windows only when software rendering is on.
        XCTAssertTrue(bridge.contains("g_Config.bSoftwareRendering = !bridge->graphics;"))

        let assets = root.appendingPathComponent("AppHost/Supporting/assets", isDirectory: true)
        XCTAssertEqual(
            try sha256Hex(of: assets.appendingPathComponent("ppge_atlas.zim")),
            "3ab7fcf6956d0281ada94d501fc6d1cfa8fc034f139e25fed6c829f723d92a95"
        )
        XCTAssertEqual(
            try sha256Hex(of: assets.appendingPathComponent("ppge_atlas.meta")),
            "2eadb18c05d8f492b46c23bcbad4f4811c98cf717145536ccfe136787845f2ed"
        )
    }
}

private func sha256Hex(of url: URL) throws -> String {
    let data = try Data(contentsOf: url)
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}
