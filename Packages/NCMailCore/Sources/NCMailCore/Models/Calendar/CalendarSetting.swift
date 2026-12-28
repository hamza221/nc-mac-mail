// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation

/// The Calendar app's settings a client may write.
///
/// Write only: the server has no route to read them back, which is why the app keeps its own
/// copy (ADR-0146). Values are strings, `yes` and `no` for the switches.
public enum CalendarSetting: String, Sendable, CaseIterable {
    /// `timeGridDay`, `timeGridWeek`, `dayGridMonth`, `multiMonthYear` or `listMonth`.
    case view
    case skipPopover
    case showWeekends
    case showWeekNumbers = "showWeekNr"
    /// An identifier such as `Europe/Berlin`, or `automatic`.
    case timeZone = "timezone"
    case eventLimit
    /// `00:05:00`, `00:10:00`, `00:15:00`, `00:20:00`, `00:30:00` or `01:00:00`.
    case slotDuration
    /// `none`, or seconds from the start, zero or less.
    case defaultReminderPartDay
    /// `none`, or seconds from midnight.
    case defaultReminderFullDay
    case showTasks
    case showCompletedTasks
    case showDeclined
    case tasksSidebar
    case attachmentsFolder
}
