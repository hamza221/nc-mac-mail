// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// To, Cc or Bcc: chips for the addresses so far, a text field for the next one, and
/// WS-26's suggestions under it (§6.4).
///
/// Not `NCUserPicker`: that picks from a fixed candidate pool in a `List`, while a mail
/// field takes free-typed addresses, pasted lists and suggestions that arrive while the
/// user types (filed in library-feedback.md). The chips are `NCChip`.
struct RecipientField: View {
    let model: ComposerModel
    let kind: RecipientKind
    let focus: FocusState<ComposerField?>.Binding
    var trailing: AnyView?

    @State private var selection = RecipientSuggestionSelection()
    /// The highlight last spoken, so a list that only grew under it stays silent.
    @State private var announcedID: String?
    @State private var expanded = false
    @FocusState private var focused: Bool
    @Environment(\.ncTheme) private var theme

    /// Collapsed fields show this many chips and a "+N".
    private static let collapsedCount = 3

    var body: some View {
        // Addresses outside the organisation are marked only when there is an internal list
        // (§6.4, `internal-addresses`).
        let isInternal = model.isInternal
        let ambiguousNames = RecipientChip.ambiguousNames(in: model.to + model.cc + model.bcc)
        let error = model.recipientErrors[kind]
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                Text(verbatim: kind.label)
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 44, alignment: .trailing)
                FlowLayout(spacing: theme.metrics.spacing.tight) {
                    ForEach(visibleAddresses, id: \.key) { address in
                        chip(
                            address,
                            RecipientChip(
                                address, isExternal: isInternal.map { !$0(address) } ?? false,
                                ambiguousNames: ambiguousNames))
                    }
                    if hiddenCount > 0 {
                        Button("+\(hiddenCount)") { expanded = true }
                            .buttonStyle(.borderless)
                            .accessibilityLabel(Text("Show \(hiddenCount) more recipients"))
                    }
                    textField
                        .accessibilityHint(Text(verbatim: error ?? ""))
                }
                if let trailing { trailing }
            }
            if let error {
                Text(verbatim: error)
                    .font(.caption)
                    .foregroundStyle(theme.colors.error.element)
                    .padding(.leading, theme.metrics.spacing.loose * 3)
            }
        }
        .task(id: text) { await loadSuggestions() }
    }

    private var textField: some View {
        TextField("", text: Binding(get: { text }, set: { model.setPendingRecipient($0, in: kind) }))
            .textFieldStyle(.plain)
            .focused($focused)
            .focused(focus, equals: .recipient(kind))
            .frame(minWidth: 160)
            .accessibilityLabel(Text(verbatim: kind.label))
            .onSubmit { acceptHighlightedOrCommit() }
            .onKeyPress(.downArrow) { move(1) }
            .onKeyPress(.upArrow) { move(-1) }
            .onKeyPress(.escape) {
                closeSuggestions()
                return .handled
            }
            .onKeyPress(.delete) {
                guard text.isEmpty, let last = addresses.last else { return .ignored }
                model.remove(last, from: kind.field)
                return .handled
            }
            .onChange(of: text) { _, newValue in
                selection.termChanged()
                // A pasted list, or a typed separator, becomes chips straight away.
                if newValue.contains(",") || newValue.contains(";") || newValue.contains("\n") {
                    model.commitPendingRecipients(in: kind, reportsInvalid: false)
                }
            }
            .onChange(of: focused) { _, isFocused in
                if isFocused {
                    expanded = true
                } else {
                    model.finishRecipientEntry(in: kind)
                    closeSuggestions()
                    expanded = false
                }
            }
            .popover(isPresented: showsSuggestions, arrowEdge: .bottom) { suggestionList }
    }

    private var text: String { model.pendingRecipients[kind, default: ""] }

    private var addresses: [ComposerAddress] { model.addresses(in: kind) }

    private var visibleAddresses: [ComposerAddress] {
        expanded || focused ? addresses : Array(addresses.prefix(Self.collapsedCount))
    }

    private var hiddenCount: Int { addresses.count - visibleAddresses.count }

    private var showsSuggestions: Binding<Bool> {
        Binding(
            get: { focused && !selection.items.isEmpty && !text.trimmingCharacters(in: .whitespaces).isEmpty },
            set: { if !$0 { closeSuggestions() } }
        )
    }

    private func chip(_ address: ComposerAddress, _ chip: RecipientChip) -> some View {
        NCChip(
            chip.text,
            role: chip.flag == nil ? .neutral : .error,
            onRemove: { model.remove(address, from: kind.field) },
            leading: {
                // The palette alone does not reach everyone who can see the chip.
                if chip.flag != nil { MailSymbol.warning.view(size: .small, label: .decorative) }
            }
        )
        .help(chip.help)
        .chipAccessibility(chip.spoken, removeLabel: chip.removeLabel) {
            model.remove(address, from: kind.field)
        }
    }

    private var suggestionList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(selection.items) { suggestion in
                let isHighlighted = suggestion.id == selection.highlightedID
                Button {
                    accept(suggestion)
                } label: {
                    HStack(spacing: theme.metrics.spacing.standard) {
                        NCAvatar(displayName: suggestion.displayName, size: .small, label: .decorative)
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: suggestion.displayName)
                            if let email = suggestion.email, email != suggestion.displayName {
                                Text(verbatim: email).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, theme.metrics.spacing.standard)
                    .padding(.vertical, theme.metrics.spacing.tight)
                    .background(
                        isHighlighted ? AnyShapeStyle(theme.colors.primarySurface) : AnyShapeStyle(.clear)
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: suggestion.spokenName))
                .accessibilityAddTraits(isHighlighted ? .isSelected : [])
            }
        }
        .frame(minWidth: 280)
        .padding(.vertical, theme.metrics.spacing.tight)
    }

    private func move(_ delta: Int) -> KeyPress.Result {
        guard !selection.items.isEmpty else { return .ignored }
        selection.move(delta)
        announceHighlight()
        return .handled
    }

    /// The focus stays in the text field while the highlight moves, so nothing else says who
    /// Return would add.
    private func announceHighlight() {
        guard announcedID != selection.highlightedID else { return }
        announcedID = selection.highlightedID
        Announcer.announce(selection.highlighted?.spokenName ?? String(localized: "No suggestion selected"))
    }

    private func closeSuggestions() {
        selection.close()
        announcedID = nil
    }

    private func acceptHighlightedOrCommit() {
        if showsSuggestions.wrappedValue, let suggestion = selection.highlighted {
            accept(suggestion)
        } else {
            model.finishRecipientEntry(in: kind)
        }
    }

    private func accept(_ suggestion: RecipientSuggestion) {
        model.add(
            suggestion.expandedAddresses.map { ComposerAddress(email: $0.email, label: $0.label) }, to: kind.field)
        model.setPendingRecipient("", in: kind)
        closeSuggestions()
    }

    private func loadSuggestions() async {
        let term = text.trimmingCharacters(in: .whitespaces)
        guard focused, !term.isEmpty, let provider = model.suggestions else {
            closeSuggestions()
            return
        }
        // The web client waits 500 ms before asking the server; local results come at once
        // and the provider merges the server's answer when its rows land.
        do { try await Task.sleep(for: .milliseconds(150)) } catch { return }
        let present = Set(addresses.map(\.key))
        for await list in provider.suggestions(matching: term) {
            // A list already on its way when the text changed answers the previous term.
            guard !Task.isCancelled else { return }
            selection.replace(
                with: list.filter { suggestion in
                    guard let email = suggestion.email?.lowercased() else {
                        return !suggestion.expandedAddresses.isEmpty
                    }
                    return !present.contains(email)
                })
            announceHighlight()
        }
    }
}

