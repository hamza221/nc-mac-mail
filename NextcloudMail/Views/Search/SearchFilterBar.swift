// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import SwiftUI

/// The row under the toolbar while searching: three toggle chips, the "Search parameters…"
/// button and Clear. [ux-spec.md](../../../docs/product/ux-spec.md#search-filters-ws-32).
///
/// It writes ``SearchModel/flags`` and nothing else; the list follows because the model's
/// filter changes, the same path a keystroke takes.
struct SearchFilterBar: View {
    @Bindable var model: SearchModel

    @Environment(\.ncTheme) private var theme

    var body: some View {
        // In a narrow list the row wraps: shortened, a chip that is on is only a checkmark.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: theme.metrics.spacing.tight) {
                chips
                Spacer(minLength: theme.metrics.spacing.tight)
                buttons
            }
            FlowLayout(spacing: theme.metrics.spacing.tight) {
                chips
                buttons
            }
        }
        .padding(.horizontal, theme.metrics.spacing.standard)
        .padding(.vertical, theme.metrics.spacing.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    @ViewBuilder
    private var chips: some View {
        SearchToggleChip(title: String(localized: "Has attachment"), isOn: $model.flags.withAttachmentsOnly)
        SearchToggleChip(title: String(localized: "Unread"), isOn: $model.flags.unreadOnly)
        SearchToggleChip(title: String(localized: "To me"), isOn: $model.flags.toMeOnly)
    }

    @ViewBuilder
    private var buttons: some View {
        Button(parametersTitle) { model.isParametersSheetPresented = true }
            .buttonStyle(.tertiary)
            .accessibilityLabel(Text(parametersTitle))
        if model.hasActiveFilters {
            Button("Clear") { model.clearFilters() }
                .buttonStyle(.tertiary)
                .accessibilityLabel(Text("Clear search filters"))
        }
    }

    private var parametersTitle: String {
        let count = model.activeParameterCount
        return count == 0
            ? String(localized: "Search parameters…")
            : String(localized: "Search parameters (\(count))…")
    }
}

/// An `NCChip` that toggles: `.primary` with a checkmark when on, `.neutral` when off, a
/// button for VoiceOver with the selected trait. The checkmark is what says "on" to a reader
/// who cannot tell the two palettes apart.
struct SearchToggleChip: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Button {
            isOn.toggle()
        } label: {
            NCChip(title, role: isOn ? .primary : .neutral) {
                if isOn { MailSymbol.selected.view(size: .small, label: .decorative) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}
