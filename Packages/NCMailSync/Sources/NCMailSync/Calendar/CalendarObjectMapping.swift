// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
public import NCMailCore
public import NCMailStore

extension CalendarObjectWrite {
    /// The row for an iCalendar object, whether it came from the server or from an edit here.
    ///
    /// Sync and the queue both write `calendarObject`, and both must go through this: columns
    /// extracted in two places would disagree about the same text. Nil when the object holds no
    /// event, task or journal, such as a stored `VFREEBUSY`.
    ///
    /// - Parameters:
    ///   - ics: kept as given when it is the server's text, so nothing is reformatted on the way in.
    ///   - ownAddresses: every address of the login's principal, for ``ownPartstat``.
    public init?(
        calendar: ICalendar,
        ics: String,
        href: String,
        etag: String?,
        ownAddresses: Set<String>
    ) {
        let parts = calendar.root.components.filter { ["VEVENT", "VTODO", "VJOURNAL"].contains($0.name.uppercased()) }
        // The series speaks for the object. One that holds only an override, which is what an
        // invitation to a single date of a series looks like, speaks through that.
        guard let main = parts.first(where: { $0.property("RECURRENCE-ID") == nil }) ?? parts.first else { return nil }
        let bounds = calendar.bounds()
        let own = Set(ownAddresses.map { $0.lowercased() })

        self.init(
            href: href,
            etag: etag,
            uid: main.property("UID")?.decodedValue(),
            component: main.name.uppercased(),
            ics: ics,
            summary: main.property("SUMMARY")?.decodedValue(),
            status: main.property("STATUS")?.rawValue.uppercased(),
            firstStart: bounds.map { Int64($0.firstStart.timeIntervalSince1970) },
            lastEnd: bounds?.lastEnd.map { Int64($0.timeIntervalSince1970) },
            isAllDay: (ICalEvent(component: main).start ?? ICalTodo(component: main).due)?.isDateOnly ?? false,
            ownPartstat: ICalEvent(component: main).attendees
                .first { $0.email.map(own.contains) ?? false }
                .map { ($0.partstat ?? .needsAction).rawValue },
            location: Self.text("LOCATION", in: parts),
            description: Self.text("DESCRIPTION", in: parts),
            attendees: Self.people(in: [main] + parts.filter { $0 != main })
        )
    }

    /// The distinct values over the series and its overrides, so that search also finds a date
    /// that was moved to another room.
    private static func text(_ name: String, in parts: [ICalComponent]) -> String? {
        var seen: [String] = []
        for case let value? in parts.map({ $0.property(name)?.decodedValue() })
        where !value.isEmpty && !seen.contains(value) {
            seen.append(value)
        }
        return seen.isEmpty ? nil : seen.joined(separator: "\n")
    }

    /// Everybody on the object once, with the answer the series has. Somebody invited to a single
    /// date only is found through its override.
    private static func people(in parts: [ICalComponent]) -> [CalendarAttendeeWrite] {
        var people: [CalendarAttendeeWrite] = []
        var index: [String: Int] = [:]
        for event in parts.map(ICalEvent.init) {
            let organizer = event.organizer?.email
            for person in event.attendees {
                guard let email = person.email, index[email] == nil else { continue }
                index[email] = people.count
                people.append(
                    CalendarAttendeeWrite(
                        email: email, name: person.commonName, partstat: person.partstat?.rawValue,
                        isOrganizer: email == organizer))
            }
            if let organizer, index[organizer] == nil {
                index[organizer] = people.count
                people.append(
                    CalendarAttendeeWrite(email: organizer, name: event.organizer?.commonName, isOrganizer: true))
            }
        }
        return people
    }
}
