// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import RetroPlayCore

/// The bridges that share one shape, an opaque handle and plain C calls: libretro cores (NES,
/// SNES, Genesis, Atari 7800, PS1, through `LibretroHost`, which loads the core's framework at
/// runtime), mupen64plus-next (N64, whose GLES context the emulation thread owns) and the melonDS
/// interpreter (no JIT). Called only on the emulation thread.
public final class BridgeDriver: NativeEmulatorDriver {
    /// One core's C calls. `load` gets the ROM and battery-save paths and may set a reason.
    struct Calls {
        var create: (_ saves: SavePaths) -> OpaquePointer?
        var load: (OpaquePointer, _ rom: UnsafePointer<CChar>, _ save: UnsafePointer<CChar>,
                   _ reason: inout UnsafePointer<CChar>?) -> Bool
        var frameRate: (OpaquePointer) -> Double
        var sampleRate: (OpaquePointer) -> Double
        var setInput: (OpaquePointer, EmulatorInputState) -> Void
        var runFrame: (OpaquePointer) -> Void
        var readAudio: (OpaquePointer, UnsafeMutablePointer<Int16>, Int32) -> Int32
        var copyVideo: (OpaquePointer, VideoFrameBuffer) -> Bool
        var flush: (OpaquePointer) -> Void
        var saveState: (OpaquePointer, UnsafePointer<CChar>) -> Bool
        var loadState: (OpaquePointer, UnsafePointer<CChar>) -> Bool
        var destroy: (OpaquePointer) -> Void
    }

    private let system: SystemID
    /// How messages name the core ("The N64 core", "melonDS") and its states ("N64", "DS").
    private let coreName: String
    private let stateName: String
    private let calls: Calls
    private var handle: OpaquePointer?

    init(system: SystemID, coreName: String, stateName: String, calls: Calls) {
        self.system = system
        self.coreName = coreName
        self.stateName = stateName
        self.calls = calls
    }

    public var frameRate: Double { handle.map(calls.frameRate) ?? system.nominalFrameRate }
    public var audioSampleRate: Double { handle.map(calls.sampleRate) ?? 0 }
    public var supportsSaveStates: Bool { true }

    public func load(romURL url: URL, saves: SavePaths) throws {
        tearDown()
        let save = saves.batterySaveURL(system: system, romURL: url)
        try? FileManager.default.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard let h = calls.create(saves) else {
            throw EmulatorCoreError.romLoadFailed("\(coreName) could not start")
        }
        handle = h
        var reason: UnsafePointer<CChar>?
        let ok = url.withUnsafeFileSystemRepresentation { path -> Bool in
            guard let path else { return false }
            return save.withUnsafeFileSystemRepresentation { savePath in
                guard let savePath else { return false }
                return calls.load(h, path, savePath, &reason)
            }
        }
        guard ok else {
            // Read before tearDown: the reason lives in the handle.
            let message = reason.map { "\(url.lastPathComponent): \(String(cString: $0))" }
                ?? "\(coreName) could not load \(url.lastPathComponent)"
            tearDown()
            throw EmulatorCoreError.romLoadFailed(message)
        }
    }

    public func setInput(_ input: EmulatorInputState) { handle.map { calls.setInput($0, input) } }
    public func runFrame() { handle.map(calls.runFrame) }
    public func flushSaveData() { handle.map(calls.flush) }

    public func readAudio(into buffer: UnsafeMutablePointer<Int16>, maxFrames: Int) -> Int {
        handle.map { Int(calls.readAudio($0, buffer, Int32(clamping: maxFrames))) } ?? 0
    }

    public func copyVideo(into frame: VideoFrameBuffer) -> Bool {
        handle.map { calls.copyVideo($0, frame) } ?? false
    }

    public func saveState(to url: URL) throws {
        guard try withState(url, calls.saveState) else {
            throw EmulatorCoreError.romLoadFailed("\(coreName) could not write the save state")
        }
    }

    public func loadState(from url: URL) throws {
        guard try withState(url, calls.loadState) else {
            throw EmulatorCoreError.romLoadFailed("That \(stateName) save state could not be loaded")
        }
    }

    private func withState(_ url: URL, _ call: (OpaquePointer, UnsafePointer<CChar>) -> Bool) throws -> Bool {
        guard let handle else { throw EmulatorCoreError.notRunning }
        return url.withUnsafeFileSystemRepresentation { path in path.map { call(handle, $0) } ?? false }
    }

    public func tearDown() {
        handle.map(calls.destroy)
        handle = nil
    }

    deinit { tearDown() }
}

