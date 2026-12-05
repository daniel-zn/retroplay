// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// User-imported library entry. Paths are always inside the app sandbox after import.
public struct LibraryGame: Identifiable, Codable, Sendable, Equatable, Hashable {
    public let id: UUID
    public var displayName: String
    public var systemID: SystemID
    /// Relative path under the app's Documents/Games directory — never a hardcoded sample ROM.
    public var relativePath: String
    public var dateAdded: Date
    /// PSP product/title ID in SAVEDATA folder form (e.g. `ULUS12345`). Nil when unknown.
    public var pspProductID: String?

    public init(
        id: UUID = UUID(),
        displayName: String,
        systemID: SystemID,
        relativePath: String,
        dateAdded: Date = Date(),
        pspProductID: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.systemID = systemID
        self.relativePath = relativePath
        self.dateAdded = dateAdded
        self.pspProductID = pspProductID.flatMap { Self.normalizedPSPProductID($0) }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        displayName = try container.decode(String.self, forKey: .displayName)
        systemID = try container.decode(SystemID.self, forKey: .systemID)
        relativePath = try container.decode(String.self, forKey: .relativePath)
        dateAdded = try container.decode(Date.self, forKey: .dateAdded)
        let rawID = try container.decodeIfPresent(String.self, forKey: .pspProductID)
        pspProductID = rawID.flatMap { Self.normalizedPSPProductID($0) }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(displayName, forKey: .displayName)
        try container.encode(systemID, forKey: .systemID)
        try container.encode(relativePath, forKey: .relativePath)
        try container.encode(dateAdded, forKey: .dateAdded)
        try container.encodeIfPresent(pspProductID, forKey: .pspProductID)
    }

    private enum CodingKeys: String, CodingKey {
        case id, displayName, systemID, relativePath, dateAdded, pspProductID
    }

    private static func normalizedPSPProductID(_ raw: String) -> String? {
        PSPProductIDNormalizer.normalize(raw)
    }
}

/// Stub importer: classifies by extension and records sandbox-relative paths.
/// Wire to UIDocumentPicker / `.fileImporter` in the app target — do not invent ROM URLs.
public struct ROMImporter: Sendable {
    public init() {}

    public func classify(fileExtension: String) -> SystemID? {
        SystemRegistry.system(forFileExtension: fileExtension)
    }

    /// Build a library row after the app has copied a user-picked file into the sandbox.
    public func makeLibraryEntry(
        originalFileName: String,
        sandboxRelativePath: String,
        fileExtension: String,
        sandboxFileURL: URL? = nil
    ) throws -> LibraryGame {
        // Shared extensions (iso / chd / pbp / bin) are decided by the file's contents.
        let detected = sandboxFileURL.map {
            DiscSniffer.system(forFileAt: $0, fileExtension: fileExtension)
        } ?? classify(fileExtension: fileExtension)
        guard let system = detected else {
            let reason: String
            switch fileExtension.lowercased() {
            case "bin": reason = "\(originalFileName) is neither a Genesis game nor a PlayStation disc"
            case "exe": reason = "\(originalFileName) isn't a PlayStation program"
            default: reason = "Unsupported extension: \(fileExtension)"
            }
            throw EmulatorCoreError.romLoadFailed(reason)
        }
        let name = Self.displayName(fromFileName: originalFileName)
        var pspProductID: String?
        if system == .psp, let sandboxFileURL {
            if case .found(let id) = PSPProductIDExtractor.extract(from: sandboxFileURL) {
                pspProductID = id
            }
        }
        return LibraryGame(
            displayName: name.isEmpty ? originalFileName : name,
            systemID: system,
            relativePath: sandboxRelativePath,
            pspProductID: pspProductID
        )
    }

