// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import os

/// Timing for the paths a big library or a game start can make slow: each is an interval in
/// Instruments (Points of Interest, subsystem `com.danielzn.retroplay`), and in debug builds a
/// running total (count, wall and thread CPU time, worst) that UI tests read from the
/// `library.work` probe.
public enum Perf {
    public static let signposter = OSSignposter(subsystem: "com.danielzn.retroplay", category: .pointsOfInterest)

    /// Runs `body` as the interval `name`.
    @discardableResult
    public static func measure<T>(_ name: StaticString, _ body: () throws -> T) rethrows -> T {
        let state = signposter.beginInterval(name)
        #if DEBUG
        let wall = DispatchTime.now().uptimeNanoseconds
        let cpu = clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)
        defer {
            record("\(name)", wallNS: DispatchTime.now().uptimeNanoseconds - wall,
                   cpuNS: clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) - cpu)
        }
        #endif
        defer { signposter.endInterval(name, state) }
        return try body()
    }

    /// An interval that ends somewhere else (a game start ends at its first frame).
    public struct Span: Sendable {
        let name: StaticString
        let state: OSSignpostIntervalState
        let start: UInt64

        public init(_ name: StaticString) {
            self.name = name
            state = Perf.signposter.beginInterval(name)
            start = DispatchTime.now().uptimeNanoseconds
        }

        /// Ends it, filed under `key` (defaults to its name, e.g. one key per system).
        public func end(_ key: String? = nil) {
            Perf.signposter.endInterval(name, state)
            #if DEBUG
            Perf.record(key ?? "\(name)", wallNS: DispatchTime.now().uptimeNanoseconds - start, cpuNS: 0)
            #endif
        }
    }

    #if DEBUG
    struct Stat {
        var count = 0
        var wallNS: UInt64 = 0
        var cpuNS: UInt64 = 0
        var worstNS: UInt64 = 0
        var lastNS: UInt64 = 0
    }

    private static let stats = OSAllocatedUnfairLock(initialState: [String: Stat]())

    public static func record(_ key: String, wallNS: UInt64, cpuNS: UInt64) {
        stats.withLock { all in
            var stat = all[key] ?? Stat()
            stat.count += 1
            stat.wallNS += wallNS
            stat.cpuNS += cpuNS
            stat.worstNS = max(stat.worstNS, wallNS)
            stat.lastNS = wallNS
            all[key] = stat
        }
    }

    /// `key=count/total ms/worst ms/last ms/cpu ms` per key, space-separated, for the probe.
    public static var summary: String {
        stats.withLock { all in
            all.keys.sorted().map { key in
                let s = all[key]!
                func ms(_ ns: UInt64) -> String { String(format: "%.1f", Double(ns) / 1e6) }
                return "perf.\(key)=\(s.count)/\(ms(s.wallNS))/\(ms(s.worstNS))/\(ms(s.lastNS))/\(ms(s.cpuNS))"
            }.joined(separator: " ")
        }
    }

    /// When this process started (wall clock), for the launch time.
    public static var processStart: Date? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(start.tv_sec) + Double(start.tv_usec) / 1e6)
    }
    #endif
}

