// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import UIKit
import RetroPlayCore

/// A library cover: a full box cover (downloaded box art or the player's own picture), or art
/// read from the game file (a PSP / DS icon).
struct CoverArt {
    let image: UIImage
    /// A whole cover with its own shape, drawn edge to edge; icons are fitted instead.
    let isBoxArt: Bool

    /// The cover's shape (width / height): box art keeps its own (a European N64 box is
    /// portrait), anything else takes the system's retail box shape.
    static func aspect(_ cover: CoverArt?, game: LibraryGame) -> CGFloat {
        if let cover, cover.isBoxArt, cover.image.size.height > 0 {
            return min(max(cover.image.size.width / cover.image.size.height, 0.5), 1.6)
        }
        return RetroPlayTheme.boxArtAspect(game.systemID)
    }
}

/// In-memory cover cache so grid tiles do not re-read JPEGs on every SwiftUI pass. Covers about
/// to scroll in are read and decoded ahead of time off the main thread (`prefetch`), so a tile
/// or Cover Flow cover coming into view finds its picture ready instead of reading the file and
/// decoding it on the main thread mid-scroll.
@MainActor
final class CoverArtImageCache: ObservableObject {
    private let cache = NSCache<NSString, UIImage>()
    private var boxArt: Set<UUID> = []
    /// Bumped when a cover changes on disk (box art downloaded), so tiles redraw.
    @Published private(set) var revision = 0
    /// Games with no cover (all GBA / N64, some DS / PSP): don't re-read the disk every render.
    private var missing: Set<UUID> = []
    private let paths: SavePaths
    private let covers: CoverArtStore
    /// Games to read ahead, nearest first; each `prefetch` replaces the list.
    private var ahead: [UUID] = []
    private var inFlight: Set<UUID> = []
    private var reading = false
    /// Bumped whenever cached covers are dropped, so a read started before is not kept.
    private var generation = 0

    init(paths: SavePaths = SavePaths()) {
        self.paths = paths
        self.covers = CoverArtStore(paths: paths)
        cache.countLimit = 256
        // Decoded covers are big (box art is 600 pixels tall): cap the bitmaps, not only the count.
        cache.totalCostLimit = 96 << 20
    }

    func cover(for game: LibraryGame) -> CoverArt? {
        image(for: game).map { CoverArt(image: $0, isBoxArt: boxArt.contains(game.id)) }
    }

