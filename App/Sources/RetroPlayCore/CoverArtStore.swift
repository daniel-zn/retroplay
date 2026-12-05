// SPDX-License-Identifier: GPL-3.0-or-later
import CoreGraphics
import Foundation
import ImageIO

/// A cover decoded off the main thread (`CoverArtStore.decodedCover`). The image is never
/// changed after it is made, so it can be handed to the main thread.
public struct DecodedCover: @unchecked Sendable {
    public let image: CGImage
    /// Downloaded box art or the player's own picture (drawn edge to edge).
    public let isBoxArt: Bool
}

/// Cover art for library games, kept in Application Support/Covers so Files does not show it:
/// art read from the game file itself, or box art downloaded by `BoxArtDownloader`.
/// Not marked Sendable: holds FileManager and is used from the main-actor UI / LibraryStore.
public struct CoverArtStore {
    public enum Origin: String, Sendable {
        case rom
        /// Box art from the libretro thumbnail server; preferred over art from the game file.
        case boxArt
        /// A picture the player added for the game (`CustomCovers`); nothing replaces it.
        case custom
        /// Marker written by the removed Todo-1 screenshot fallback.
        case frame
    }

    private let fileManager: FileManager
    public let coversDirectoryURL: URL

    /// Resolves the covers folder the same way as `SavePaths` for the given roots.
    public init(
        fileManager: FileManager = .default,
        documentsDirectoryURL: URL? = nil,
        supportDirectoryURL: URL? = nil
    ) {
        self.init(
            fileManager: fileManager,
            paths: SavePaths(
                fileManager: fileManager,
                documentsURL: documentsDirectoryURL,
                supportURL: supportDirectoryURL
            )
        )
    }

    public init(fileManager: FileManager = .default, paths: SavePaths) {
        self.fileManager = fileManager
        self.coversDirectoryURL = paths.coversDirectory
    }

    public func coverURL(forGameID id: UUID) -> URL {
        coversDirectoryURL.appendingPathComponent("\(id.uuidString).jpg")
    }

    public func originURL(forGameID id: UUID) -> URL {
        coversDirectoryURL.appendingPathComponent("\(id.uuidString).origin")
    }

    public func hasCover(forGameID id: UUID) -> Bool {
        fileManager.fileExists(atPath: coverURL(forGameID: id).path)
    }

    /// Legacy covers (no marker) and ROM artwork remain visible. Files left by
    /// the removed screenshot fallback stay identifiable for cleanup but are
    /// never returned to the library UI.
    public func displayableCoverURL(forGameID id: UUID) -> URL? {
        let url = coverURL(forGameID: id)
        guard origin(forGameID: id) != .frame,
              fileManager.fileExists(atPath: url.path)
        else { return nil }
        return url
    }

