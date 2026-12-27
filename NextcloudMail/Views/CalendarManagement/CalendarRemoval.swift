// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailSync

/// What the user is about to lose with a calendar, and who else does.
nonisolated struct CalendarRemoval: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case delete
        case birthdays
        case unsubscribe
        case leave
    }

    let calendar: CalendarInfo
    let sessionId: String
    /// Events and tasks in it.
    let count: Int
    let sharedWith: [String]
    /// The server's trash bin as it was last seen. Nil when it was never asked.
    let trash: CalendarTrash?

    var kind: Kind { Self.kind(of: calendar) ?? .delete }

    /// Nil for what cannot be removed here: a delegator's calendar is theirs, and a Deck board belongs to
    /// its app.
    static func kind(of calendar: CalendarInfo) -> Kind? {
        if calendar.isDelegated || calendar.isDeck { return nil }
        switch calendar.group {
        case .own: return calendar.isBirthdays ? .birthdays : .delete
        case .shared: return .leave
        case .subscription: return .unsubscribe
        case .delegated: return nil
        }
    }

    /// The menu item.
    static func action(_ kind: Kind) -> String {
        switch kind {
        case .delete, .birthdays: String(localized: "Delete…")
        case .unsubscribe: String(localized: "Unsubscribe…")
        case .leave: String(localized: "Leave…")
        }
    }

    var title: String {
        switch kind {
        case .delete, .birthdays: String(localized: "Delete “\(calendar.name)”?")
        case .unsubscribe: String(localized: "Unsubscribe from “\(calendar.name)”?")
        case .leave: String(localized: "Leave “\(calendar.name)”?")
        }
    }

    var button: String {
        switch kind {
        case .delete, .birthdays: String(localized: "Delete")
        case .unsubscribe: String(localized: "Unsubscribe")
        case .leave: String(localized: "Leave")
        }
    }

    var message: String {
        switch kind {
        case .delete: ([lost] + others + [afterwards]).joined(separator: " ")
        case .birthdays:
            String(
                localized:
                    "The birthdays are gone from every device. Your contacts stay as they are, and the birthday calendar can be switched on again."
            )
        case .unsubscribe:
            String(
                localized:
                    "Its events are gone from every device of yours. The original calendar does not change, and you can subscribe again with its address."
            )
        case .leave:
            String(
                localized:
                    "You will not see its events any more. Nothing changes for \(owner) and everybody else, and only \(owner) can share it with you again."
            )
        }
    }

    private var owner: String { calendar.ownerName ?? String(localized: "its owner") }

    private var lost: String {
        switch count {
        case 0: String(localized: "The calendar is gone from every device.")
        case 1: String(localized: "The calendar and the 1 event or task in it are gone from every device.")
        default: String(localized: "The calendar and the \(count) events and tasks in it are gone from every device.")
        }
    }

    private static let shownNames = 3

    private var others: [String] {
        var lines: [String] = []
        if !sharedWith.isEmpty {
            let hidden = sharedWith.count - Self.shownNames
            let names =
                hidden > 1
                ? sharedWith.prefix(Self.shownNames) + [String(localized: "\(hidden) others")] : sharedWith[...]
            let list = names.formatted(.list(type: .and))
            lines.append(String(localized: "It is shared with \(list), who will lose it too."))
        }
        if calendar.publishURL != nil {
            lines.append(String(localized: "Its public link stops working for everybody who has it."))
        }
        return lines
    }

    private var afterwards: String {
        guard let trash else {
            return String(localized: "If your server has a trash bin, you can restore it from there for a while.")
        }
        guard !trash.isOff else { return String(localized: "Your server has no trash bin, so it cannot be restored.") }
        return trash.retentionDays.map {
            $0 == 1
                ? String(localized: "You can restore it from the trash bin for 1 day.")
                : String(localized: "You can restore it from the trash bin for \($0) days.")
        } ?? String(localized: "You can restore it from the trash bin.")
    }

    var doneText: String {
        switch kind {
        case .delete, .birthdays: String(localized: "“\(calendar.name)” was deleted")
        case .unsubscribe: String(localized: "Unsubscribed from “\(calendar.name)”")
        case .leave: String(localized: "You left “\(calendar.name)”")
        }
    }
}
