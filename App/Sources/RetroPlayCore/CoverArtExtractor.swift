// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// Local-only cover bytes from a game file. Never fetches a network resource.
public enum CoverArtExtractor: Sendable {
    public static func extractImageData(from fileURL: URL, system: SystemID) -> Data? {
        switch system {
        case .psp:
            return extractPSP(from: fileURL)
        case .nds:
            return extractNDSBannerPNG(from: fileURL)
        case .gba, .n64, .nes, .snes, .genesis, .atari7800, .ps1:
            return nil
        }
    }

    // MARK: - PSP (PBP header or ISO9660 ICON0.PNG)

    private static func extractPSP(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let magic = try? handle.read(upToCount: 4), magic.count == 4 else { return nil }
        if magic == Data([0x00, 0x50, 0x42, 0x50]) { // \0PBP
            let slice = PSPProductIDExtractor.readPBPSection(handle: handle, index: 1, minSize: 9, maxSize: 512_000)
            return slice.flatMap { isPNG($0) ? $0 : nil }
        }
        if magic == Data("CISO".utf8) { return nil }
        guard (try? handle.seek(toOffset: 0)) != nil,
              let image = DiscImage(handle: handle),
              let bytes = PSPProductIDExtractor.readISOFile(named: "ICON0.PNG", from: image, maxSize: 512_000),
              bytes.count > 8, isPNG(bytes)
        else { return nil }
        return bytes
    }

    // MARK: - NDS banner → 32×32 PNG

    private static func extractNDSBannerPNG(from url: URL) -> Data? {
        guard let data = try? Data(contentsOf: url, options: [.mappedIfSafe]), data.count >= 0x6C else {
            return nil
        }
        let bannerOffset = Int(data.u32LE(at: 0x68))
        guard bannerOffset > 0, bannerOffset + 0x240 <= data.count else { return nil }
        let bitmap = data.subdata(in: (bannerOffset + 0x20)..<(bannerOffset + 0x220))
        let palette = data.subdata(in: (bannerOffset + 0x220)..<(bannerOffset + 0x240))
        guard let png = ndsBannerPNG(bitmap: bitmap, palette: palette) else { return nil }
        return png
    }

    private static func ndsBannerPNG(bitmap: Data, palette: Data) -> Data? {
        var rgba = [UInt8](repeating: 0, count: 32 * 32 * 4)
        var colors = [(UInt8, UInt8, UInt8)](repeating: (0, 0, 0), count: 16)
        for i in 0..<16 {
            let entry = UInt16(palette[i * 2]) | (UInt16(palette[i * 2 + 1]) << 8)
            let r = UInt8(((entry & 0x1F) * 255) / 31)
            let g = UInt8((((entry >> 5) & 0x1F) * 255) / 31)
            let b = UInt8((((entry >> 10) & 0x1F) * 255) / 31)
            colors[i] = (r, g, b)
        }
        // 4×4 tiles of 8×8, 4bpp.
        for tileY in 0..<4 {
            for tileX in 0..<4 {
                let tileIndex = tileY * 4 + tileX
                let tileOff = tileIndex * 32
                for py in 0..<8 {
                    for px in 0..<8 {
                        let pixelIndex = py * 8 + px
                        let byte = bitmap[tileOff + pixelIndex / 2]
                        let nibble = pixelIndex % 2 == 0 ? byte & 0x0F : byte >> 4
                        let x = tileX * 8 + px
                        let y = tileY * 8 + py
                        let dest = (y * 32 + x) * 4
                        if nibble == 0 {
                            rgba[dest + 3] = 0
                        } else {
                            let c = colors[Int(nibble)]
                            rgba[dest] = c.0
                            rgba[dest + 1] = c.1
                            rgba[dest + 2] = c.2
                            rgba[dest + 3] = 255
                        }
                    }
                }
            }
        }
        return CoverArtPNG.encodeRGBA(width: 32, height: 32, pixels: rgba)
    }

    private static func isPNG(_ data: Data) -> Bool {
        data.count >= 8 && data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }
}
