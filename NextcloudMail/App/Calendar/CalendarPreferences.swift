// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// What the user chose about the calendar, as far as the web client has the same setting.
///
/// Kept on this Mac, starting from the server's defaults, and written through
/// ([ADR-0146](../../../docs/decisions/0146-calendar-preferences-are-local-and-written-through.md)).
/// Change it with ``CalendarShell/change(_:)``.
nonisolated struct CalendarPreferences: Equatable, Sendable {
    var display = CalendarDisplay()
    /// The zone everything of the calendar is shown in. Nil: the Mac's.
    var timeZone: TimeZone?
    /// The reminder of a new event, in seconds from its start, where its calendar has none of its own.
    var reminder: Int?
    /// The same for an all-day event.
    var allDayReminder: Int?
    /// Where files of this Mac go that are attached to an event.
    var attachmentsFolder = defaultAttachmentsFolder

    static let defaultAttachmentsFolder = "/Calendar"
    static let automaticZone = "automatic"
    private static let none = "none"

    init() {}

    /// Every one of them in the server's spelling, which is also how this Mac keeps it.
    var values: [CalendarSetting: String] {
        [
            .showWeekends: Self.text(display.showsWeekends),
            .showWeekNumbers: Self.text(display.showsWeekNumbers),
            .eventLimit: Self.text(display.limitsEvents),
            .slotDuration: String(format: "%02d:%02d:00", display.density.minutes / 60, display.density.minutes % 60),
            .showDeclined: Self.text(display.events.showsDeclined),
            .showTasks: Self.text(display.events.showsTasks),
            .showCompletedTasks: Self.text(display.events.showsCompletedTasks),
            .timeZone: timeZone?.identifier ?? Self.automaticZone,
            .defaultReminderPartDay: reminder.map(String.init) ?? Self.none,
            .defaultReminderFullDay: allDayReminder.map(String.init) ?? Self.none,
            .attachmentsFolder: attachmentsFolder,
        ]
    }

    /// A value that is missing, or that this version cannot read, is the default.
    init(_ values: [CalendarSetting: String]) {
        func flag(_ setting: CalendarSetting, _ fallback: Bool) -> Bool {
            values[setting].map { $0 == "yes" } ?? fallback
        }
        display.showsWeekends = flag(.showWeekends, display.showsWeekends)
        display.showsWeekNumbers = flag(.showWeekNumbers, display.showsWeekNumbers)
        display.limitsEvents = flag(.eventLimit, display.limitsEvents)
        display.events.showsDeclined = flag(.showDeclined, display.events.showsDeclined)
        display.events.showsTasks = flag(.showTasks, display.events.showsTasks)
        display.events.showsCompletedTasks = flag(.showCompletedTasks, display.events.showsCompletedTasks)
        let length = values[.slotDuration]?.split(separator: ":").compactMap { Int($0) } ?? []
        if length.count == 3, let density = CalendarGridConfiguration.Density(rawValue: length[0] * 60 + length[1]) {
            display.density = density
        }
        timeZone = values[.timeZone].flatMap { $0 == Self.automaticZone ? nil : TimeZone(identifier: $0) }
        reminder = values[.defaultReminderPartDay].flatMap { Int($0) }
        allDayReminder = values[.defaultReminderFullDay].flatMap { Int($0) }
        if let folder = values[.attachmentsFolder], folder.hasPrefix("/") { attachmentsFolder = folder }
    }

    /// Where this Mac keeps its copy.
    static func metaKey(_ setting: CalendarSetting) -> String {
        setting == .attachmentsFolder ? "calendar.attachmentsFolder" : "calendar.setting.\(setting.rawValue)"
    }

    private static func text(_ isOn: Bool) -> String { isOn ? "yes" : "no" }
}

extension CalendarGridMode {
    /// The web client's name of the view. It has none for a list of a year.
    nonisolated var savedName: String? {
        switch self {
        case .day: "timeGridDay"
        case .week: "timeGridWeek"
        case .month: "dayGridMonth"
        case .year: "multiMonthYear"
        case .list: "listMonth"
        case .yearList, .compactDay: nil
        }
    }
}
