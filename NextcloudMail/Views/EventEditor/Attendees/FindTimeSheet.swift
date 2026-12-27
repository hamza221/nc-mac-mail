// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailCore
import NCMailSync
import NextcloudUI
import SwiftUI

/// When everybody is busy, over the grid's day and week, with the event as the one thing that moves.
struct FindTimeSheet: View {
    let model: EventEditorModel
    let text: EventEditorText
    /// A fixed "now" for pictures and tests.
    var now: Date?

    @State private var times: AttendeeTimes
    @State private var mode: CalendarGridMode
    @State private var date: Date
    /// What the event's time would become.
    @State private var slot: CalendarGridRange
    @State private var selection: CalendarGridSelection?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.ncTheme) private var theme

    static let size = CGSize(width: 980, height: 680)
    private static let sidebarWidth: CGFloat = 250
    /// A week of more people than this is a row of slivers, as on the web.
    private static let peopleInAWeek = 4
    static let slotId = "slot"

    init(model: EventEditorModel, text: EventEditorText, now: Date? = nil) {
        self.model = model
        self.text = text
        self.now = now
        let time = model.time
        _times = State(initialValue: AttendeeTimes(services: model.services))
        _mode = State(initialValue: model.draft.guestAddresses.count > Self.peopleInAWeek ? .day : .week)
        _date = State(initialValue: time.start)
        _slot = State(
            initialValue: CalendarGridRange(start: time.start, end: time.end, isAllDay: model.draft.times.isAllDay))
    }

    private var calendar: Calendar { model.services.clock.calendar }
    private var configuration: CalendarGridConfiguration { CalendarGridConfiguration(calendar: calendar) }
    private var chosen: DateInterval { DateInterval(start: slot.start, end: max(slot.start, slot.end)) }
    private var isUnchanged: Bool { chosen == model.time && slot.isAllDay == model.draft.times.isAllDay }

    private var query: AttendeeTimesQuery? {
        model.timesQuery(for: model.peopleToAsk, around: DateInterval(start: date, duration: 0))
    }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(theme.metrics.spacing.comfortable)
            Divider()
            HStack(spacing: 0) {
                sidebar.frame(width: Self.sidebarWidth)
                Divider()
                CalendarGridView(
                    mode: mode, date: date, items: items, configuration: configuration, now: now, reveal: chosen,
                    selection: $selection, onIntent: handle)
            }
            Divider()
            footer.padding(theme.metrics.spacing.comfortable)
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .task(id: query) {
            if let query { await times.follow(query, ownTime: model.savedTime, wantsDetails: true) }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("Find a Time"))
    }

    // MARK: - Around the grid

    private var header: some View {
        HStack(spacing: theme.metrics.spacing.standard) {
            Button("Today") { date = model.services.now() }
            Button {
                step(-1)
            } label: {
                MailSymbol.previousPage.view(label: .text(mode == .day ? "Previous day" : "Previous week"))
            }
            Button {
                step(1)
            } label: {
                MailSymbol.nextPage.view(label: .text(mode == .day ? "Next day" : "Next week"))
            }
            DatePicker("Day", selection: $date, displayedComponents: .date)
                .labelsHidden()
                .environment(\.calendar, calendar)
                .environment(\.timeZone, calendar.timeZone)
                .fixedSize()
            Spacer()
            Picker("View", selection: $mode) {
                Text("Day").tag(CalendarGridMode.day)
                Text("Week").tag(CalendarGridMode.week)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    private var sidebar: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.comfortable) {
                suggestions
                VStack(alignment: .leading, spacing: theme.metrics.spacing.standard) {
                    Text("People").font(.headline).accessibilityAddTraits(.isHeader)
                    AttendeeField(model: model).textFieldStyle(.roundedBorder)
                    if let organizer = model.organizer { person(organizer.email, organizer.displayName, nil) }
                    ForEach(people) { person($0.email ?? $0.address, $0.displayName, $0) }
                }
                hint
            }
            .padding(theme.metrics.spacing.comfortable)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var people: [EventGuest] {
        let organizer = model.organizer?.email.lowercased()
        return model.draft.allGuests.filter { $0.kind != .group && ($0.email == nil || $0.email != organizer) }
    }

    @ViewBuilder
    private var suggestions: some View {
        let found = model.suggestedTimes(times, limit: 6, for: chosen)
        if !found.isEmpty {
            VStack(alignment: .leading, spacing: theme.metrics.spacing.tight) {
                Text("Suggested times").font(.headline).accessibilityAddTraits(.isHeader)
                ForEach(found, id: \.self) { time in
                    Button(text.short(time, isAllDay: slot.isAllDay)) {
                        slot = CalendarGridRange(start: time.start, end: time.end, isAllDay: slot.isAllDay)
                        date = time.start
                    }
                    .accessibilityAddTraits(time == chosen ? .isSelected : [])
                }
            }
        }
    }

    private func person(_ address: String, _ name: String, _ guest: EventGuest?) -> some View {
        let attendance = times.attendance(of: address, at: chosen)
        return HStack(alignment: .top, spacing: theme.metrics.spacing.standard) {
            Circle().fill(color(of: address)).frame(width: 10, height: 10).padding(.top, 4)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: name).lineLimit(1).truncationMode(.middle)
                SignedWord(
                    symbol: attendance.symbol, words: text.attendance(attendance), color: attendance.color(theme))
                if let absence = times.absence(of: address, at: chosen, calendar: calendar) {
                    GuestAbsenceLine(absence: absence, text: text)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if let guest {
                Button {
                    model.draft.remove(guest)
                } label: {
                    MailSymbol.remove.view(size: .small, label: .text("Remove \(name)"))
                }
                .buttonStyle(.borderless)
            }
        }
        .help(address)
    }

    @ViewBuilder
    private var hint: some View {
        let names = model.calendarsLeftOut
        if !names.isEmpty {
            Text("Your events in \(text.names(names)) are not shown, because that calendar never makes you busy.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var footer: some View {
        HStack {
            Text(
                verbatim: CalendarGridLabels(calendar: calendar, locale: locale).spoken(slot)
            )
            .fontWeight(.semibold)
            Spacer()
            Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Use This Time") {
                model.move(to: chosen, isAllDay: slot.isAllDay)
                dismiss()
            }
            .buttonStyle(NCButtonStyle.primary)
            .keyboardShortcut(.defaultAction)
            .disabled(isUnchanged)
        }
    }

    // MARK: - The grid

    private func color(of address: String) -> Color { NCUsernameColor.color(for: address) }

    /// Everybody's busy stretches, a bar for each person nobody knows about, and the event.
    private var items: [CalendarGridItem] {
        let interval = CalendarGridDates(configuration).interval(for: mode, containing: date)
        var items: [CalendarGridItem] = []
        for (order, address) in model.peopleToAsk.enumerated() {
            let name = model.name(of: address)
            let color = NCUsernameColor.rgb(for: address)
            if let periods = times.times.periods(of: address) {
                items += periods.enumerated().map { index, period in
                    CalendarGridItem(
                        id: "\(order)/\(index)", title: title(name, period.kind), start: period.start, end: period.end,
                        color: color, isTentative: period.kind == .tentative, isFree: period.kind == .unavailable,
                        calendarOrder: order, canMove: false, canChangeAllDay: false)
                }
            } else {
                let words = text.attendance(times.attendance(of: address, at: interval))
                items.append(
                    CalendarGridItem(
                        id: "\(order)/all", title: "\(name): \(words)", start: interval.start, end: interval.end,
                        isAllDay: true, color: color, answer: .proposed, calendarOrder: order, canMove: false,
                        canChangeAllDay: false))
            }
        }
        items.append(
            CalendarGridItem(
                id: Self.slotId, title: model.draft.title.isEmpty ? String(localized: "This event") : model.draft.title,
                start: slot.start, end: slot.end, isAllDay: slot.isAllDay,
                color: model.calendar?.info.color ?? NCRGB(red: 0.5, green: 0.5, blue: 0.5), answer: .proposed,
                calendarOrder: -1, canMove: true, canChangeAllDay: model.canChangeAllDay))
        return items
    }

    private func title(_ name: String, _ kind: BusyTimes.Kind) -> String {
        switch kind {
        case .busy: name
        case .tentative: String(localized: "\(name), maybe")
        case .unavailable: String(localized: "\(name), away")
        }
    }

    private func handle(_ intent: CalendarGridIntent) {
        switch intent {
        case .create(let range):
            guard range.isAllDay == slot.isAllDay || model.canChangeAllDay else { return }
            slot = range
            selection = .item(Self.slotId)
        case .move(Self.slotId, let range), .resize(Self.slotId, let range):
            slot = range
        case .showDay(let day):
            date = day
            mode = .day
        case .reveal(let day): date = day
        case .open, .move, .resize, .drop, .showWeek: break
        }
    }

    /// The event comes along, at the same time of day.
    private func step(_ direction: Int) {
        let unit: Calendar.Component = mode == .day ? .day : .weekOfYear
        func moved(_ date: Date) -> Date { calendar.date(byAdding: unit, value: direction, to: date) ?? date }
        date = moved(date)
        slot = CalendarGridRange(start: moved(slot.start), end: moved(slot.end), isAllDay: slot.isAllDay)
    }
}
