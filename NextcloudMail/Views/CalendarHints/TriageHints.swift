// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import SwiftUI

/// Times to snooze until that come from the calendar.
nonisolated enum EventSnooze {
    struct Option: Identifiable, Equatable, Sendable {
        let title: String
        let date: Date
        var id: String { title }
    }

    /// More would push the presets out of sight.
    static let events = 2
    private static let titleLength = 40

    /// After each of the next events of today.
    static func afterEvents(_ today: [CalendarClash], now: Date) -> [Option] {
        today.filter { $0.end > now }.prefix(events).map { event in
            let title =
                event.title.count > titleLength ? event.title.prefix(titleLength).trimmed + "\u{2026}" : event.title
            return Option(title: String(localized: "After “\(title)”"), date: event.end)
        }
    }

    /// Eight o'clock on the day of the event, the hour of the other presets. Nil when that is over, or
    /// when the event has begun by then.
    static func morning(of start: Date, isAllDay: Bool, now: Date, calendar: Calendar) -> Option? {
        guard let date = calendar.date(bySettingHour: 8, minute: 0, second: 0, of: start), date > now,
            isAllDay || date < start
        else { return nil }
        return Option(title: String(localized: "The morning of the event"), date: date)
    }
}

extension Substring {
    fileprivate nonisolated var trimmed: String { trimmingCharacters(in: .whitespaces) }
}

/// The calendar's part of *Snooze ▸*, under the presets.
///
/// It takes no session from the environment: the menu bar shows this menu too, and has none.
struct EventSnoozeItems: View {
    let context: TriageContext
    var now = Date.now

    var body: some View {
        if let invitations = context.listStore?.invitations {
            let selected = context.selection.messageIds
            let morning =
                selected.count == 1
                ? selected.first.flatMap(invitations.chip).filter(\.canAnswer).flatMap {
                    EventSnooze.morning(
                        of: $0.date.start, isAllDay: $0.date.isAllDay, now: now, calendar: .current)
                } : nil
            let options = EventSnooze.afterEvents(invitations.today, now: now) + [morning].compactMap(\.self)
            if !options.isEmpty { Divider() }
            ForEach(options) { option in
                Button(label(option)) {
                    // A menu can stay open for longer than the meeting.
                    guard option.date > .now else { return }
                    Task { await context.snooze(until: option.date) }
                }
            }
        }
    }

    private func label(_ option: EventSnooze.Option) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        if !Calendar.current.isDate(option.date, inSameDayAs: now) { style = style.weekday(.abbreviated) }
        return "\(option.title) \u{2013} \(option.date.formatted(style))"
    }
}

extension Optional {
    fileprivate nonisolated func filter(_ isIncluded: (Wrapped) -> Bool) -> Wrapped? {
        flatMap { isIncluded($0) ? $0 : nil }
    }
}

/// "Plan Time for This Message", for one message.
struct PlanTimeItem: View {
    let messageIds: Set<Int64>

    @Environment(AppSession.self) private var session: AppSession?

    var body: some View {
        if let shell = session?.calendar, shell.isInMail, shell.canCreateEvents, messageIds.count == 1,
            let id = messageIds.first
        {
            Button("Plan Time for This Message") { Task { await shell.planTime(for: id) } }
            Divider()
        }
    }
}
