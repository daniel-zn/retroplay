// SPDX-License-Identifier: GPL-3.0-or-later
import Compression
import Foundation

/// Synthetic PSP PARAM.SFO, PBP, ISO 9660 and CSO disc images shared by Core tests.
enum DiscImageFixtures {
    static func u16LE(_ value: UInt16) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    static func u32LE(_ value: UInt32) -> Data {
        withUnsafeBytes(of: value.littleEndian) { Data($0) }
    }

    /// Builds a valid PARAM.SFO table with UTF-8 string entries.
    static func makeParamSFO(entries: [(String, String)]) -> Data {
        var keys = Data(), values = Data(), table = Data()
        for (key, value) in entries {
            let valueBytes = Data((value + "\0").utf8)
            table += u16LE(UInt16(keys.count)) + Data([0x04, 0x02])
                + u32LE(UInt32(valueBytes.count)) + u32LE(UInt32(valueBytes.count)) + u32LE(UInt32(values.count))
            keys += Data((key + "\0").utf8)
            values += valueBytes
        }
        while keys.count % 4 != 0 { keys.append(0) }
        let keyOffset = 20 + table.count
        let valueOffset = keyOffset + keys.count
        return Data([0x00, 0x50, 0x53, 0x46, 0x01, 0x01, 0x00, 0x00])
            + u32LE(UInt32(keyOffset)) + u32LE(UInt32(valueOffset)) + u32LE(UInt32(entries.count))
            + table + keys + values
    }

    static func makeParamSFO(discID: String) -> Data {
        makeParamSFO(entries: [("DISC_ID", discID)])
    }

    /// Builds a PBP container holding optional PARAM.SFO (slot 0) and ICON0.PNG (slot 1).
    static func makePBP(sfo: Data = Data(), icon0: Data = Data()) -> Data {
        let header: UInt32 = 40
        let sfoEnd = header + UInt32(sfo.count)
        let icon0End = sfoEnd + UInt32(icon0.count)
        var pbp = Data([0x00, 0x50, 0x42, 0x50, 0x00, 0x00, 0x01, 0x00])
        for offset in [header, sfoEnd, icon0End, icon0End, icon0End, icon0End, icon0End, icon0End] {
            pbp.append(u32LE(offset))
        }
        pbp.append(sfo)
        pbp.append(icon0)
        return pbp
    }

    static func isoDirectoryRecord(name: String, lba: UInt32, size: UInt32, isDir: Bool) -> Data {
        let nameBytes = name == "\0" ? Data([0]) : Data(name.utf8)
        var rec = Data(repeating: 0, count: 33)
        rec.replaceSubrange(2..<6, with: u32LE(lba))
        rec.replaceSubrange(10..<14, with: u32LE(size))
        rec[25] = isDir ? 0x02 : 0x00
        rec[32] = UInt8(nameBytes.count)
        rec.append(nameBytes)
        if rec.count % 2 == 1 { rec.append(0) }
        rec[0] = UInt8(rec.count)
        return rec
    }

    /// PVD -> root (sector 20) -> PSP_GAME (sector 21) -> PARAM.SFO (sector 22), or a file in root.
    static func makeISO(
        sfo: Data? = nil,
        rootFile: (name: String, data: Data)? = nil,
        pspGameDirectorySize: UInt32 = 2048,
        sectors: Int = 32
    ) -> Data {
        let sector = 2048
        var iso = Data(repeating: 0, count: sector * sectors)
        let pvd = 16 * sector
        iso[pvd] = 1
        iso.replaceSubrange((pvd + 1)..<(pvd + 6), with: Data("CD001".utf8))
        iso.replaceSubrange((pvd + 156 + 2)..<(pvd + 156 + 6), with: u32LE(20))
        iso.replaceSubrange((pvd + 156 + 10)..<(pvd + 156 + 14), with: u32LE(UInt32(sector)))
        if let rootFile {
            let name = rootFile.name.contains(";") ? rootFile.name : "\(rootFile.name);1"
            let rec = isoDirectoryRecord(name: name, lba: 22, size: UInt32(rootFile.data.count), isDir: false)
            iso.replaceSubrange((20 * sector)..<(20 * sector + rec.count), with: rec)
            iso.replaceSubrange((22 * sector)..<(22 * sector + rootFile.data.count), with: rootFile.data)
        } else if let sfo {
            let pspGame = isoDirectoryRecord(name: "PSP_GAME", lba: 21, size: pspGameDirectorySize, isDir: true)
            iso.replaceSubrange((20 * sector)..<(20 * sector + pspGame.count), with: pspGame)
            let param = isoDirectoryRecord(name: "PARAM.SFO;1", lba: 22, size: UInt32(sfo.count), isDir: false)
            iso.replaceSubrange((21 * sector)..<(21 * sector + param.count), with: param)
            iso.replaceSubrange((22 * sector)..<(22 * sector + sfo.count), with: sfo)
        }
        return iso
    }

    static func compress(_ raw: Data, _ algorithm: compression_algorithm) -> Data? {
        var out = [UInt8](repeating: 0, count: raw.count * 2)
        let n = raw.withUnsafeBytes { src in
            compression_encode_buffer(&out, out.count, src.bindMemory(to: UInt8.self).baseAddress!, raw.count, nil, algorithm)
        }
        return n > 0 ? Data(out.prefix(n)) : nil
    }

    /// Builds a CISO v1/v2 container; `blockKind` chooses 0=stored, 1=deflate, 2=LZ4 (v2 only).
    static func makeCSO(
        _ iso: Data,
        blockSize: Int = 2048,
        version: UInt8 = 1,
        align: UInt8 = 0,
        blockKind: (Int) -> Int
    ) -> Data {
        let blocks = iso.count / blockSize
        let headerAndIndex = 24 + (blocks + 1) * 4
        let unit = 1 << Int(align)
        func padding(after length: Int) -> Int { (unit - (headerAndIndex + length) % unit) % unit }
        var body = Data(), index: [UInt32] = []
        for b in 0..<blocks {
            body.append(Data(count: padding(after: body.count)))
            let offset = UInt32((headerAndIndex + body.count) >> Int(align))
            let raw = iso.subdata(in: (b * blockSize)..<((b + 1) * blockSize))
            let kind = blockKind(b)
            let lz4 = kind == 2 && version >= 2
            let packed = kind == 0 ? nil : compress(raw, lz4 ? COMPRESSION_LZ4_RAW : COMPRESSION_ZLIB)
            if let packed, packed.count + padding(after: body.count + packed.count) < blockSize,
               !lz4 || padding(after: body.count + packed.count) == 0 {
                index.append(lz4 ? offset | 0x8000_0000 : offset)
                body.append(packed)
            } else {
                index.append(version >= 2 ? offset : offset | 0x8000_0000)
                body.append(raw)
            }
        }
        body.append(Data(count: padding(after: body.count)))
        index.append(UInt32((headerAndIndex + body.count) >> Int(align)))
        var cso = Data("CISO".utf8)
        cso.append(u32LE(24))
        cso.append(u32LE(UInt32(iso.count)))
        cso.append(u32LE(0))
        cso.append(u32LE(UInt32(blockSize)))
        cso.append(contentsOf: [version, align, 0, 0])
        for entry in index { cso.append(u32LE(entry)) }
        cso.append(body)
        return cso
    }

    static func makeCSO(_ iso: Data, align: UInt8, storedBlocks: Set<Int>) -> Data {
        makeCSO(iso, blockSize: 2048, version: 1, align: align) { storedBlocks.contains($0) ? 0 : 1 }
    }
}
