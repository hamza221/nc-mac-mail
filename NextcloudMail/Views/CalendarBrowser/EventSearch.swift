// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import OSLog
import Observation
import SwiftUI

/// Events by their text, whatever their date, live
/// ([ADR-0207](../../../docs/decisions/0207-the-calendar-finds-any-word-anywhere.md)).
///
/// One per surface that searches: the calendar's panel and the events above mail's results.
@MainActor
@Observable
final class EventSearch {
    /// The coming ones first, then the past ones.
    private(set) var hits: [CalendarEventHit] = []
    /// What ``hits`` are for. Nil: not searching. Behind what was typed until the answer is there.
    private(set) var terms: CalendarSearchTerms?

    struct Query: Equatable {
        let terms: CalendarSearchTerms
        let logins: [CalendarLogin]
        let zone: TimeZone
        var showsTasks = true
    }

    private let store: MailStore
    private let expander: CalendarExpander
    @ObservationIgnored private var query: Query?
    @ObservationIgnored private var search: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(store: MailStore, expander: CalendarExpander) {
        self.store = store
        self.expander = expander
    }

    deinit { search?.cancel() }

    /// - Parameter now: divides what is coming from what is over.
    func show(_ new: Query?, now: @escaping @MainActor () -> Date) {
        guard new != query else { return }
        query = new
        search?.cancel()
        guard let new else {
            (hits, terms, search) = ([], nil, nil)
            return
        }
        search = Task { [weak self, store, expander] in
            do {
                for try await found in store.observeCalendarObjects(matching: new.terms) {
                    let objects = new.showsTasks ? found : found.filter { $0.component != "VTODO" }
                    let found = await expander.hits(
                        for: new.terms, in: objects, logins: new.logins, zone: new.zone, now: now())
                    guard let self, let found, !Task.isCancelled else { return }
                    if hits != found { hits = found }
                    if terms != new.terms { terms = new.terms }
                }
            } catch is CancellationError {
            } catch {
                Self.logger.error("event search stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// The few to show where there is little room: the ones with most of the words first.
    func best(_ count: Int) -> [CalendarEventHit] {
        let ranked = hits.enumerated().sorted {
            ($1.element.score, $0.offset) < ($0.element.score, $1.offset)
        }
        return ranked.prefix(count).map(\.element)
    }
}

extension EventSearch.Query {
    @MainActor
    init(_ terms: CalendarSearchTerms, in shell: CalendarShell) {
        self.init(
            terms: terms, logins: shell.catalog.logins, zone: shell.clock.timeZone,
            showsTasks: shell.display.events.showsTasks)
    }
}

/// Every match on this Mac beside the grid, which shows only the page it is on.
struct EventSearchPanel: View {
    let shell: CalendarShell
    let view: CalendarViewState
    let search: EventSearch

    var body: some View {
        let coming = search.hits.filter { !$0.isPast }
        let past = search.hits.filter(\.isPast)
        let undated = shell.hasUnscheduledTasks ? view.search.map(shell.tasks.matching) ?? [] : []
        CalendarSidePanel(title: String(localized: "Search results"), close: { view.searchText = "" }) {
            if search.terms != nil, search.hits.isEmpty, undated.isEmpty {
                Text("No matches").foregroundStyle(.secondary)
            }
            section(String(localized: "Coming up"), coming)
            if !undated.isEmpty {
                heading(String(localized: "Tasks without a date"))
                ForEach(undated) { UnscheduledTaskRow(task: $0, shell: shell) }
            }
            section(String(localized: "Past"), past)
        } footer: {
            Text("Finds events with any of these words, in every calendar that is shown.")
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ hits: [CalendarEventHit]) -> some View {
        if !hits.isEmpty {
            heading(title)
            ForEach(hits) { hit in
                EventHitRow(hit: hit, clock: shell.clock) { view.reveal(hit) }
            }
        }
    }

    private func heading(_ title: String) -> some View {
        Text(title).font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
    }
}

/// One event found: its colour, title, date and calendar.
struct EventHitRow: View {
    let hit: CalendarEventHit
    let clock: CalendarClock
    let open: () -> Void

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let labels = CalendarGridLabels(calendar: clock.calendar, locale: locale)
        let item = hit.item
        Button(action: open) {
            HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.standard) {
                CalendarEventMarker(item: item)
                VStack(alignment: .leading, spacing: 0) {
                    Text(labels.title(item)).strikethrough(item.isStruckThrough).lineLimit(1)
                    Text(labels.short(item.range, now: clock.now)).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, theme.metrics.spacing.hairline)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(labels.summary(item))
        .accessibilityLabel(labels.spoken(item))
    }
}

/// The events above mail's results while All Mail is searched.
struct MailEventResults: View {
    let model: SearchModel
    let shell: CalendarShell
    let navigation: NavigationState

    @State private var search: EventSearch
    @Environment(\.ncTheme) private var theme

    private static let shown = 3

    init(model: SearchModel, shell: CalendarShell, navigation: NavigationState) {
        self.model = model
        self.shell = shell
        self.navigation = navigation
        _search = State(initialValue: shell.makeSearch())
    }

    private var query: EventSearch.Query? {
        model.eventTerms.map {
            EventSearch.Query($0, in: shell)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            if !search.hits.isEmpty {
                HStack {
                    Text("Events").font(.caption).foregroundStyle(.secondary).accessibilityAddTraits(.isHeader)
                    Spacer()
                    if search.hits.count > Self.shown {
                        Button("Show All in Calendar") { shell.search(model.text, in: navigation) }
                            .buttonStyle(.link)
                            .font(.caption)
                    }
                }
                ForEach(search.best(Self.shown)) { hit in
                    EventHitRow(hit: hit, clock: shell.clock) { shell.reveal(hit, in: navigation) }
                }
                Divider()
            }
        }
        .padding(.horizontal, search.hits.isEmpty ? 0 : theme.metrics.spacing.standard)
        .background(.background)
        .onChange(of: query, initial: true) { _, new in search.show(new) { shell.clock.now } }
    }
}
