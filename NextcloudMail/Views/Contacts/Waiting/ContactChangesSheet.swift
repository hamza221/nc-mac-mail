// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The footer's line about contact changes that are not on the server: how many, and the way to them.
struct ContactChangesFooter: View {
    let changes: ContactChanges

    @State private var isReviewing = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        if changes.isShown || isReviewing {
            HStack(spacing: theme.metrics.spacing.tight) {
                (changes.counts.problems > 0 ? MailSymbol.warning : .sync).view(size: .small, label: .decorative)
                Text(verbatim: Self.text(changes.counts)).font(.caption).fixedSize(horizontal: false, vertical: true)
                Button("Review…") { isReviewing = true }
                    .buttonStyle(.tertiary)
                    .controlSize(.small)
                    .accessibilityLabel(Text("Review contact changes"))
            }
            .padding(theme.metrics.spacing.tight)
            .sheet(isPresented: $isReviewing) { ContactChangesSheet(changes: changes) }
        }
    }

    static func text(_ counts: ContactChanges.Counts) -> String {
        switch (counts.problems, counts.waiting) {
        case (1, _): String(localized: "1 contact change was not saved")
        case (2..., _): String(localized: "\(counts.problems) contact changes were not saved")
        case (_, 1): String(localized: "1 contact change is waiting")
        default: String(localized: "\(counts.waiting) contact changes are waiting")
        }
    }
}

/// Every change of a contact or an address book that waits, by reason, to take back one by one or all of a
/// kind ([ux-spec.md](../../../../docs/product/ux-spec.md#refused-contact-changes)).
struct ContactChangesSheet: View {
    let changes: ContactChanges

    @State private var items: [ContactChanges.Item]?
    /// Being taken back.
    @State private var busy: Set<Int64> = []
    @State private var isRetrying = false
    @State private var discarding: ContactChanges.Reason?
    @State private var failure: String?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.ncTheme) private var theme

    private static let size = CGSize(width: 500, height: 440)

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text("Contact changes that are not on your server").font(.headline).accessibilityAddTraits(.isHeader)
            if let items { list(items) } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            if let failure { CalendarFailureLine(text: failure) }
            HStack(spacing: theme.metrics.spacing.standard) {
                Button("Try Again") {
                    isRetrying = true
                    Task {
                        await changes.retry()
                        isRetrying = false
                    }
                }
                .disabled(isRetrying || items?.isEmpty != false)
                if isRetrying { ProgressView().controlSize(.small) }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.size.width, height: Self.size.height)
        .task(id: changes.revision) {
            let new = await changes.items()
            guard !Task.isCancelled else { return }
            items = new
            // The last one is decided, here or by being sent.
            if new.isEmpty { dismiss() }
        }
        .confirmationDialog(
            question, isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
            titleVisibility: .visible, presenting: discarding
        ) { reason in
            Button("Discard All", role: .destructive) { discard((items ?? []).filter { $0.reason == reason }) }
        } message: { _ in
            Text("Your contacts go back to what they were before these changes. Contacts added by them are removed.")
        }
    }

    private var question: String {
        let count = (items ?? []).count { $0.reason == discarding }
        return String(localized: "Discard \(count) changes?")
    }

    private func list(_ items: [ContactChanges.Item]) -> some View {
        // Not a `List`: its section headers cut the explanation at one line.
        ScrollView {
            LazyVStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                ForEach(ContactChanges.Reason.allCases, id: \.self) { reason in
                    let group = items.filter { $0.reason == reason }
                    if !group.isEmpty {
                        header(reason, group)
                        ForEach(group) {
                            row($0)
                            Divider()
                        }
                    }
                }
            }
            .padding(theme.metrics.spacing.comfortable)
        }
        .overlay { RoundedRectangle(cornerRadius: theme.metrics.radius.element).strokeBorder(.separator) }
    }

    private func header(_ reason: ContactChanges.Reason, _ group: [ContactChanges.Item]) -> some View {
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "\(reason.title) (\(group.count))").font(.headline).accessibilityAddTraits(.isHeader)
                Text(verbatim: reason.explanation).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if group.count > 1 {
                Button("Discard All…") { discarding = reason }.disabled(!busy.isEmpty)
                    .accessibilityLabel(Text("Discard all: \(reason.title)"))
            }
        }
    }

    private func row(_ item: ContactChanges.Item) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: item.name).lineLimit(1).truncationMode(.middle)
                Text(verbatim: item.what).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer()
            Button("Discard") { discard([item]) }
                .disabled(busy.contains(item.id))
                .accessibilityLabel(Text("Discard: \(item.what), \(item.name)"))
        }
    }

    private func discard(_ items: [ContactChanges.Item]) {
        busy.formUnion(items.map(\.id))
        failure = nil
        Task {
            if await !changes.discard(items) {
                failure = AddressBookActions.message(for: AddressBookActions.Failure.noQueue)
            }
            busy.subtract(items.map(\.id))
        }
    }
}
