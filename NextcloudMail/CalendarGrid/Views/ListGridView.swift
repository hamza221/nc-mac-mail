// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// The days of a list, with the events of each.
nonisolated struct ListGridSections: Sendable {
    struct Section: Identifiable, Hashable, Sendable {
        let day: CalendarGridDay
        let items: [CalendarGridItem]
        var id: Date { day.start }
    }

    let sections: [Section]

    /// Days without events are left out; an event over several days is under each of them.
    init(items: [CalendarGridItem], interval: DateInterval, calendar: Calendar) {
        var days: [Date: (day: CalendarGridDay, items: [CalendarGridItem])] = [:]
        for item in CalendarGridOrder.items(items, in: interval, calendar: calendar) {
            var day = CalendarGridDay(containing: max(item.start, interval.start), calendar: calendar)
            while day.start < interval.end, day.intersects(item.start, item.end) {
                days[day.start, default: (day, [])].items.append(item)
                day = CalendarGridDay(containing: day.end, calendar: calendar)
            }
        }
        sections = days.values
            .map { Section(day: $0.day, items: $0.items.sorted(by: CalendarGridItem.precedes)) }
            .sorted { $0.day.start < $1.day.start }
    }
}

/// The month list and the twelve-month list.
struct ListGridView: View {
    let interval: DateInterval
    /// The date to open on.
    let date: Date
    let items: [CalendarGridItem]
    let context: CalendarGridContext

    @State private var scroll = ScrollPosition(idType: RowID.self)
    @Environment(\.ncTheme) private var theme

    /// An event is under every day it covers, so its own id is not a row's.
    private nonisolated struct RowID: Hashable {
        let day: Date
        let item: CalendarGridItem.ID?
    }

    var body: some View {
        let sections = ListGridSections(items: items, interval: interval, calendar: context.calendar).sections
        if sections.isEmpty {
            ContentUnavailableView {
                Label {
                    Text("No events")
                } icon: {
                    MailSymbol.calendar.view(size: .large, label: .decorative)
                }
            } description: {
                Text("Create a new event or change the visible time range")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: 0, pinnedViews: .sectionHeaders) {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.items) { item in row(item, in: section.day) }
                        } header: {
                            header(section)
                        }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollPosition($scroll, anchor: .top)
            .onAppear { showDate(in: sections) }
            .onChange(of: date) { showDate(in: sections) }
            .onChange(of: context.selection) {
                guard case .item(let id) = context.selection,
                    let section = sections.first(where: { $0.items.contains { $0.id == id } })
                else { return }
                scroll.scrollTo(id: RowID(day: section.id, item: id), anchor: nil)
            }
        }
    }

    private func showDate(in sections: [ListGridSections.Section]) {
        let day = context.calendar.startOfDay(for: date)
        guard let section = sections.first(where: { $0.id >= day }) else { return }
        scroll.scrollTo(id: RowID(day: section.id, item: nil), anchor: .top)
    }

    private func header(_ section: ListGridSections.Section) -> some View {
        let isToday = section.day.contains(context.now)
        return Button {
            context.interaction.send(.showDay(section.day.start))
        } label: {
            HStack(spacing: theme.metrics.spacing.standard) {
                Text(context.labels.listDay(section.day.start))
                    .font(.headline)
                if isToday {
                    Text("Today")
                        .font(.caption.weight(theme.typography.heading))
                        .foregroundStyle(theme.colors.onPrimary)
                        .padding(.horizontal, theme.metrics.spacing.tight)
                        .background(theme.colors.primary, in: .rect(cornerRadius: theme.metrics.radius.small))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, theme.metrics.spacing.comfortable)
            .padding(.vertical, theme.metrics.spacing.tight)
            .background(.background)
            // Not a `Divider`: inside a stack that scrolls it would draw a vertical one here.
            .overlay(alignment: .bottom) { Rectangle().fill(.separator).frame(height: 1) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(RowID(day: section.id, item: nil))
        .accessibilityLabel(
            context.labels.spokenDay(section.day, now: context.now, eventCount: section.items.count)
        )
        .accessibilityAddTraits(.isHeader)
    }

    private func row(_ item: CalendarGridItem, in day: CalendarGridDay) -> some View {
        let isSelected = context.isSelected(item)
        return CalendarEventRow(
            item: item, day: day, isPast: context.isPast(item), isSelected: isSelected, labels: context.labels
        )
        .padding(.horizontal, theme.metrics.spacing.tight)
        .modifier(
            CalendarEventElement(
                item: item, isSelected: isSelected, labels: context.labels, interaction: context.interaction)
        )
        .help(context.labels.summary(item))
        .onTapGesture(count: 2) { context.interaction.send(.open(item.id)) }
        // Simultaneous, or a single click would wait to see whether a second one follows.
        .simultaneousGesture(TapGesture().onEnded { context.interaction.select(.item(item.id)) })
        .id(RowID(day: day.start, item: item.id))
    }
}