    /// The game's cover read and decoded, ready to draw (nothing left to decode when it is
    /// first drawn), with whether it is a whole box cover. For reading covers ahead of time off
    /// the main thread; nil when the game shows no cover.
    public func decodedCover(forGameID id: UUID) -> DecodedCover? {
        let origin = origin(forGameID: id)
        guard origin != .frame else { return nil }
        let url = coverURL(forGameID: id)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(
                  source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
        else { return nil }
        return DecodedCover(image: image, isBoxArt: origin == .boxArt || origin == .custom)
    }

    /// For reading covers ahead: the indices within `reach` of `index`, nearest first, the
    /// following one before the one before at each distance.
    public static func prefetchOrder(around index: Int, count: Int, reach: Int) -> [Int] {
        guard count > 0 else { return [] }
        let index = min(max(index, 0), count - 1)
        var order = [index]
        for step in 1...max(reach, 1) {
            if index + step < count { order.append(index + step) }
            if index - step >= 0 { order.append(index - step) }
        }
        return order
    }

    public func origin(forGameID id: UUID) -> Origin? {
        guard let raw = try? String(contentsOf: originURL(forGameID: id), encoding: .utf8) else {
            return nil
        }
        return Origin(rawValue: raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func ensureDirectory() throws {
        try fileManager.createDirectory(at: coversDirectoryURL, withIntermediateDirectories: true)
    }

    public func removeCover(forGameID id: UUID) throws {
        let cover = coverURL(forGameID: id)
        if fileManager.fileExists(atPath: cover.path) {
            try fileManager.removeItem(at: cover)
        }
        let origin = originURL(forGameID: id)
        if fileManager.fileExists(atPath: origin.path) {
            try fileManager.removeItem(at: origin)
        }
    }

    /// Install cover from the imported game file when it already contains art.
    @discardableResult
    public func installFromGameFile(gameID: UUID, fileURL: URL, system: SystemID) throws -> Bool {
        // Downloaded box art and the player's own picture are better covers; a re-scan of the
        // file mustn't replace them.
        guard ![.boxArt, .custom].contains(origin(forGameID: gameID)),
              let payload = CoverArtExtractor.extractImageData(from: fileURL, system: system),
              let jpeg = CoverArtJPEG.jpegData(fromImageFile: payload)
        else {
            return false
        }
        try write(jpeg, origin: .rom, forGameID: gameID)
        return true
    }

    /// Downloaded box art (any image format), stored as a JPEG at most `maxPixels` tall.
    @discardableResult
    public func installBoxArt(_ imageData: Data, forGameID id: UUID, maxPixels: Int = 600) throws -> Bool {
        guard origin(forGameID: id) != .custom,
              let jpeg = CoverArtJPEG.jpegData(fromImageFile: imageData, maxPixels: maxPixels) else {
            return false
        }
        try write(jpeg, origin: .boxArt, forGameID: id)
        return true
    }

    /// The player's own picture for a game (any image format), stored as a JPEG.
    @discardableResult
    public func installCustom(_ imageData: Data, forGameID id: UUID, maxPixels: Int = 1000) throws -> Bool {
        guard let jpeg = CoverArtJPEG.jpegData(fromImageFile: imageData, maxPixels: maxPixels) else {
            return false
        }
        try write(jpeg, origin: .custom, forGameID: id)
        return true
    }

    /// When the cover file was last written, to tell whether a picture in Games/ is newer.
    public func coverModified(forGameID id: UUID) -> Date? {
        (try? fileManager.attributesOfItem(atPath: coverURL(forGameID: id).path))?[.modificationDate] as? Date
    }

    private func write(_ jpeg: Data, origin: Origin, forGameID id: UUID) throws {
        try ensureDirectory()
        try jpeg.write(to: coverURL(forGameID: id), options: [.atomic])
        try origin.rawValue.write(to: originURL(forGameID: id), atomically: true, encoding: .utf8)
    }
}

enum CoverArtJPEG {
    static func encode(_ image: CGImage, type: CFString, options: CFDictionary? = nil) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, image, options)
        return CGImageDestinationFinalize(dest) ? (data as Data) : nil
    }

    static func jpegData(from image: CGImage, quality: CGFloat = 0.82) -> Data? {
        encode(image, type: "public.jpeg" as CFString, options: [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    }

    static func jpegData(fromImageFile payload: Data, maxPixels: Int? = nil) -> Data? {
        guard let source = CGImageSourceCreateWithData(payload as CFData, nil) else { return nil }
        let image: CGImage? = if let maxPixels {
            // Decodes straight to the smaller size; box art scans can be 2000+ px.
            CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceCreateThumbnailWithTransform: true,
            ] as CFDictionary)
        } else {
            CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        return image.flatMap { jpegData(from: $0) }
    }
}

/// Encodes extracted pixel buffers to PNG without touching the network.
enum CoverArtPNG {
    static func encodeRGBA(width: Int, height: Int, pixels: [UInt8]) -> Data? {
        guard width > 0, height > 0, pixels.count == width * height * 4 else { return nil }
        var pixels = pixels
        return pixels.withUnsafeMutableBytes { raw -> Data? in
            guard let base = raw.baseAddress,
                  let context = CGContext(
                      data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ),
                  let image = context.makeImage()
            else { return nil }
            return CoverArtJPEG.encode(image, type: "public.png" as CFString)
        }
    }
}