#if DEBUG
/// Debug builds: a library of its own for speed tests, so the real one is never touched.
/// `-RetroPlayTestRoot <name>` keeps everything (games, saves, states, library.json, covers)
/// under tmp/<name>; `-RetroPlayTestRootReset YES` empties it first;
/// `-RetroPlayTestLibrarySize N` fills it with N made-up games (tiny files, mixed systems,
/// every one with box art) once; `-RetroPlayTestLinkGames YES` links the real Games folder's
/// files into it, for playing real games without touching their saves.
public enum PerfFixture {
    public static func install(arguments: [String] = ProcessInfo.processInfo.arguments,
                               defaults: UserDefaults = .standard) {
        guard let name = defaults.string(forKey: "RetroPlayTestRoot"), SavePaths.isSafeFileName(name) else { return }
        let fm = FileManager.default
        let real = SavePaths()
        let root = fm.temporaryDirectory.appendingPathComponent(name, isDirectory: true)
        if defaults.bool(forKey: "RetroPlayTestRootReset") { try? fm.removeItem(at: root) }
        let documents = root.appendingPathComponent("Documents", isDirectory: true)
        let support = root.appendingPathComponent("Support", isDirectory: true)
        SavePaths.testRoots = (documents, support)
        let paths = SavePaths()
        try? fm.createDirectory(at: paths.gamesDirectory, withIntermediateDirectories: true)
        try? fm.createDirectory(at: support, withIntermediateDirectories: true)
        let size = defaults.integer(forKey: "RetroPlayTestLibrarySize")
        if size > 0, !fm.fileExists(atPath: paths.libraryFileURL.path) {
            try? writeLibrary(games(size), paths: paths)
        }
        if defaults.bool(forKey: "RetroPlayTestLinkGames") {
            for name in (try? fm.contentsOfDirectory(atPath: real.gamesDirectory.path)) ?? []
                where !name.hasPrefix(".") && !name.hasPrefix("Import Test") && !name.hasPrefix("Stalled Test") {
                let target = paths.gamesDirectory.appendingPathComponent(name)
                if !fm.fileExists(atPath: target.path) {
                    try? fm.linkItem(at: real.gamesDirectory.appendingPathComponent(name), to: target)
                }
            }
        }
    }

    /// `count` made-up games across the systems, one a minute apart.
    public static func games(_ count: Int) -> [LibraryGame] {
        let systems: [(SystemID, String)] = [(.gba, "gba"), (.nes, "nes"), (.snes, "sfc"), (.genesis, "md"),
                                             (.n64, "z64"), (.nds, "nds"), (.gba, "gba"), (.snes, "sfc")]
        let words = ["Quest", "Racer", "Saga", "World", "Island", "Legends", "Blast", "Kart"]
        let start = Date(timeIntervalSince1970: 1_700_000_000)
        return (0..<count).map { index in
            let (system, ext) = systems[index % systems.count]
            let name = "\(words[(index / 8) % words.count]) \(String(format: "%04d", index)) \(words[index % words.count])"
            return LibraryGame(displayName: name, systemID: system, relativePath: "\(name).\(ext)",
                               dateAdded: start.addingTimeInterval(Double(index) * 60))
        }
    }

    /// library.json, a 16-byte file per game and box art for every game (a few pictures,
    /// shared), as a real library has.
    public static func writeLibrary(_ games: [LibraryGame], paths: SavePaths, covers: Bool = true) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.gamesDirectory, withIntermediateDirectories: true)
        try fm.createDirectory(at: paths.libraryFileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        for game in games {
            try Data(count: 16).write(to: paths.gameROMURL(forRelativePath: game.relativePath))
        }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        try encoder.encode(games).write(to: paths.libraryFileURL)
        guard covers else { return }
        let store = CoverArtStore(fileManager: fm, paths: paths)
        let pictures = (0..<12).compactMap { coverPicture(seed: UInt64($0) + 1) }
        for (index, game) in games.enumerated() where !pictures.isEmpty {
            if index < pictures.count {
                _ = try store.installBoxArt(pictures[index], forGameID: game.id)
            } else {
                let first = games[index % pictures.count].id
                try fm.copyItem(at: store.coverURL(forGameID: first), to: store.coverURL(forGameID: game.id))
                try fm.copyItem(at: store.originURL(forGameID: first), to: store.originURL(forGameID: game.id))
            }
        }
    }

    /// A 346 × 600 JPEG busy with detail, as a downloaded cover is.
    static func coverPicture(seed: UInt64) -> Data? {
        let width = 346, height = 600
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func next() -> CGFloat {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return CGFloat(state % 10_000) / 10_000
        }
        context.setFillColor(red: next(), green: next(), blue: next(), alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        for _ in 0..<6000 {
            context.setFillColor(red: next(), green: next(), blue: next(), alpha: 1)
            context.fillEllipse(in: CGRect(x: next() * CGFloat(width), y: next() * CGFloat(height),
                                           width: 2 + next() * 9, height: 2 + next() * 9))
        }
        return context.makeImage().flatMap { CoverArtJPEG.jpegData(from: $0) }
    }
}
#endif
