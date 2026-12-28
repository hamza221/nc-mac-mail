// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NextcloudUI
import SwiftUI

/// Whether the event's time suits everybody, in one or two lines, and times that would.
struct AttendeeTimesSummary: View {
    let model: EventEditorModel
    let times: AttendeeTimes
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    static let suggestionCount = 3

    var body: some View {
        let time = model.time
        let people = model.peopleToAsk.map {
            (name: model.name(of: $0), attendance: times.attendance(of: $0, at: time))
        }
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            AttendanceLines(people: people, isOffline: model.services.isOffline(), text: text).font(.callout)
            if people.contains(where: \.attendance.isInTheWay) { suggestions }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Free times"))
    }

    @ViewBuilder
    private var suggestions: some View {
        let found = model.suggestedTimes(times, limit: Self.suggestionCount)
        if !found.isEmpty {
            Text("Suggested").font(.caption).foregroundStyle(.secondary)
            ForEach(found, id: \.self) { time in
                Button {
                    model.move(to: time, isAllDay: model.draft.times.isAllDay)
                } label: {
                    Text(verbatim: text.short(time, isAllDay: model.draft.times.isAllDay))
                }
                .controlSize(.small)
                .accessibilityHint(Text("Moves the event there"))
            }
        }
    }
}

/// Whether a time suits everybody, in one or two lines: who is busy, and whose times are not known.
struct AttendanceLines: View {
    let people: [(name: String, attendance: Attendance)]
    let isOffline: Bool
    let text: EventEditorText

    @Environment(\.ncTheme) private var theme

    var body: some View {
        let blocked = people.filter(\.attendance.isInTheWay)
        let unknown = people.filter { $0.attendance == .unknown }
        if people.contains(where: { $0.attendance == .asking }) {
            line(.unknownTime, String(localized: "Asking when everybody is free…"), .secondary)
        } else {
            if !blocked.isEmpty {
                line(.answerNo, busy(blocked.map(\.name)), theme.colors.error.element)
            } else if unknown.count < people.count {
                line(
                    .answerYes,
                    unknown.isEmpty
                        ? String(localized: "Everyone is free at this time.")
                        : String(localized: "Everyone else is free at this time."), theme.colors.success.element)
            }
            if !unknown.isEmpty { line(.unknownTime, notKnown(unknown.map(\.name)), .secondary) }
        }
    }

    private func line(_ symbol: MailSymbol, _ words: String, _ color: some ShapeStyle) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: theme.metrics.spacing.tight) {
            symbol.view(size: .small, label: .decorative).foregroundStyle(color)
                // A symbol has no baseline and would stand on the text's.
                .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }
            Text(verbatim: words).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }

    private func busy(_ people: [String]) -> String {
        let names = text.names(people)
        return people.count == 1
            ? String(localized: "\(names) is busy at this time.") : String(localized: "\(names) are busy at this time.")
    }

    private func notKnown(_ people: [String]) -> String {
        if isOffline { return String(localized: "Free times need a connection.") }
        return String(localized: "Times not known: \(text.names(people))")
    }
}

extension EventEditorModel {
    /// What somebody on the event is called in a sentence.
    func name(of address: String) -> String {
        if let organizer, organizer.email.lowercased() == address { return organizer.displayName }
        return draft.allGuests.first { $0.email == address }?.displayName ?? address
    }
}

extension EventEditorText {
    /// "Thu 14 Jan, 14:00", for a button.
    nonisolated func short(_ time: DateInterval, isAllDay: Bool) -> String {
        let labels = CalendarGridLabels(calendar: calendar, locale: locale)
        let day = time.start.formatted(
            Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
                .weekday(.abbreviated).day().month(.abbreviated))
        return isAllDay ? day : "\(day), \(labels.time(time.start)) – \(labels.time(time.end))"
    }
}