    func image(for game: LibraryGame) -> UIImage? {
        let key = game.id.uuidString as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }
        if missing.contains(game.id) { return nil }
        #if DEBUG
        LibraryWorkProbe.coverReads += 1
        if let test = TestBoxArt.image(for: game) {
            boxArt.insert(game.id)
            store(test, forKey: key)
            return test
        }
        #endif
        return keep(covers.decodedCover(forGameID: game.id), for: game.id)
    }

    /// Reads these games' covers ahead of time off the main thread, in order (nearest first).
    /// Covers already cached or known missing are skipped; nothing redraws, the covers are just
    /// ready when asked for.
    func prefetch(_ games: some Sequence<LibraryGame>) {
        ahead = games.map(\.id).filter { !isKnown($0) }
        guard !reading, !ahead.isEmpty else { return }
        reading = true
        Task { await readAhead() }
    }

    /// Reads ahead the covers within `reach` of `index` (either way), nearest first: the tiles
    /// or Cover Flow covers about to come into view.
    func prefetch(around index: Int, in games: [LibraryGame], reach: Int) {
        prefetch(CoverArtStore.prefetchOrder(around: index, count: games.count, reach: reach).map { games[$0] })
    }

    private func readAhead() async {
        defer {
            reading = false
            inFlight.removeAll()
        }
        // Decode up to 4 covers in parallel off the main thread so fast swipes stay ahead of
        // the viewport without saturating shared cores.
        let maxWorkers = 4
        await withTaskGroup(of: (UUID, Int, ReadCover).self) { group in
            var active = 0
            @MainActor func launchAvailable(into group: inout TaskGroup<(UUID, Int, ReadCover)>) {
                while active < maxWorkers, !ahead.isEmpty {
                    let id = ahead.removeFirst()
                    if isKnown(id) || inFlight.contains(id) { continue }
                    inFlight.insert(id)
                    active += 1
                    let started = generation
                    let paths = paths
                    #if DEBUG
                    LibraryWorkProbe.coverPrefetches += 1
                    #endif
                    group.addTask(priority: .utility) {
                        (id, started, Self.read(id, paths: paths))
                    }
                }
            }
            launchAvailable(into: &group)
            while let (id, started, decoded) = await group.next() {
                active -= 1
                inFlight.remove(id)
                if started == generation, !isKnown(id) {
                    #if DEBUG
                    if let test = decoded.test {
                        boxArt.insert(id)
                        store(test, forKey: id.uuidString as NSString)
                    } else {
                        keep(decoded.cover, for: id)
                    }
                    #else
                    keep(decoded.cover, for: id)
                    #endif
                }
                launchAvailable(into: &group)
            }
        }
    }

    /// One cover read off the main thread (or, in UI tests, the stand-in box art).
    private nonisolated static func read(_ id: UUID, paths: SavePaths) -> ReadCover {
        #if DEBUG
        if TestBoxArt.enabled {
            return ReadCover(cover: nil, test: TestBoxArt.image(forID: id)?.preparingForDisplay())
        }
        #endif
        return ReadCover(cover: CoverArtStore(paths: paths).decodedCover(forGameID: id))
    }

    private struct ReadCover: @unchecked Sendable {
        var cover: DecodedCover?
        var test: UIImage?
    }

    private func isKnown(_ id: UUID) -> Bool {
        missing.contains(id) || cache.object(forKey: id.uuidString as NSString) != nil
    }

    @discardableResult
    private func keep(_ decoded: DecodedCover?, for id: UUID) -> UIImage? {
        guard let decoded else {
            missing.insert(id)
            return nil
        }
        let image = UIImage(cgImage: decoded.image)
        if decoded.isBoxArt {
            boxArt.insert(id)
        } else {
            boxArt.remove(id)
        }
        store(image, forKey: id.uuidString as NSString)
        return image
    }

    private func store(_ image: UIImage, forKey key: NSString) {
        let pixels = image.size.width * image.scale * image.size.height * image.scale
        cache.setObject(image, forKey: key, cost: Int(pixels) * 4)
    }

    /// The player's pictures replaced covers: drop everything cached and redraw.
    func coversReplaced() {
        removeAll()
        revision += 1
    }

    /// A new cover was written for this game: drop the old one and redraw.
    func coverChanged(gameID: UUID) {
        remove(gameID: gameID)
        revision += 1
    }

    func remove(gameID: UUID) {
        generation += 1
        cache.removeObject(forKey: gameID.uuidString as NSString)
        boxArt.remove(gameID)
        missing.remove(gameID)
    }

    /// Covers can be written after a tile first renders (folder scan, import); retry then.
    func forgetMissing() {
        generation += 1
        missing.removeAll()
    }

    func removeAll() {
        generation += 1
        ahead.removeAll()
        cache.removeAllObjects()
        boxArt.removeAll()
        missing.removeAll()
    }
}

#if DEBUG
/// UI tests (`-RetroPlayTestBoxArt YES`): every game gets box art the size downloaded art is
/// stored at (600 pixels tall, JPEG), busy with detail like a real cover, so the library is
/// measured with real-sized pictures without any real game's art. Read as a stored cover is
/// (`UIImage(data:)`, decoded when first drawn).
enum TestBoxArt {
    static let enabled = UserDefaults.standard.bool(forKey: "RetroPlayTestBoxArt")

    static func image(for game: LibraryGame) -> UIImage? {
        image(forID: game.id)
    }

    static func image(forID id: UUID) -> UIImage? {
        guard enabled else { return nil }
        let size = CGSize(width: 346, height: 600)
        var seed = UInt64(truncatingIfNeeded: id.hashValue) | 1
        func next() -> CGFloat {
            seed ^= seed << 13; seed ^= seed >> 7; seed ^= seed << 17
            return CGFloat(seed % 10_000) / 10_000
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: size, format: format).image { context in
            let cg = context.cgContext
            UIColor(hue: next(), saturation: 0.7, brightness: 0.5, alpha: 1).setFill()
            cg.fill(CGRect(origin: .zero, size: size))
            // Thousands of small shapes: JPEG keeps the detail, so the file and its decoding
            // cost what a photographed cover does.
            for _ in 0..<6000 {
                UIColor(hue: next(), saturation: next(), brightness: next(), alpha: 1).setFill()
                cg.fillEllipse(in: CGRect(x: next() * size.width, y: next() * size.height,
                                          width: 2 + next() * 9, height: 2 + next() * 9))
            }
        }
        return drawn.jpegData(compressionQuality: 0.82).flatMap { UIImage(data: $0) }
    }
}
#endif
