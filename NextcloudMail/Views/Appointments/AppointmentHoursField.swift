// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NextcloudUI
import SwiftUI

/// The hours of each weekday, and the time zone they are in.
struct AppointmentHoursField: View {
    @Binding var hours: WeeklyHours
    let clock: CalendarClock

    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    var body: some View {
        let text = BookingText(calendar: clock.calendar, locale: locale)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
            Grid(
                alignment: .topLeading, horizontalSpacing: theme.metrics.spacing.comfortable,
                verticalSpacing: theme.metrics.spacing.standard
            ) {
                ForEach(text.week, id: \.self) { day in
                    GridRow { row(day, name: text.name(day)) }
                }
            }
            HStack {
                Text("Time zone").foregroundStyle(.secondary).accessibilityHidden(true)
                EventZoneMenu(
                    title: String(localized: "Weekly hours"), zone: zone,
                    text: EventEditorText(calendar: clock.calendar, locale: locale), offersFloating: false
                ) { zone in
                    switch zone {
                    case .named(let id): hours.zoneId = id
                    case .utc: hours.zoneId = "UTC"
                    case .floating: break
                    }
                }
            }
        }
    }

    private var zone: ICalEventTimes.Zone { hours.zoneId == "UTC" ? .utc : .named(hours.zoneId) }

    @ViewBuilder
    private func row(_ day: WeeklyHours.Weekday, name: String) -> some View {
        Text(verbatim: name).frame(minWidth: 90, alignment: .leading)
        let stretches = hours.stretches(day)
        VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
            if stretches.isEmpty { Text("Not available").foregroundStyle(.secondary) }
            ForEach(stretches) { stretch in
                HStack(spacing: theme.metrics.spacing.tight) {
                    time(String(localized: "Start on \(name)"), stretch.start) { minute in
                        hours.change(stretch.id, on: day) { $0.start = minute }
                    }
                    Text("to").foregroundStyle(.secondary).accessibilityHidden(true)
                    time(String(localized: "End on \(name)"), stretch.endOfClock) { minute in
                        hours.change(stretch.id, on: day) { $0.setEnd(minute) }
                    }
                    Button {
                        hours.remove(stretch.id, from: day)
                    } label: {
                        MailSymbol.remove.view(size: .small, label: .text("Remove these hours on \(name)"))
                    }
                    .buttonStyle(.borderless)
                    .help("Remove these hours")
                    if stretch.end >= 24 * 60 {
                        Text("the next day").font(.caption).foregroundStyle(.secondary)
                    } else if hours.isWrong(stretch) {
                        Text("Ends before it starts").font(.caption).foregroundStyle(theme.colors.error.element)
                    }
                }
            }
        }
        Button {
            hours.add(to: day)
        } label: {
            MailSymbol.add.view(size: .small, label: .text("Add hours on \(name)"))
        }
        .buttonStyle(.borderless)
        .help("Add hours")
    }

    private func time(_ label: String, _ minute: Int, set: @escaping (Int) -> Void) -> some View {
        DatePicker(
            label,
            selection: Binding(
                // A clock in GMT: only the time of day is meant.
                get: { Date(timeIntervalSince1970: TimeInterval(minute * 60)) },
                set: { set(((Int($0.timeIntervalSince1970) / 60) % 1_440 + 1_440) % 1_440) }),
            displayedComponents: .hourAndMinute
        )
        .labelsHidden()
        .datePickerStyle(.field)
        .environment(\.calendar, EventEditorText(calendar: clock.calendar, locale: locale).readings)
        .environment(\.timeZone, .gmt)
        .fixedSize()
    }
}
