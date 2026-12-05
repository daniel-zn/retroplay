// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// How the library orders games when not searching.
public enum LibrarySort: String, CaseIterable, Identifiable, Sendable {
    case recentlyPlayed
    case name
    case recentlyAdded

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .recentlyPlayed: return "Recently Played"
        case .name: return "Name"
        case .recentlyAdded: return "Recently Added"
        }
    }

    public var symbol: String {
        switch self {
        case .recentlyPlayed: return "clock"
        case .name: return "textformat"
        case .recentlyAdded: return "calendar.badge.plus"
        }
    }

    public func sorted(_ games: [LibraryGame], lastPlayed: [UUID: Date]) -> [LibraryGame] {
        switch self {
        case .name:
            return games.sorted {
                $0.displayName.localizedStandardCompare($1.displayName) == .orderedAscending
            }
        case .recentlyAdded:
            return games.sorted { $0.dateAdded > $1.dateAdded }
        case .recentlyPlayed:
            // Played games first (newest first), then the rest by date added.
            return games.sorted { a, b in
                switch (lastPlayed[a.id], lastPlayed[b.id]) {
                case let (x?, y?): return x > y
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return a.dateAdded > b.dateAdded
                }
            }
        }
    }
}
