// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NextcloudUI

/// One occurrence of an event or task, with what an interface says about it.
///
/// ``CalendarGridItem`` is how it is drawn; this is what it is. Found by the item's id in
/// ``CalendarEventsSnapshot``.
nonisolated struct CalendarEvent: Identifiable, Hashable, Sendable {
    struct Person: Hashable, Sendable {
        let email: String?
        let name: String?
        /// `PARTSTAT`; nil when the line has none.
        let answer: Answer?

        var displayName: String { name ?? email ?? "" }
    }

    /// `ICalPartstat`, without the values nothing is drawn for.
    enum Answer: Hashable, Sendable {
        case accepted, tentative, declined, needsAction

        init?(_ partstat: ICalPartstat?) {
            switch partstat {
            case .accepted: self = .accepted
            case .tentative: self = .tentative
            case .declined: self = .declined
            case .needsAction: self = .needsAction
            default: return nil
            }
        }
    }

    enum Kind: Hashable, Sendable {
        case event
        /// Percent done, when the task says.
        case task(isCompleted: Bool, percent: Int?)
    }

    enum Status: Hashable, Sendable {
        case confirmed, tentative, cancelled
    }

    /// What does not depend on which occurrence it is, unless one was changed on its own.
    struct Details: Hashable, Sendable {
        var kind: Kind
        var title: String
        var status: Status
        var isFree: Bool
        var location: String?
        var description: String?
        var organizer: Person?
        var attendees: [Person]
        /// The event's own, which replaces the calendar's.
        var color: NCRGB?
        /// A Deck card's labels, an event's categories.
        var categories: [String] = []
    }

    let id: CalendarGridItem.ID
    let objectId: Int64
    let recurrenceID: ICalRecurrenceID
    let details: Details
    let start: Date
    let end: Date
    let isAllDay: Bool
    let isRecurring: Bool
}

/// Why a series is not shown in full.
nonisolated enum CalendarSeriesLimit: Hashable, Sendable {
    /// Its rule is one this app cannot expand: only the first date is there.
    case unsupportedRule
    /// More dates than a view may cost: the first ones are there.
    case cutShort
}

/// A series that is not shown in full, for the line under the grid.
nonisolated struct CalendarSeriesNotice: Identifiable, Hashable, Sendable {
    /// The object's.
    let id: Int64
    let title: String
    let limit: CalendarSeriesLimit

    var text: String {
        switch limit {
        case .unsupportedRule:
            String(localized: "“\(title)” repeats in a way this app cannot show. Only its first date is here.")
        case .cutShort:
            String(localized: "Not every date of “\(title)” could be worked out.")
        }
    }

    static func text(for notices: [CalendarSeriesNotice]) -> String? {
        guard let first = notices.first else { return nil }
        return notices.count == 1
            ? first.text : String(localized: "\(notices.count) series are not shown with all their dates.")
    }
}

/// An event with what depends on whose calendar it is in.
nonisolated struct CalendarEventEntry: Identifiable, Hashable, Sendable {
    let event: CalendarEvent
    let calendar: CalendarInfo
    /// The user's own answer; nil when they are not invited.
    let ownAnswer: CalendarEvent.Answer?
    let isOrganizer: Bool
    let limit: CalendarSeriesLimit?
    /// Whether it can be dragged: the web's rule (`isOrganizerOrDelegate`), decided where the login's
    /// addresses are known.
    var canMove = false

    var id: CalendarGridItem.ID { event.id }

    var isTask: Bool { event.details.kind != .event }

    /// - Parameters:
    ///   - limit: a series this app cannot expand is not rewritten either.
    static func canMove(
        _ details: CalendarEvent.Details, in calendar: CalendarInfo, of login: CalendarLogin,
        limit: CalendarSeriesLimit? = nil
    ) -> Bool {
        guard calendar.isWritable, limit != .unsupportedRule else { return false }
        // Without the user's address nobody can say whose meeting it is, and the server decides.
        guard let organizer = details.organizer, !login.addresses.isEmpty else { return true }
        guard let email = organizer.email?.lowercased() else { return false }
        return login.addresses.contains(email)
            || calendar.delegatorURL.flatMap { login.delegators[$0]?.contains(email) } ?? false
    }

    /// How it is drawn: the web client's rules (`eventSourceFunction.js`), one style for each line
    /// of its legend. Whether it is past is the grid's to say, since that changes by the minute.
    func item(order: Int) -> CalendarGridItem {
        let details = event.details
        var item = CalendarGridItem(
            id: event.id, title: details.title, start: event.start, end: event.end, isAllDay: event.isAllDay,
            color: details.color ?? calendar.color, answer: answer,
            isTentative: details.status == .tentative || ownAnswer == .tentative, isFree: details.isFree,
            isCancelled: details.status == .cancelled, location: details.location, calendarName: calendar.name,
            calendarOrder: order, canMove: canMove,
            // Every date of a series has to be of the same kind.
            canChangeAllDay: canMove && !event.isRecurring)
        if case .task(let isCompleted, let percent) = details.kind {
            item.kind = .task(isCompleted: isCompleted)
            if let percent {
                let title = details.title.isEmpty ? String(localized: "Untitled task") : details.title
                item.title = String(localized: "\(title) (\(percent)%)")
            }
        } else {
            item.hasAttendees = !details.attendees.isEmpty
        }
        return item
    }

    private var answer: CalendarGridItem.Answer {
        switch ownAnswer {
        case .needsAction: return .needsAction
        case .declined: return .declined
        default:
            let attendees = event.details.attendees
            let isRefused = isOrganizer && !attendees.isEmpty && attendees.allSatisfy { $0.answer == .declined }
            return isRefused ? .allDeclined : .settled
        }
    }
}

// MARK: - Reading a component

extension CalendarEvent.Details {
    nonisolated init(_ component: ICalComponent) {
        let event = ICalEvent(component: component)
        let status = event.status?.uppercased()
        if component.name.uppercased() == "VTODO" {
            let percent = ICalTodo(component: component).percentComplete
            kind = .task(isCompleted: percent == 100 || status == "COMPLETED", percent: percent)
        } else {
            kind = .event
        }
        title = (event.summary ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        self.status =
            switch status {
            case "CANCELLED": .cancelled
            case "TENTATIVE": .tentative
            default: .confirmed
            }
        isFree = kind == .event && component.property("TRANSP")?.rawValue.uppercased() == "TRANSPARENT"
        location = event.location.flatMap { $0.isEmpty ? nil : $0 }
        description = event.eventDescription.flatMap { $0.isEmpty ? nil : $0 }
        organizer = event.organizer.map(CalendarEvent.Person.init)
        attendees = event.attendees.map(CalendarEvent.Person.init)
        color = component.property("COLOR").flatMap { CSSColorNames.color($0.rawValue) }
        categories = component.properties("CATEGORIES").flatMap { $0.decodedComponents(separator: ",") }.filter {
            !$0.isEmpty
        }
    }
}

extension CalendarEvent.Person {
    nonisolated init(_ attendee: ICalAttendee) {
        self.init(email: attendee.email, name: attendee.commonName, answer: .init(attendee.partstat))
    }
}
