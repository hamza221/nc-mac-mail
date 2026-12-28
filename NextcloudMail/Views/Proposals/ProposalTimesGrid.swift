// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// A week or a day of the user's calendar with the proposed times in it
/// ([ADR-0145](../../../docs/decisions/0145-the-calendar-grid-is-ours.md)). Dragging over empty time
/// proposes it, dragging a proposed time moves it. The user's events and the
/// others' busy times only stand there.
struct ProposalTimesGrid: View {
    let model: ProposalFormModel

    @State private var source: CalendarEventsSource
    /// The events the server made of these very times.
    @State private var blockers: Set<Int64> = []
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    private static let modes: [CalendarGridMode] = [.day, .week]

    init(model: ProposalFormModel) {
        self.model = model
        _source = State(initialValue: model.services.makeSource())
    }

    static func id(_ date: Date) -> CalendarGridItem.ID { "proposed/\(Int(date.timeIntervalSince1970))" }

    private var query: CalendarEventsQuery {
        CalendarEventsQuery(
            interval: model.shownInterval,
            timeZone: model.services.clock.timeZone, logins: model.services.logins(),
            options: model.services.display().events)
    }

    private var items: [CalendarGridItem] {
        let own = source.snapshot.items.compactMap { item -> CalendarGridItem? in
            guard let entry = source.snapshot.entries[item.id], !blockers.contains(entry.event.objectId) else {
                return nil
            }
            var item = item
            item.canMove = false
            item.canChangeAllDay = false
            return item
        }
        let title = model.draft.title.isEmpty ? String(localized: "Proposed time") : model.draft.title
        let people = model.times.items(
            of: model.draft.participants.map { ($0.address, ProposalAnswersTable.name($0)) }, in: model.shownInterval,
            text: EventEditorText(calendar: model.services.clock.calendar, locale: locale))
        return own + people
            + model.draft.dates.map { date in
                CalendarGridItem(
                    id: Self.id(date.date), title: title, start: date.date, end: model.interval(of: date.date).end,
                    color: colorScheme == .dark
                        ? NCBrand.nextcloud.darkPrimary : NCBrand.nextcloud.lightPrimary, answer: .proposed,
                    calendarOrder: -1, canChangeAllDay: false)
            }
    }

    var body: some View {
        @Bindable var grid = model.grid
        VStack(spacing: 0) {
            HStack(spacing: theme.metrics.spacing.standard) {
                Text(verbatim: grid.title(locale: locale)).font(.headline).lineLimit(1)
                Spacer(minLength: 0)
                Picker("View", selection: Binding(get: { grid.mode }, set: { grid.show($0) })) {
                    ForEach(Self.modes, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                page(.previousPage, .previous)
                Button("Today") { grid.showToday() }
                page(.nextPage, .next)
            }
            .padding(theme.metrics.spacing.comfortable)
            Divider()
            CalendarGridView(
                mode: grid.mode, date: grid.date, items: items, configuration: model.gridConfiguration,
                now: nil, selection: $grid.selection, onIntent: handle)
        }
        .onChange(of: query, initial: true) { _, new in source.show(new) }
        .onDisappear { source.stop() }
        .task(id: model.timesQuery) {
            guard let query = model.timesQuery else { return }
            // Turning pages passes many weeks.
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            await model.follow(query)
        }
        .task(id: model.proposal?.uuid) { await findBlockers() }
    }

    private func page(_ symbol: MailSymbol, _ command: CalendarCommand) -> some View {
        Button {
            command.perform(in: model.grid)
        } label: {
            symbol.view(size: .small, label: .content(command.title(in: model.grid.mode)))
        }
        .help(command.title(in: model.grid.mode))
    }

    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .create(let range):
            model.add(range)
            model.grid.selection = nil
        case .move(let id, let range), .resize(let id, let range):
            guard let date = model.draft.dates.first(where: { Self.id($0.date) == id })?.date else { return }
            // A longer one is a longer meeting, and that is a field.
            if case .move = intent { model.moveTime(date, to: range.start) }
            model.grid.selection = nil
        case .showDay(let date):
            model.grid.show(model.services.clock.day(of: date))
            model.grid.show(.day)
        case .showWeek(let date):
            model.grid.show(model.services.clock.day(of: date))
            model.grid.show(.week)
        case .reveal(let date): model.grid.show(model.services.clock.day(of: date))
        case .open, .drop: break
        }
    }

    private func findBlockers() async {
        guard let uid = model.proposal?.uuid else { return }
        let objects = try? await model.services.store.calendarObjects(uid: uid, loginId: model.account.loginId)
        blockers = Set((objects ?? []).map(\.id))
    }
}
