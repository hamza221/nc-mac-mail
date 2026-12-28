// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import SwiftUI

/// What the calendar widgets show at one moment, worked out of the snapshot.
///
/// The file is as old as the app's last run, and the widget is not: it drops what is over, and a
/// timeline has an entry for every moment something changes.
nonisolated struct CalendarWidgetContent: Equatable, Sendable {
    struct Row: Identifiable, Equatable, Sendable {
        let event: WidgetSnapshot.Event
        /// "10:00 – 11:00", "Tomorrow, 10:00", "Now, until 11:00".
        let when: String
        let isToday: Bool

        var id: String { event.id }
        var url: URL? { SystemLink.event(id: event.objectId, recurrenceID: event.recurrenceID).url }
    }

    let rows: [Row]
    let unread: [WidgetSnapshot.Item]
    let unreadCount: Int

    init(_ snapshot: WidgetSnapshot, now: Date, calendar: Calendar, locale: Locale) {
        let calendar = snapshot.calendar(calendar)
        rows = snapshot.events.map { ($0, $0.interval(in: calendar)) }
            .filter { $0.1.end > now }
            .sorted { $0.1.start < $1.1.start }
            .map { event, interval in
                Row(
                    event: event, when: Self.when(event, interval, now: now, calendar: calendar, locale: locale),
                    isToday: interval.start <= now || calendar.isDate(interval.start, inSameDayAs: now))
            }
        unread = snapshot.unread
        unreadCount = snapshot.unreadCount
    }

    /// Now, and every moment from now on when the content is another: an event starts or ends, or a
    /// day does.
    static func moments(_ snapshot: WidgetSnapshot, now: Date, calendar: Calendar) -> [Date] {
        let calendar = snapshot.calendar(calendar)
        let intervals = snapshot.events.map { $0.interval(in: calendar) }
        let today = calendar.startOfDay(for: now)
        let days = (1...15).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        return [now] + Set(intervals.flatMap { [$0.start, $0.end] } + days).filter { $0 > now }.sorted()
    }

    private static func when(
        _ event: WidgetSnapshot.Event, _ interval: DateInterval, now: Date, calendar: Calendar, locale: Locale
    ) -> String {
        let style = Date.FormatStyle(
            date: .omitted, time: .omitted, locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        func time(_ date: Date) -> String { date.formatted(style.hour().minute()) }
        let hasStarted = interval.start <= now
        let isToday = calendar.isDate(interval.start, inSameDayAs: now)
        if event.isAllDay, hasStarted { return String(localized: "Today, all day") }
        if hasStarted { return String(localized: "Now, until \(time(interval.end))") }
        if isToday { return "\(time(interval.start)) – \(time(interval.end))" }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)
        let day =
            tomorrow.map { calendar.isDate(interval.start, inSameDayAs: $0) } == true
            ? String(localized: "Tomorrow")
            : interval.start.formatted(style.weekday(.abbreviated).day().month(.abbreviated))
        return event.isAllDay ? day : "\(day), \(time(interval.start))"
    }
}

/// Upcoming Events: the web dashboard's widget.
struct UpcomingEventsWidgetView: View {
    /// Nil before the app has written a snapshot.
    let content: CalendarWidgetContent?
    let visibleCount: Int

    var body: some View {
        VStack(alignment: .leading) {
            Text("Upcoming Events").font(.headline)
            if let content, !content.rows.isEmpty {
                ForEach(content.rows.prefix(visibleCount)) { WidgetEventRow(row: $0) }
            } else {
                WidgetEmptyText(isSignedIn: content != nil, text: "No upcoming events")
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Today: the next event, and unread mail.
struct TodayWidgetView: View {
    let content: CalendarWidgetContent?
    /// How many unread messages are listed under their number.
    let messageCount: Int

    var body: some View {
        VStack(alignment: .leading) {
            Text("Today").font(.headline)
            if let content {
                if let next = content.rows.first {
                    if !next.isToday {
                        Text("Nothing else today").font(.subheadline).foregroundStyle(.secondary)
                    }
                    WidgetEventRow(row: next, showsLocation: true)
                } else {
                    Text("No upcoming events").font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Text(unread(content.unreadCount))
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                ForEach(content.unread.prefix(messageCount)) { message in
                    WidgetMessageRow(item: message, isCompact: true)
                }
            } else {
                WidgetEmptyText(isSignedIn: false, text: "")
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private func unread(_ count: Int) -> LocalizedStringKey {
    switch count {
    case 0: "No unread messages"
    case 1: "1 unread message"
    default: "\(count) unread messages"
    }
}

struct WidgetEventRow: View {
    let row: CalendarWidgetContent.Row
    var showsLocation = false

    private static let barWidth: CGFloat = 4

    var body: some View {
        if let url = row.url { Link(destination: url) { content } } else { content }
    }

    private var content: some View {
        HStack {
            // The calendar's colour. VoiceOver reads its name.
            Capsule().fill(Color(hex: row.event.color)).frame(width: Self.barWidth)
            VStack(alignment: .leading) {
                // `Color` and not the bare styles: those are shades of the link's own blue.
                Text(row.event.title).font(.subheadline.weight(.semibold)).foregroundStyle(Color.primary).lineLimit(1)
                Text(row.when).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                if showsLocation, let location = row.event.location {
                    Text(location).font(.caption).foregroundStyle(Color.secondary).lineLimit(1)
                }
            }
            .privacySensitive()
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityValue(Text(row.event.calendar))
    }
}

/// One message, in every widget that lists some.
struct WidgetMessageRow: View {
    let item: WidgetSnapshot.Item
    /// Sender and subject in one line.
    var isCompact = false
    @ScaledMetric(relativeTo: .subheadline) private var unreadDotSize: CGFloat = 7

    var body: some View {
        if let url = SystemLink.message(item.id).url {
            Link(destination: url) { content }
                .accessibilityLabel(Text(item.accessibleName))
        } else {
            content
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(item.accessibleName))
        }
    }

    private var content: some View {
        let layout =
            isCompact
            ? AnyLayout(HStackLayout(alignment: .firstTextBaseline)) : AnyLayout(VStackLayout(alignment: .leading))
        return layout {
            HStack {
                if item.isUnread {
                    Circle()
                        .fill(.tint)
                        .frame(width: unreadDotSize, height: unreadDotSize)
                }
                Text(item.sender)
                    .font((isCompact ? Font.caption : .subheadline).weight(item.isUnread ? .semibold : .regular))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
            }
            .layoutPriority(isCompact ? 1 : 0)
            Text(item.subject)
                .font(.caption)
                .foregroundStyle(Color.secondary)
                .lineLimit(1)
        }
        .privacySensitive()
    }
}

struct WidgetEmptyText: View {
    let isSignedIn: Bool
    let text: LocalizedStringKey

    var body: some View {
        Text(isSignedIn ? text : "Open Nextcloud Mail to sign in")
            .font(.subheadline)
            .foregroundStyle(.secondary)
    }
}

extension Color {
    /// `#RRGGBB`, as the snapshot has it. Grey for anything else.
    fileprivate init(hex: String) {
        guard hex.count == 7, hex.hasPrefix("#"), let value = Int(hex.dropFirst(), radix: 16) else {
            self = .secondary
            return
        }
        self.init(
            red: Double(value >> 16 & 0xFF) / 255, green: Double(value >> 8 & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255)
    }
}
