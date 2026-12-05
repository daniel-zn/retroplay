// SPDX-License-Identifier: GPL-3.0-or-later
import UIKit
import SwiftUI
import RetroPlayCore

/// Cover art, or — for the many games without one — a cartridge-style label:
/// system-coloured gradient, scanlines, and the game's name in the app font.
struct GameArtworkView: View {
    let game: LibraryGame
    var artwork: UIImage?
    /// Box art already has the cover's shape and fills it; icons from the game file are fitted.
    var isBoxArt = false
    var cornerRadius: CGFloat = 12
    /// Label title size; tiles use the default, wide cards go larger.
    var labelTitleSize: CGFloat = 13
    /// Draws only the system background without the title (cached as a per-system template).
    var omitLabelTitle = false

    @Environment(\.colorScheme) private var colorScheme

    /// One 1×3 scanline tile, repeated by SwiftUI instead of stroking dozens of paths per tile.
    private static let scanlineTile: Image = {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let ui = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 3), format: format).image { ctx in
            UIColor.black.withAlphaComponent(0.14).setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return Image(uiImage: ui)
    }()

    var body: some View {
        Color.clear
            .overlay {
                if let artwork, isBoxArt {
                    Image(uiImage: artwork)
                        .resizable()
                        .interpolation(.medium)
                        .scaledToFill()
                } else {
                    // No box art: the system's own package, with the game's icon or title in it.
                    PackageFront(package: RetailPackage.of(game.systemID)) {
                        if let artwork {
                            artworkImage(artwork)
                        } else {
                            labelArt
                        }
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(RetroPlayTheme.cardStroke(for: colorScheme), lineWidth: 1)
            }
    }

    /// Disc and cartridge icons are rarely the tile's shape (PSP ICON0 is 144×80, the DS
    /// banner icon 32×32), so show the whole icon over a blurred fill of itself instead of
    /// cropping it. Tiny pixel-art icons scale with nearest-neighbour so they stay crisp.
    private func artworkImage(_ image: UIImage) -> some View {
        let pixels = max(image.size.width, image.size.height) * image.scale
        let interpolation: Image.Interpolation = pixels <= 64 ? .none : .medium
        // The fitted icon sets the size; the fill sits behind it as a background so it
        // can't grow the tile (in a ZStack it would, and the "fit" would crop again).
        return Image(uiImage: image)
            .resizable()
            .interpolation(interpolation)
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background {
                Image(uiImage: image)
                    .resizable()
                    .interpolation(interpolation)
                    .scaledToFill()
                    .blur(radius: 14, opaque: true)
                    .opacity(0.8)
                    .accessibilityHidden(true)
            }
    }

    private var labelArt: some View {
        ZStack(alignment: .topLeading) {
            LinearGradient(
                colors: [
                    RetroPlayTheme.systemTint(game.systemID).opacity(0.9),
                    RetroPlayTheme.systemShade(game.systemID)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Self.scanlineTile
                .resizable(resizingMode: .tile)
            if !omitLabelTitle {
                VStack(alignment: .leading, spacing: 0) {
                    Spacer(minLength: 4)
                    // Drawn into the art, so sized to the tile rather than Dynamic Type (the
                    // title under the tile grows instead); at larger text sizes a long word
                    // would otherwise break mid-word.
                    Text(game.displayName)
                        .font(RetroPlayFont.fixed(labelTitleSize + 3))
                        .foregroundStyle(.white)
                        .lineSpacing(0)
                        .lineLimit(4)
                        .minimumScaleFactor(0.6)
                        .allowsTightening(true)
                        .multilineTextAlignment(.leading)
                        .shadow(color: .black.opacity(0.5), radius: 0, x: 1, y: 1)
                }
                .padding(8)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
    }
}

/// Small system pill ("GBA", "N64", …).
struct SystemBadge: View {
    let system: SystemID

    var body: some View {
        Text(system.shortName)
            .font(RetroPlayFont.sized(10, relativeTo: .caption2))
            .foregroundStyle(RetroPlayTheme.systemTint(system))
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .background { Capsule().fill(RetroPlayTheme.systemTint(system).opacity(0.16)) }
            .accessibilityHidden(true)
    }
}

struct GameTileView: View {
    let game: LibraryGame
    var cover: CoverArt?
    /// Most recent save state, used as "last played" (Play auto-saves on exit).
    var lastPlayed: Date?

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            // Every tile has the same square slot, so rows line up whatever the systems; the
            // cover stands on its bottom edge in its real shape, like boxes on a shelf.
            Color.clear
                .aspectRatio(1, contentMode: .fit)
                .overlay(alignment: .bottom) {
                    GameArtworkView(
                        game: game,
                        artwork: cover?.image,
                        isBoxArt: cover?.isBoxArt ?? false,
                        cornerRadius: 8
                    )
                    .aspectRatio(CoverArt.aspect(cover, game: game), contentMode: .fit)
                    // Cast the shadow from a plain rounded rectangle behind the opaque cover
                    // so Core Animation skips rasterizing the cover subtree offscreen per tile.
                    .background {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(RetroPlayTheme.card(for: colorScheme))
                            .shadow(color: .black.opacity(colorScheme == .dark ? 0.4 : 0.12), radius: 6, y: 3)
                    }
                }

            Text(game.displayName)
                .font(RetroPlayFont.subheadline)
                .foregroundStyle(RetroPlayTheme.primaryText(for: colorScheme))
                .lineLimit(2)
                .lineSpacing(0)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(subtitle)
                .font(RetroPlayFont.caption)
                .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
        .accessibilityHidden(true)
    }

    private var subtitle: String {
        if let lastPlayed {
            return lastPlayed.formatted(.relative(presentation: .named, unitsStyle: .abbreviated))
        }
        return game.systemID.shortName
    }
}

extension View {
    /// Shared VoiceOver label, hint and optional Delete action for a library game item.
    @ViewBuilder
    func libraryGameAccessibility(
        _ game: LibraryGame,
        missing: Bool,
        onRequestDelete: ((LibraryGame) -> Void)?
    ) -> some View {
        let base = accessibilityLabel(
            missing
                ? "\(game.displayName), \(game.systemID.displayName), file missing"
                : "\(game.displayName), \(game.systemID.displayName)"
        )
        .accessibilityHint(missing ? "The game file was removed in Files" : "Starts the game")
        if let onRequestDelete {
            base.accessibilityAction(named: "Delete") { onRequestDelete(game) }
        } else {
            base
        }
    }
}

/// Shared long-press menu items for a library game (grid and Cover Flow).
@MainActor
@ViewBuilder
func libraryGameContextMenu(
    _ game: LibraryGame,
    played: Bool,
    onSelect: @escaping (LibraryGame) -> Void,
    onRequestDelete: ((LibraryGame) -> Void)?
) -> some View {
    Button { onSelect(game) } label: {
        Label(played ? "Continue" : "Play", systemImage: "play.fill")
    }
    if let onRequestDelete {
        Button(role: .destructive) { onRequestDelete(game) } label: {
            Label("Delete", systemImage: "trash")
        }
    }
}

/// Where a tile's cover is drawn: its square slot at the top, the cover standing on the slot's
/// bottom edge in its own shape. The long press lifts just this.
struct GameTileCoverOutline: Shape {
    let aspect: CGFloat

    func path(in rect: CGRect) -> Path {
        let side = rect.width
        let size = aspect >= 1 ? CGSize(width: side, height: side / aspect) : CGSize(width: side * aspect, height: side)
        let cover = CGRect(x: rect.minX + (side - size.width) / 2, y: rect.minY + side - size.height,
                           width: size.width, height: size.height)
        return Path(roundedRect: cover, cornerRadius: 8, style: .continuous)
    }
}
