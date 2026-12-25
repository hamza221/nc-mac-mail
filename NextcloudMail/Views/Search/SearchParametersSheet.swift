// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import NextcloudUI
import OSLog
import SwiftUI

/// The "Search parameters" sheet: subject, body, date range, from, to, cc, bcc, tags and the
/// four toggles. [ux-spec.md](../../../docs/product/ux-spec.md#search-filters-ws-32).
///
/// Edits a draft, not the model: nothing reaches the list until Search is pressed, so a
/// half-typed address never runs as a query, and Cancel really does cancel. Search takes in the
/// addresses still being typed, and stays on the sheet when one of them is not an address.
struct SearchParametersSheet: View {
    let model: SearchModel

    @State private var draft: SearchQuery.Parameters
    @State private var flags: SearchQuery.FlagFilter
    @State private var hasStart: Bool
    @State private var hasEnd: Bool
    @State private var startDay: Date
    @State private var endDay: Date
    @State private var tags: [SearchTagOption] = []
    @State private var entries = SearchAddressEntries()
    @FocusState private var focusedAddress: SearchAddressKind?

    @Environment(\.ncTheme) private var theme

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "search")

    init(model: SearchModel) {
        self.model = model
        let parameters = model.parameters
        _draft = State(initialValue: parameters)
        _flags = State(initialValue: model.flags)
        let days = SearchDayRange(sentAfter: parameters.sentAfter, sentBefore: parameters.sentBefore)
        _hasStart = State(initialValue: days.start != nil)
        _hasEnd = State(initialValue: days.end != nil)
        _startDay = State(initialValue: days.start ?? .now)
        _endDay = State(initialValue: days.end ?? .now)
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("Text") {
                    TextField("Subject", text: $draft.subject)
                    TextField("Body", text: $draft.body)
                }
                Section("Date") {
                    Toggle("After", isOn: $hasStart)
                    if hasStart {
                        DatePicker("Start", selection: $startDay, displayedComponents: .date)
                    }
                    Toggle("Before", isOn: $hasEnd)
                    if hasEnd {
                        DatePicker("End", selection: $endDay, displayedComponents: .date)
                    }
                }
                Section("People") {
                    ForEach(SearchAddressKind.allCases, id: \.self) { kind in
                        SearchAddressField(
                            kind: kind, parameters: $draft, entries: $entries, focus: $focusedAddress, model: model)
                    }
                }
                if !tags.isEmpty {
                    Section("Tags") {
                        ForEach(tags) { tag in
                            Toggle(tag.displayName, isOn: tagBinding(tag.imapLabel))
                        }
                    }
                }
                Section("Only messages that are") {
                    Toggle("Important", isOn: $flags.importantOnly)
                    Toggle("Favorite", isOn: $flags.starredOnly)
                    Toggle("Has attachments", isOn: $flags.withAttachmentsOnly)
                    Toggle("Mentions me", isOn: $flags.mentionsMeOnly)
                }
            }
            .formStyle(.grouped)

            HStack(spacing: theme.metrics.spacing.standard) {
                Button("Reset") { reset() }
                    .buttonStyle(.tertiary)
                Spacer()
                Button("Cancel", role: .cancel) { model.isParametersSheetPresented = false }
                    .keyboardShortcut(.cancelAction)
                    .buttonStyle(.tertiary)
                Button("Search") { apply() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.primary)
            }
            .padding(theme.metrics.spacing.standard)
        }
        .frame(minWidth: 420, idealWidth: 480, minHeight: 520)
        .task {
            do {
                for try await fresh in model.tagOptions() { tags = fresh }
            } catch {
                Self.logger.error("tag options stopped: \(String(describing: error), privacy: .private)")
            }
        }
    }

    // MARK: - Bindings

    private func tagBinding(_ label: String) -> Binding<Bool> {
        Binding(
            get: { draft.tags.contains(label) },
            set: { isOn in
                draft.tags.removeAll { $0 == label }
                if isOn { draft.tags.append(label) }
            }
        )
    }

    // MARK: - Actions

    private func apply() {
        var parameters = draft
        let refused = entries.commitAll(into: &parameters)
        draft = parameters
        if let first = refused.first {
            focusedAddress = first
            Announcer.announce(
                refused.map { "\($0.title): \($0.errorMessage)" }.joined(separator: " "), urgent: true)
            return
        }
        let range = SearchDayRange(start: hasStart ? startDay : nil, end: hasEnd ? endDay : nil)
        parameters.sentAfter = range.sentAfter
        parameters.sentBefore = range.sentBefore
        model.apply(parameters: parameters, flags: flags)
    }

    private func reset() {
        draft = SearchQuery.Parameters()
        entries = SearchAddressEntries()
        flags.importantOnly = false
        flags.starredOnly = false
        flags.withAttachmentsOnly = false
        flags.mentionsMeOnly = false
        hasStart = false
        hasEnd = false
    }
}

