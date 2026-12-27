// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import NextcloudUI
import Observation

/// Name, colour and the rest of a new calendar or of one that is there. Saved through the queue, so it
/// works offline.
@MainActor
@Observable
final class CalendarFormModel {
    /// Seconds from the start, or none.
    typealias Reminder = CalendarChange.Reminder

    /// What is being edited; nil for a new calendar.
    let record: CalendarRecord?
    let info: CalendarInfo?
    var name: String { didSet { if !hasOwnColor { color = NCUsernameColor.rgb(for: name) } } }
    private(set) var color: NCRGB
    var holdsTasks = false
    var isTransparent: Bool
    var isMuted: Bool
    var reminder: Reminder
    var allDayReminder: Reminder
    /// Where a new one goes: ``CalendarLogin/id``.
    var loginId: String
    private(set) var isSaving = false
    private(set) var hasFailed = false

    /// Somebody chose the colour, so it does not follow the name any more.
    private(set) var hasOwnColor: Bool
    @ObservationIgnored private let center: CalendarManagementCenter

    init(login: String, center: CalendarManagementCenter) {
        self.center = center
        record = nil
        info = nil
        name = ""
        color = NCUsernameColor.rgb(for: "")
        hasOwnColor = false
        (isTransparent, isMuted, reminder, allDayReminder) = (false, false, Reminder.none, Reminder.none)
        loginId = login
    }

    init?(_ record: CalendarRecord, sessionId: String, center: CalendarManagementCenter) {
        guard let info = CalendarInfo(record) else { return nil }
        self.center = center
        self.record = record
        self.info = info
        name = info.name
        color = info.color
        hasOwnColor = true
        isTransparent = record.isTransparent
        isMuted = record.isMuted
        reminder = Self.reminder(record.defaultAlarmPartDay)
        allDayReminder = Self.reminder(record.defaultAlarmFullDay)
        loginId = sessionId
    }

    private static func reminder(_ seconds: Int?) -> Reminder { seconds.map(Reminder.seconds) ?? Reminder.none }

    func pick(_ color: NCRGB) {
        hasOwnColor = true
        self.color = color
    }

    var logins: [CalendarLogin] { center.shell?.catalog.logins.filter { $0.rowId != nil } ?? [] }
    private var login: CalendarLogin? { logins.first { $0.id == loginId } }

    // MARK: - What applies

    /// Whether events here count as busy is the user's to say for their own calendars. The server treats
    /// what others shared as free, and answers nothing for a subscription.
    var canBeTransparent: Bool { info?.group == .own }
    var canBeMuted: Bool { info != nil && center.has(.mutedCalendars, login) }
    /// Only for calendars that get new events from the user.
    var hasReminders: Bool {
        info?.group == .own && record?.isWritable == true && record?.supportsEvents == true
            && center.has(.defaultCalendarAlarms, login)
    }
    /// Whose calendar it is, when a change is theirs too.
    var changesFor: String? { if case .delegated(let name) = info?.group { name } else { nil } }

    /// The web client's choices, and the one that is set when it is none of them.
    static func choices(isAllDay: Bool, including current: Reminder) -> [Reminder] {
        let usual = EventAlarm.suggestions(isAllDay: isAllDay).map(Reminder.seconds)
        return [Reminder.none] + usual + (current == Reminder.none || usual.contains(current) ? [] : [current])
    }

    // MARK: - Saving

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canSave: Bool {
        !trimmedName.isEmpty && !isSaving && (record == nil ? login != nil : change != CalendarChange())
    }

    private static func hex(_ color: NCRGB) -> String { WidgetSnapshot.Event.hex(color) }

    /// Only what was changed.
    var change: CalendarChange {
        guard let record, let info else {
            return CalendarChange(name: trimmedName, color: Self.hex(color))
        }
        var change = CalendarChange()
        if trimmedName != info.name { change.name = trimmedName }
        if color != info.color { change.color = Self.hex(color) }
        if canBeTransparent, isTransparent != record.isTransparent { change.isTransparent = isTransparent }
        if canBeMuted, isMuted != record.isMuted { change.isMuted = isMuted }
        if hasReminders {
            if reminder != Self.reminder(record.defaultAlarmPartDay) { change.defaultAlarmPartDay = reminder }
            if allDayReminder != Self.reminder(record.defaultAlarmFullDay) {
                change.defaultAlarmFullDay = allDayReminder
            }
        }
        return change
    }

    /// - Returns: whether it was saved, and the sheet may go.
    func save() async -> Bool {
        guard canSave else { return false }
        isSaving = true
        defer { isSaving = false }
        do {
            guard let writer = center.shell?.writer(loginId) else { throw CalendarWriteError.noSuchCalendar }
            if let id = record?.id {
                try await writer.update(calendarId: id, change)
            } else {
                guard let row = login?.rowId else { throw CalendarWriteError.noSuchCalendar }
                try await writer.createCalendar(
                    change, components: holdsTasks ? ["VEVENT", "VTODO"] : ["VEVENT"], loginId: row)
            }
            return true
        } catch {
            CalendarManagementCenter.logger.error(
                "saving a calendar failed: \(String(describing: error), privacy: .private)")
            hasFailed = true
            return false
        }
    }
}