extension BridgeDriver {
    /// Options RetroPlay pins over a libretro core's defaults.
    static func libretroOptions(for system: SystemID) -> [String: String] {
        switch system {
        case .ps1:
            // iOS apps can't run generated code: interpreter only. A real BIOS in BIOS/ is
            // used when present; otherwise the core's built-in replacement.
            return ["pcsx_rearmed_drc": "disabled", "pcsx_rearmed_bios": "auto"]
        case .n64:
            #if targetEnvironment(simulator)
            let rdp = "angrylion", rsp = "cxd4"
            #else
            let rdp = "gliden64", rsp = "hle"
            #endif
            return [
                "mupen64plus-rdp-plugin": rdp,
                "mupen64plus-rsp-plugin": rsp,
                "mupen64plus-cpucore": "cached_interpreter",
                "mupen64plus-astick-sensitivity": "100",
                "mupen64plus-astick-deadzone": "0",
                "mupen64plus-alt-map": "True",
                "mupen64plus-ThreadedRenderer": "False",
                "mupen64plus-pak1": "memory",
                "mupen64plus-EnableFBEmulation": "True",
            ]
        default:
            return [:]
        }
    }

    private static let n64ToRetroPad: [(N64Input, RetroPadInput)] = [
        (.dpadRight, .right), (.dpadLeft, .left), (.dpadDown, .down), (.dpadUp, .up),
        (.start, .start), (.l, .select), (.z, .l2), (.b, .y), (.a, .b),
        (.cRight, .r), (.cLeft, .l), (.cDown, .a), (.cUp, .x), (.r, .r2),
    ]

    /// Map RetroPlay N64Input (m64p BUTTON bits) to libretro joypad bits (alt-map layout).
    private static func n64Joypad(_ raw: UInt32) -> UInt32 {
        let n64 = N64Input(rawValue: raw)
        return n64ToRetroPad.reduce(RetroPadInput()) { mask, pair in
            n64.contains(pair.0) ? mask.union(pair.1) : mask
        }.rawValue
    }

    /// A libretro core, its saves in Saves/<system>/ and BIOS/system files in BIOS/.
    public static func libretro(_ system: SystemID) -> BridgeDriver {
        BridgeDriver(system: system, coreName: "The \(system.displayName) core", stateName: system.displayName, calls: Calls(
            create: { saves in
                guard let core = system.libretroCore else { return nil }
                let coreSaves = saves.savesDirectory.appendingPathComponent(system.rawValue, isDirectory: true)
                for directory in [saves.biosDirectory, coreSaves] {
                    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                }
                let h = saves.biosDirectory.withUnsafeFileSystemRepresentation { bios in
                    coreSaves.withUnsafeFileSystemRepresentation { LibretroHost_Create(core, bios, $0) }
                }
                for (key, value) in BridgeDriver.libretroOptions(for: system) { h.map { LibretroHost_SetOption($0, key, value) } }
                return h
            },
            load: { h, rom, save, reason in LibretroHost_Load(h, rom, save, &reason) },
            frameRate: LibretroHost_FrameRate,
            sampleRate: LibretroHost_SampleRate,
            setInput: { h, input in
                let buttons = system == .n64 ? n64Joypad(input.buttons) : input.buttons
                LibretroHost_SetInput(h, buttons, input.analogX, input.analogY)
            },
            runFrame: LibretroHost_RunFrame,
            readAudio: LibretroHost_ReadAudio,
            copyVideo: { h, frame in
                var w: Int32 = 0
                var hgt: Int32 = 0
                guard LibretroHost_PendingFrameSize(h, &w, &hgt), w > 0, hgt > 0 else { return false }
                let width = Int(w), height = Int(hgt)
                let dst = frame.prepare(width: width, height: height)
                var copiedW: Int32 = 0
                var copiedH: Int32 = 0
                let n = LibretroHost_CopyRGBA(h, dst, width * height * 4, &copiedW, &copiedH)
                return n > 0 && copiedW == w && copiedH == hgt
            },
            flush: LibretroHost_FlushSaveData,
            saveState: LibretroHost_SaveState,
            loadState: LibretroHost_LoadState,
            destroy: LibretroHost_Destroy
        ))
    }

    /// melonDS: a fixed 256×384 frame (both screens) and the touch screen.
    public static func melonDS() -> BridgeDriver {
        BridgeDriver(system: .nds, coreName: "melonDS", stateName: "DS", calls: Calls(
            create: { _ in MelonDS_Create() },
            load: { h, rom, save, _ in MelonDS_LoadROM(h, rom, save) },
            frameRate: { _ in SystemID.nds.nominalFrameRate },
            sampleRate: { _ in MelonDS_SampleRate() },
            setInput: { h, input in
                MelonDS_SetKeyMask(h, input.buttons & 0xFFF)
                MelonDS_Touch(h, input.touchX, input.touchY, input.touching)
            },
            runFrame: MelonDS_RunFrame,
            readAudio: MelonDS_ReadAudio,
            copyVideo: { h, frame in
                var w: Int32 = 0
                var hgt: Int32 = 0
                let n = MelonDS_CopyRGBA(h, frame.prepare(width: 256, height: 384), 256 * 384 * 4, &w, &hgt)
                return n > 0 && w == 256 && hgt == 384
            },
            flush: MelonDS_FlushSave,
            saveState: MelonDS_SaveState,
            loadState: MelonDS_LoadState,
            destroy: MelonDS_Destroy
        ))
    }
}