/// Chips that wrap onto as many lines as they need — the layout a recipient field with
/// twenty addresses wants, and one NextcloudUI does not have (library-feedback.md).
struct FlowLayout: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        let rows = arrange(subviews: subviews, width: width)
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0))
        let widest = rows.map(\.width).max() ?? 0
        return CGSize(width: proposal.width ?? widest, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(subviews: subviews, width: bounds.width) {
            var x = bounds.minX
            for (index, size) in zip(row.indices, row.sizes) {
                // The last item of a row (the text field) takes what is left of the line.
                let isLastOverall = index == subviews.count - 1
                let width = isLastOverall ? max(size.width, bounds.maxX - x) : size.width
                subviews[index].place(
                    at: CGPoint(x: x, y: y + (row.height - size.height) / 2),
                    proposal: ProposedViewSize(width: width, height: size.height))
                x += width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var indices: [Int] = []
        var sizes: [CGSize] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(subviews: Subviews, width: CGFloat) -> [Row] {
        var rows: [Row] = [Row()]
        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            let needed =
                rows[rows.count - 1].indices.isEmpty ? size.width : rows[rows.count - 1].width + spacing + size.width
            if needed > width, !rows[rows.count - 1].indices.isEmpty {
                rows.append(Row())
            }
            var row = rows[rows.count - 1]
            row.width = row.indices.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.indices.append(index)
            row.sizes.append(size)
            rows[rows.count - 1] = row
        }
        return rows
    }
}
