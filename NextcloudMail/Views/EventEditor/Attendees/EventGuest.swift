// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore

/// Somebody who invites, or could.
nonisolated struct EventOrganizer: Hashable, Sendable {
    var email: String
    var name: String?

    var line: DirectoryProperty {
        var line = DirectoryProperty(name: "ORGANIZER", value: "mailto:" + email)
        if let name, !name.isEmpty { line.set("CN", to: [name]) }
        return line
    }

    var displayName: String { name.flatMap { $0.isEmpty ? nil : $0 } ?? email }
}

/// One `ATTENDEE` line, read for the list of people.
nonisolated struct EventGuest: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case person, group, room, resource
    }

    enum Role: String, CaseIterable, Hashable, Sendable {
        case chair = "CHAIR"
        case required = "REQ-PARTICIPANT"
        case optional = "OPT-PARTICIPANT"
        case none = "NON-PARTICIPANT"
    }

    enum Status: Hashable, Sendable {
        case accepted, tentative, declined, delegated
        /// Asked, and has not answered.
        case waiting
        /// The server sends the invitation when the event is saved.
        case notInvitedYet
        case undelivered
    }

    /// The place among the lines, because nothing says that an address is there once.
    let index: Int
    /// The line's value as written.
    let address: String
    /// Lowercased. Nil for a value that is no address.
    let email: String?
    let name: String?
    let kind: Kind
    /// Nil for a role of another client's own.
    let role: Role?
    let wantsReply: Bool
    let status: Status
    /// The groups they came with, as written.
    let groups: [String]
    /// Of a group: whoever came with it.
    var members: [EventGuest] = []

    var id: Int { index }
    var displayName: String { name ?? email ?? address }
    var isBooking: Bool { kind == .room || kind == .resource }

    init(_ line: DirectoryProperty, at index: Int) {
        self.index = index
        let attendee = ICalAttendee(property: line)
        address = line.rawValue
        email = attendee.email
        name = attendee.commonName.flatMap { $0.isEmpty ? nil : $0 }
        kind =
            switch line.parameter("CUTYPE")?.values.first?.uppercased() {
            case "GROUP": .group
            case "ROOM": .room
            case "RESOURCE": .resource
            default: .person
            }
        // Required is what a line without a role means (RFC 5545 §3.2.16).
        role = attendee.role.map { Role(rawValue: $0.uppercased()) } ?? .required
        wantsReply = attendee.rsvp
        groups = line.parameterValues("MEMBER")
        status = Self.status(of: attendee, sent: line.parameter("SCHEDULE-STATUS")?.values.first)
    }

    /// The web client's reading: the answer first, then what became of the invitation. The server notes
    /// the second on the organiser's copy only.
    private static func status(of attendee: ICalAttendee, sent: String?) -> Status {
        switch attendee.partstat {
        case .accepted: return .accepted
        case .tentative: return .tentative
        case .declined: return .declined
        case .delegated: return .delegated
        default: break
        }
        guard let sent, !sent.hasPrefix("1.0") else { return .notInvitedYet }
        return sent.hasPrefix("3") || sent.hasPrefix("5") ? .undelivered : .waiting
    }
}

extension DirectoryProperty {
    /// Changes one parameter and leaves the others where they are. Nil or empty takes it away.
    nonisolated mutating func set(_ name: String, to values: [String]?) {
        let index = parameters.firstIndex { $0.name.caseInsensitiveCompare(name) == .orderedSame }
        guard let values, !values.isEmpty else {
            if let index { parameters.remove(at: index) }
            return
        }
        if let index {
            guard parameters[index].values != values else { return }
            parameters[index].values = values
        } else {
            parameters.append(DirectoryParameter(name: name, values: values))
        }
    }
}

// MARK: - Editing the lines

/// Somebody to add, from wherever they were found.
nonisolated struct EventInvitee: Hashable, Sendable {
    var email: String
    var name: String?
    var kind = EventGuest.Kind.person
    /// The address of the group they come with.
    var group: String?

    /// The web client's line for somebody new.
    var line: DirectoryProperty {
        var line = DirectoryProperty(name: "ATTENDEE", value: "mailto:" + email)
        if let name, !name.isEmpty { line.set("CN", to: [name]) }
        let type =
            switch kind {
            case .person: "INDIVIDUAL"
            case .group: "GROUP"
            case .room: "ROOM"
            case .resource: "RESOURCE"
            }
        line.set("CUTYPE", to: [type])
        line.set("PARTSTAT", to: ["NEEDS-ACTION"])
        line.set("ROLE", to: [EventGuest.Role.required.rawValue])
        line.set("RSVP", to: ["TRUE"])
        if let group { line.set("MEMBER", to: [group]) }
        return line
    }

    /// The web client's address for a contact group, which no mail goes to.
    static func address(ofContactGroup name: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-_.")
        let escaped = name.split(separator: " ", omittingEmptySubsequences: false)
            .map { String($0).addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }
        return escaped.joined(separator: "+") + "@group"
    }
}

