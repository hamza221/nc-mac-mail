// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation

/// One moment one occurrence rings: everything the banner says and everything its actions need.
///
/// The whole value travels in the notification, because a reminder outlives the app: a click may
/// launch it, and by then the event may be gone from the mirror.
nonisolated struct EventReminder: Codable, Hashable, Sendable {
    struct Occurrence: Codable, Hashable, Sendable {
        var loginId: Int64
        var objectId: Int64
        /// `ICalRecurrenceID.rawValue`.
        var recurrenceID: String
        var start: Date
    }

    /// The message behind "Running Late".
    struct LateReply: Codable, Hashable, Sendable {
        var accountId: Int64
        var mailto: URL
    }

    enum Action: String, CaseIterable, Sendable {
        case join, snooze, open, openThread, runningLate
    }

    var occurrence: Occurrence
    var uid: String?
    var fireDate: Date
    var isSnoozed = false
    var title: String
    var body: String
    /// https, and checked by ``CallLink``.
    var joinURL: URL?
    /// The `Message-ID` of the message the event was made from.
    var sourceMessage: String?
    /// The newest message about the event, else ``sourceMessage``, when the mirror has it.
    var messageId: Int64?
    var lateReply: LateReply?

    /// The same for the same moment of the same occurrence in every plan, so that two plans can be
    /// compared. An occurrence is snoozed once at a time.
    var identifier: String {
        let place = "\(occurrence.objectId)-\(occurrence.recurrenceID)"
        return isSnoozed
            ? "reminder-snoozed-\(place)" : "reminder-\(place)-\(Int64(fireDate.timeIntervalSince1970))"
    }

    /// What the banner offers, in the order of its menu.
    var actions: [Action] {
        Action.allCases.filter { action in
            switch action {
            case .join: joinURL != nil
            case .openThread: messageId != nil
            case .runningLate: lateReply != nil
            case .snooze, .open: true
            }
        }
    }

    func snoozed(until date: Date) -> EventReminder {
        var copy = self
        copy.fireDate = date
        copy.isSnoozed = true
        return copy
    }
}

/// What the user did with a reminder.
nonisolated struct EventReminderResponse: Sendable, Equatable {
    var action: EventReminder.Action
    var reminder: EventReminder
}

/// The notification centre as ``CalendarReminders`` uses it. Tests have one that only records.
@MainActor
protocol ReminderCenter: AnyObject {
    /// The reminders macOS holds and has not shown yet.
    func pendingReminders() async -> [EventReminder]
    /// Those still in Notification Centre.
    func deliveredReminders() async -> [EventReminder]
    /// Adds a reminder, or replaces the one with its identifier.
    func schedule(_ reminder: EventReminder) async
    func removePending(identifiers: [String])
    func removeDelivered(identifiers: [String])
    /// What the Snooze action says.
    func setSnooze(minutes: Int)
    /// A response that came before, because it launched the app, is handed over at once.
    func onReminderResponse(_ handler: @escaping @MainActor (EventReminderResponse) async -> Void)
}