    /// Library title from a ROM file name: drops the extension, region/revision tags
    /// such as "(USA)" or "[!]" and disc product codes such as "ULUS10238", and moves a
    /// trailing article to the front ("Legend of Zelda, The - …" → "The Legend of Zelda - …").
    /// Falls back to the bare file name when cleaning would leave nothing.
    public static func displayName(fromFileName fileName: String) -> String {
        let base = (fileName as NSString).deletingPathExtension
        if !base.isEmpty, !TitleCleanup.mayChange(base) { return base }
        var name = base.replacingOccurrences(of: "_", with: " ")
        // Each pattern runs only on a name it can change: the library cleans every row's name
        // at launch, and running all four on 2,000 names took ~90 ms of the main thread.
        if name.contains(where: { $0 == "(" || $0 == "[" }) {
            name = TitleCleanup.bracketed.replace(name, with: "")
        }
        if TitleCleanup.hasDigitRun(name, 5) {
            name = TitleCleanup.productID.replace(name, with: "")
        }
        if name.contains("  ") || name.contains(where: { $0.isWhitespace && $0 != " " }) {
            name = TitleCleanup.whitespace.replace(name, with: " ")
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: " -"))
        if name.contains(", "), let match = name.firstMatch(of: /^(.+?), (The|A|An)(\s+-\s+.*|:.*)?$/) {
            name = "\(match.2) \(match.1)\(match.3 ?? "")"
        }
        if !name.isEmpty { return name }
        return base.isEmpty ? fileName : base
    }

    /// Whether `displayName(fromFileName:)` could change a file base name (already without its extension).
    static func titleMayChange(_ base: String) -> Bool {
        TitleCleanup.mayChange(base)
    }
}

/// `displayName(fromFileName:)`'s patterns, compiled once.
private enum TitleCleanup {
    static let bracketed = try! NSRegularExpression(pattern: #"\s*[\(\[][^\)\]]*[\)\]]"#)
    static let productID = try! NSRegularExpression(pattern: #"(?i)\b[A-Z]{4}[-_ ]?\d{5}\b"#)
    static let whitespace = try! NSRegularExpression(pattern: #"\s+"#)

    /// Whether any step below could change `base`: one pass over UTF-8 bytes for ASCII
    /// strings (falling back to Unicode scalars when any non-ASCII byte appears), so a clean
    /// name (most of them) skips the rest without ICU property lookups.
    static func mayChange(_ base: String) -> Bool {
        let utf8 = base.utf8
        guard let first = utf8.first, let last = utf8.last else { return false }
        if first == 0x20 || first == 0x2D || last == 0x20 || last == 0x2D {
            return true
        }
        var digits = 0
        var previousSpace = false
        for byte in utf8 {
            if byte >= 0x80 {
                return mayChangeUnicode(base)
            }
            switch byte {
            case 0x5F, 0x28, 0x5B, 0x2C: // '_', '(', '[', ','
                return true
            case 0x20: // ' '
                if previousSpace { return true }
                previousSpace = true
                digits = 0
            case 0x09...0x0D: // ASCII whitespace (\t, \n, \v, \f, \r)
                return true
            case 0x30...0x39: // '0'...'9'
                previousSpace = false
                digits += 1
                if digits >= 5 { return true }
            default:
                previousSpace = false
                digits = 0
            }
        }
        return false
    }

    private static func mayChangeUnicode(_ base: String) -> Bool {
        let scalars = base.unicodeScalars
        var digits = 0
        var previousSpace = false
        for scalar in scalars {
            switch scalar {
            case "_", "(", "[", ",":
                return true
            case " ":
                if previousSpace { return true }
                previousSpace = true
                digits = 0
                continue
            default:
                if scalar.properties.isWhitespace { return true }
            }
            previousSpace = false
            digits = scalar.properties.numericType != nil ? digits + 1 : 0
            if digits >= 5 { return true }
        }
        return false
    }

    /// Whether `text` has `length` digits in a row (a product ID has five).
    static func hasDigitRun(_ text: String, _ length: Int) -> Bool {
        var run = 0
        for character in text {
            run = character.isNumber ? run + 1 : 0
            if run >= length { return true }
        }
        return false
    }
}

private extension NSRegularExpression {
    func replace(_ text: String, with template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }
}