/// Every function here changes the lines it is about and no other: those stay byte for byte as another
/// client wrote them ([ADR-0210](../../../../docs/decisions/0210-the-editor-writes-only-what-changed.md)).
extension EventDraft {
    /// People and groups, with the members of a group inside it.
    var guests: [EventGuest] {
        let all = allGuests.filter { !$0.isBooking }
        let groups = Set(all.filter { $0.kind == .group }.map { $0.address.lowercased() })
        return all.compactMap { guest in
            if guest.kind == .group {
                var group = guest
                group.members = all.filter { member in
                    member.kind != .group
                        && member.groups.contains { $0.caseInsensitiveCompare(guest.address) == .orderedSame }
                }
                return group
            }
            return guest.groups.contains { groups.contains($0.lowercased()) } ? nil : guest
        }
    }

    /// Rooms and resources.
    var bookings: [EventGuest] { allGuests.filter(\.isBooking) }

    var allGuests: [EventGuest] { attendees.enumerated().map { EventGuest($0.element, at: $0.offset) } }

    /// The addresses of everybody on the event, groups aside.
    var guestAddresses: [String] {
        var seen: Set<String> = []
        return allGuests.filter { $0.kind != .group }.compactMap(\.email).filter { seen.insert($0).inserted }
    }

    /// Adds whoever is not there yet and is not `organizer`. Somebody who is there and also comes with a
    /// group they came with before stays; the group is noted on their line only if they came with one.
    mutating func invite(_ people: [EventInvitee], organizer: String?) {
        for person in people {
            let email = person.email.lowercased()
            guard !email.isEmpty, email != organizer?.lowercased() else { continue }
            guard let index = attendees.firstIndex(where: { ICalAttendee(property: $0).email == email }) else {
                attendees.append(person.line)
                continue
            }
            let groups = attendees[index].parameterValues("MEMBER")
            if let group = person.group, !groups.isEmpty,
                !groups.contains(where: { $0.caseInsensitiveCompare(group) == .orderedSame })
            {
                attendees[index].set("MEMBER", to: groups + [group])
            }
        }
    }

    /// Removes a line. A group takes the members along that came with nothing else.
    mutating func remove(_ guest: EventGuest) {
        guard attendees.indices.contains(guest.index) else { return }
        var gone: Set<Int> = [guest.index]
        if guest.kind == .group {
            for (index, line) in attendees.enumerated() where index != guest.index {
                let groups = line.parameterValues("MEMBER")
                let left = groups.filter { $0.caseInsensitiveCompare(guest.address) != .orderedSame }
                guard left != groups else { continue }
                if left.isEmpty { gone.insert(index) } else { attendees[index].set("MEMBER", to: left) }
            }
        }
        attendees = attendees.enumerated().filter { !gone.contains($0.offset) }.map(\.element)
    }

    mutating func setRole(_ role: EventGuest.Role, of guest: EventGuest) {
        guard attendees.indices.contains(guest.index), guest.role != role else { return }
        attendees[guest.index].set("ROLE", to: [role.rawValue])
    }

    mutating func setWantsReply(_ wantsReply: Bool, of guest: EventGuest) {
        guard attendees.indices.contains(guest.index), guest.wantsReply != wantsReply else { return }
        attendees[guest.index].set("RSVP", to: [wantsReply ? "TRUE" : "FALSE"])
    }

    /// Makes somebody else invite, as the web's "Make … the organizer". Whoever did before attends or not.
    mutating func setOrganizer(_ new: EventOrganizer, attending old: EventOrganizer?) {
        attendees.removeAll { ICalAttendee(property: $0).email == new.email.lowercased() }
        if let old { invite([EventInvitee(email: old.email, name: old.name)], organizer: new.email) }
        organizer = new.line
    }

    /// A table for a spreadsheet, as the web's "Copy attendees".
    func guestTable(_ text: EventEditorText) -> String {
        let header = [
            String(localized: "Name"), String(localized: "Email"), String(localized: "Answer"),
            String(localized: "Role"),
        ]
        let rows = allGuests.filter { !$0.isBooking }.map { guest in
            [
                guest.name ?? "", guest.email ?? guest.address, text.status(guest.status),
                guest.role.map(text.role) ?? "",
            ]
        }
        return ([header] + rows).map { $0.joined(separator: "\t") }.joined(separator: "\n")
    }
}

extension EventEditorText {
    nonisolated func status(_ status: EventGuest.Status) -> String {
        switch status {
        case .accepted: answer(.accepted)
        case .tentative: answer(.tentative)
        case .declined: answer(.declined)
        case .delegated: String(localized: "Delegated")
        case .waiting: String(localized: "No answer yet")
        case .notInvitedYet: String(localized: "Will be invited")
        case .undelivered: String(localized: "Invitation could not be delivered")
        }
    }

    nonisolated func role(_ role: EventGuest.Role) -> String {
        switch role {
        case .chair: String(localized: "Chairperson")
        case .required: String(localized: "Required")
        case .optional: String(localized: "Optional")
        case .none: String(localized: "Not taking part")
        }
    }
}