/// A list of addresses: chips for what is entered, a field to add one, and suggestions
/// from mirrored mail while typing.
struct SearchAddressField: View {
    let kind: SearchAddressKind
    @Binding var parameters: SearchQuery.Parameters
    @Binding var entries: SearchAddressEntries
    let focus: FocusState<SearchAddressKind?>.Binding
    let model: SearchModel

    @State private var suggestions: [SearchAddressSuggestion] = []

    @Environment(\.ncTheme) private var theme

    private var isInvalid: Bool { entries.invalid.contains(kind) }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            TextField(kind.title, text: $entries[kind], prompt: Text("name@example.com"))
                .focused(focus, equals: kind)
                .onSubmit(commit)
                .accessibilityLabel(Text(kind.title))
                .accessibilityHint(Text(verbatim: isInvalid ? kind.errorMessage : ""))
            if isInvalid {
                Label {
                    Text(verbatim: kind.errorMessage)
                } icon: {
                    MailSymbol.warning.view(size: .small, label: .decorative)
                }
                .font(.callout)
                .foregroundStyle(theme.colors.error.element)
                .fixedSize(horizontal: false, vertical: true)
            }
            if !parameters[kind].isEmpty {
                HStack(spacing: theme.metrics.spacing.tight) {
                    ForEach(parameters[kind], id: \.self) { address in
                        NCChip(address, onRemove: { parameters[kind].removeAll { $0 == address } })
                    }
                }
            }
            ForEach(suggestions) { suggestion in
                Button {
                    entries[kind] = ""
                    parameters.add(suggestion.email, to: kind)
                } label: {
                    Text(suggestion.label.map { "\($0) <\(suggestion.email)>" } ?? suggestion.email)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Add \(suggestion.email)"))
            }
        }
        .task(id: entries[kind]) {
            suggestions = await model.addressSuggestions(for: entries[kind])
                .filter { suggestion in
                    !parameters[kind].contains { $0.caseInsensitiveCompare(suggestion.email) == .orderedSame }
                }
        }
    }

    private func commit() {
        guard !entries.commit(kind, into: &parameters) else { return }
        Announcer.announce(kind.errorMessage, urgent: true)
    }
}

/// The sheet's whole days and the query's half-open instants, in the user's calendar.
///
/// The start day's midnight is `sentAfter`; the midnight after the end day is `sentBefore`,
/// so both days are included and nothing on a boundary is counted twice.
struct SearchDayRange: Equatable {
    var start: Date?
    var end: Date?
    var calendar = Calendar.current

    init(start: Date?, end: Date?, calendar: Calendar = .current) {
        self.start = start
        self.end = end
        self.calendar = calendar
    }

    /// The days a query's bounds describe, for reopening the sheet.
    init(sentAfter: Int64?, sentBefore: Int64?, calendar: Calendar = .current) {
        self.calendar = calendar
        start = sentAfter.map { Date(timeIntervalSince1970: TimeInterval($0)) }
        end = sentBefore.map { Date(timeIntervalSince1970: TimeInterval($0 - 1)) }
    }

    var sentAfter: Int64? {
        start.map { Int64(calendar.startOfDay(for: $0).timeIntervalSince1970) }
    }

    var sentBefore: Int64? {
        guard let end else { return nil }
        let midnight = calendar.startOfDay(for: end)
        let next = calendar.date(byAdding: .day, value: 1, to: midnight) ?? midnight.addingTimeInterval(86_400)
        return Int64(next.timeIntervalSince1970)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sentAfter == rhs.sentAfter && lhs.sentBefore == rhs.sentBefore
    }
}
