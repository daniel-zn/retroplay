// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import RetroPlayCore

/// Library filter tabs: All, then each system alphabetically by its chip title
/// (7800, GBA, Genesis, N64, NDS, NES, PS1, PSP, SNES). `allCases` is the chip order.
public enum SystemTab: String, CaseIterable, Identifiable, Sendable {
    case all
    case atari7800
    case gba
    case genesis
    case n64
    case nds
    case nes
    case ps1
    case psp
    case snes

    public var id: String { rawValue }

    public var title: String { systemID?.shortName ?? "All" }

    public var systemID: SystemID? { SystemID(rawValue: rawValue) }
}
