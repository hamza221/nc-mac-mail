// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// One colour to choose: a disc, with a tick when it is the chosen one. For an event's colour and for a
/// calendar's.
struct ColorSwatchButton: View {
    let color: NCRGB
    let title: String
    let isSelected: Bool
    /// Tells a colour apart by more than its place, while it is not chosen.
    var symbol: MailSymbol?
    let choose: () -> Void

    static let size: CGFloat = 20

    var body: some View {
        Button(action: choose) {
            Circle()
                .fill(color.color)
                .frame(width: Self.size, height: Self.size)
                .overlay {
                    Group {
                        if isSelected {
                            MailSymbol.checkmark.view(size: .small, label: .decorative)
                        } else if let symbol {
                            symbol.view(size: .small, label: .decorative).scaleEffect(0.8)
                        }
                    }
                    .foregroundStyle(NCContrast.preferredForeground(on: color).color)
                }
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}
