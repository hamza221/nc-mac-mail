// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import SwiftUI

/// The changes that wait for a decision, each with both versions and what can be done
/// ([ADR-0208](../../../docs/decisions/0208-a-conflict-shows-both-times.md)). Closing it decides
/// nothing.
struct CalendarConflictSheet: View {
    let conflicts: CalendarConflicts
    let clock: CalendarClock
    /// The event it was opened from. Nil lists all of them.
    var objectId: Int64?

    @State private var failure: String?
    @State private var resolving: Set<Int64> = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private static let width: CGFloat = 480
    private static let maximumHeight: CGFloat = 460

    private var items: [CalendarConflicts.Item] {
        guard let objectId else { return conflicts.items }
        return conflicts.items.filter { $0.objectId == objectId }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
            Text(items.count == 1 ? "This change needs your decision" : "These changes need your decision")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: theme.metrics.spacing.loose) {
                    ForEach(items) { item in
                        CalendarConflictCard(
                            item: item, clock: clock, locale: locale, isResolving: resolving.contains(item.id)
                        ) { resolve(item, $0) }
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: Self.maximumHeight)
            .fixedSize(horizontal: false, vertical: true)
            if let failure { NCNoteCard(.error) { Text(failure) } }
            HStack {
                Spacer()
                Button("Decide Later") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(theme.metrics.spacing.loose)
        .frame(width: Self.width)
        // The last one is decided, here or anywhere else.
        .onChange(of: items.isEmpty, initial: true) { _, isEmpty in if isEmpty { dismiss() } }
    }

    private func resolve(_ item: CalendarConflicts.Item, _ choice: CalendarConflict.Choice) {
        resolving.insert(item.id)
        failure = nil
        Task {
            do {
                try await conflicts.resolve(item, keeping: choice)
            } catch {
                failure = CalendarChanges.message(for: error)
            }
            resolving.remove(item.id)
        }
    }
}

/// What a conflict is called, and what its two choices are.
nonisolated struct CalendarConflictText {
    let explanation: String
    let mine: String
    let theirs: String

    init(_ conflict: CalendarConflict) {
        switch conflict.reason {
        case .time:
            explanation = String(localized: "You moved it, and it was also moved on the server.")
        case .deleted:
            explanation = String(localized: "You changed it, and it was deleted on the server.")
        case .changedAgain:
            explanation = String(localized: "It was changed on the server again while your change was being saved.")
        case .duplicate:
            explanation = String(localized: "This event is in the calendar already.")
        case .refused:
            explanation = String(
                localized: "The server did not accept your change. The calendar may be read-only now, or gone.")
        }
        (mine, theirs) =
            switch conflict.reason {
            case .time, .changedAgain: (String(localized: "Keep Mine"), String(localized: "Use the Server’s"))
            case .deleted: (String(localized: "Create Again"), String(localized: "Delete"))
            case .duplicate: (String(localized: "Update It"), String(localized: "Discard Mine"))
            case .refused: (String(localized: "Try Again"), String(localized: "Discard"))
            }
    }
}

private struct CalendarConflictCard: View {
    let item: CalendarConflicts.Item
    let clock: CalendarClock
    let locale: Locale
    let isResolving: Bool
    let resolve: (CalendarConflict.Choice) -> Void

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let versions = CalendarConflictVersions(item.conflict, zone: clock.timeZone)
        let text = CalendarConflictText(item.conflict)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
                Text(title(versions)).fontWeight(theme.typography.element)
                if let name = item.calendar?.displayName, !versions.title.isEmpty {
                    Text(name).font(.caption).foregroundStyle(.secondary)
                }
                Text(text.explanation).fixedSize(horizontal: false, vertical: true)
            }
            if versions.mine != nil || versions.theirs != nil {
                HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
                    side(String(localized: "Yours"), versions.mine)
                    if item.conflict.reason != .deleted, item.conflict.reason != .refused {
                        side(String(localized: "On the server"), versions.theirs)
                    }
                }
            }
            HStack {
                Button(text.mine) { resolve(.mine) }
                    .accessibilityHint(Text(title(versions)))
                Button(text.theirs) { resolve(.theirs) }
                    .accessibilityHint(Text(title(versions)))
            }
            .disabled(isResolving)
        }
        .padding(theme.metrics.spacing.comfortable)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: theme.metrics.radius.element).strokeBorder(.separator)
        }
        .accessibilityElement(children: .contain)
    }

    private func title(_ versions: CalendarConflictVersions) -> String {
        if !versions.title.isEmpty { return versions.title }
        // A change to the calendar itself, or a deletion the server refused.
        return item.calendar?.displayName ?? String(localized: "Calendar")
    }

    private func side(_ name: String, _ side: CalendarConflictVersions.Side?) -> some View {
        let labels = CalendarGridLabels(calendar: clock.calendar, locale: locale)
        return VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            Text(name).font(.caption).foregroundStyle(.secondary)
            if let range = side?.range {
                Text(labels.spoken(range)).fixedSize(horizontal: false, vertical: true)
            }
            if let note = side?.note { Text(note).font(.caption).foregroundStyle(.secondary) }
            if side == nil { Text("Deleted").foregroundStyle(.secondary) }
        }
        .padding(theme.metrics.spacing.standard)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary, in: .rect(cornerRadius: theme.metrics.radius.small))
        .accessibilityElement(children: .combine)
    }
}

/// The footer's line: how many, and the way to them.
struct CalendarConflictFooter: View {
    let conflicts: CalendarConflicts
    let clock: CalendarClock

    @State private var isReviewing = false
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let count = conflicts.items.count
        HStack(spacing: theme.metrics.spacing.tight) {
            MailSymbol.warning.view(size: .small, label: .decorative)
            Text(count == 1 ? "1 calendar change needs your decision" : "\(count) calendar changes need your decision")
                .font(.caption)
                .fixedSize(horizontal: false, vertical: true)
            Button("Review…") { isReviewing = true }
                .buttonStyle(.tertiary)
                .controlSize(.small)
        }
        .padding(theme.metrics.spacing.tight)
        .sheet(isPresented: $isReviewing) { CalendarConflictSheet(conflicts: conflicts, clock: clock) }
    }
}
