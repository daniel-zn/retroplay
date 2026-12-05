// SPDX-License-Identifier: GPL-3.0-or-later
import SwiftUI

/// The system's empty state, in the app's fonts with the title glitch.
struct RetroPlayUnavailableView: View {
    let title: String
    let systemImage: String
    let description: String

    var body: some View {
        ContentUnavailableView {
            Label {
                Text(title)
                    .font(RetroPlayFont.titleFace(.title3))
                    .retroPlayTitleGlitch(title)
            } icon: {
                Image(systemName: systemImage)
            }
        } description: {
            Text(description)
                .font(RetroPlayFont.body)
        }
    }
}

/// Uppercase footnote section header shared by Settings, Save Import, and Open Source Licenses.
struct RetroPlaySectionHeader: View {
    let title: String
    @Environment(\.colorScheme) private var colorScheme

    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title.uppercased())
            .font(RetroPlayFont.footnote)
            .foregroundStyle(RetroPlayTheme.secondaryText(for: colorScheme))
    }
}
