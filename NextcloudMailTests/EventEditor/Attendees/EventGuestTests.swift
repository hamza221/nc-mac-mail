// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The lines of an event's people, and that only those the user means are written.
@Suite("Attendees: lines")
struct EventGuestTests {
    /// As several clients write them: another order, other cases, parameters of their own.
    private static let theirs = [
        "ORGANIZER;CN=Lorelai:mailto:lorelai@example.invalid",
        "ATTENDEE;ROLE=OPT-PARTICIPANT;PARTSTAT=ACCEPTED;X-NUM-GUESTS=0;CN=\"Sookie, Chef\":mailto:Sookie@example.invalid",
        "attendee;cutype=INDIVIDUAL;partstat=needs-action;schedule-status=\"1.1\":MAILTO:luke@example.invalid",
        "ATTENDEE;CUTYPE=ROOM;PARTSTAT=DECLINED:mailto:library@example.invalid",
    ]

    private func component(_ lines: [String] = theirs) throws -> ICalComponent {
        let text =
            (["BEGIN:VCALENDAR", "BEGIN:VEVENT", "DTSTART:20270114T090000Z"] + lines + [
                "END:VEVENT", "END:VCALENDAR", "",
            ])
            .joined(separator: "\r\n")
        return try #require(try ICalendar.parse(text).events.first).component
    }

    /// The attendee lines after an edit in the editor.
    private func edited(_ lines: [String] = theirs, _ edit: (inout EventDraft) throws -> Void) throws -> [String] {
        var component = try component(lines)
        let original = try #require(EventDraft(component, displayZone: .gmt))
        var draft = original
        try edit(&draft)
        draft.write(to: &component, replacing: original, displayZone: .gmt)
        return component.lineTexts.filter { $0.uppercased().hasPrefix("ATTENDEE") }
    }

    private func guest(_ draft: EventDraft, _ email: String) throws -> EventGuest {
        try #require(draft.allGuests.first { $0.email == email })
    }

    @Test func aNewPersonGetsTheWebClientsLine() throws {
        let lines = try edited { $0.invite([EventInvitee(email: "Taylor@x.invalid", name: "Taylor")], organizer: nil) }
        #expect(Array(lines.prefix(3)) == Array(Self.theirs.dropFirst()))
        #expect(
            lines.last
                == "ATTENDEE;CN=Taylor;CUTYPE=INDIVIDUAL;PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT;RSVP=TRUE:mailto:Taylor@x.invalid"
        )
    }

    @Test func nobodyIsInvitedTwiceAndNotTheOrganizer() throws {
        let lines = try edited {
            $0.invite(
                [
                    EventInvitee(email: "SOOKIE@example.invalid"), EventInvitee(email: "lorelai@example.invalid"),
                    EventInvitee(email: ""),
                ], organizer: "Lorelai@example.invalid")
        }
        #expect(lines == Array(Self.theirs.dropFirst()))
    }

    @Test func aRoleOrAReplyChangesOneParameterOfOneLine() throws {
        let lines = try edited {
            $0.setRole(.chair, of: try guest($0, "sookie@example.invalid"))
            $0.setWantsReply(true, of: try guest($0, "luke@example.invalid"))
        }
        #expect(
            lines == [
                "ATTENDEE;ROLE=CHAIR;PARTSTAT=ACCEPTED;X-NUM-GUESTS=0;CN=\"Sookie, Chef\":mailto:Sookie@example.invalid",
                "attendee;cutype=INDIVIDUAL;partstat=needs-action;schedule-status=1.1;RSVP=TRUE:MAILTO:luke@example.invalid",
                Self.theirs[3],
            ])
        // Choosing what it says already writes nothing.
        #expect(
            try edited { $0.setRole(.required, of: try guest($0, "luke@example.invalid")) }
                == Array(Self.theirs.dropFirst()))
    }

    @Test func removingLeavesTheOthers() throws {
        let lines = try edited { $0.remove(try guest($0, "luke@example.invalid")) }
        #expect(lines == [Self.theirs[1], Self.theirs[3]])
    }

    @Test func everyStatus() throws {
        func status(_ parameters: String) throws -> EventGuest.Status {
            let line = try #require(try component(["ATTENDEE\(parameters):mailto:a@x.invalid"]).property("ATTENDEE"))
            return EventGuest(line, at: 0).status
        }
        #expect(try status("") == .notInvitedYet)
        #expect(try status(";SCHEDULE-STATUS=1.0") == .notInvitedYet)
        #expect(try status(";PARTSTAT=NEEDS-ACTION;SCHEDULE-STATUS=\"1.1;Sent\"") == .waiting)
        #expect(try status(";SCHEDULE-STATUS=1.2") == .waiting)
        #expect(try status(";SCHEDULE-STATUS=3.7") == .undelivered)
        #expect(try status(";SCHEDULE-STATUS=5.1") == .undelivered)
        // An answer says more than what became of the invitation.
        #expect(try status(";SCHEDULE-STATUS=5.1;PARTSTAT=accepted") == .accepted)
        #expect(try status(";PARTSTAT=TENTATIVE") == .tentative)
        #expect(try status(";PARTSTAT=DECLINED") == .declined)
        #expect(try status(";PARTSTAT=DELEGATED") == .delegated)
    }

    // MARK: Groups

    private static let kitchen = "mailto:kitchen@group"

    @Test func aGroupIsItsLineAndItsMembersLines() throws {
        let group = EventInvitee(email: "kitchen@group", name: "Kitchen", kind: .group)
        let members = ["sookie@example.invalid", "manny@x.invalid", "tristan@x.invalid"].map {
            EventInvitee(email: $0, group: Self.kitchen)
        }
        let lines = try edited { $0.invite([group] + members, organizer: nil) }
        // Sookie was invited herself, so she does not leave with the group.
        #expect(lines[0] == Self.theirs[1])
        #expect(lines.count == 6)
        #expect(lines[3].contains("CUTYPE=GROUP") && lines[3].hasSuffix(":mailto:kitchen@group"))
        #expect(lines[4].contains(";MEMBER=\"mailto:kitchen@group\":"))

        let draft = try #require(EventDraft(try component(lines), displayZone: .gmt))
        let shown = draft.guests
        #expect(shown.map(\.displayName) == ["Sookie, Chef", "luke@example.invalid", "Kitchen"])
        #expect(shown.last?.members.map(\.email) == ["manny@x.invalid", "tristan@x.invalid"])
        #expect(draft.bookings.map(\.email) == ["library@example.invalid"])
        #expect(!draft.guestAddresses.contains("kitchen@group"))

        #expect(try edited(lines) { $0.remove(try guest($0, "kitchen@group")) } == Array(Self.theirs.dropFirst()))
    }

    @Test func aMemberOfTwoGroupsStaysWithTheOther() throws {
        let lines = [
            "ATTENDEE;CUTYPE=GROUP:mailto:a@group", "ATTENDEE;CUTYPE=GROUP:mailto:b@group",
            "ATTENDEE;MEMBER=\"mailto:a@group\",\"mailto:b@group\":mailto:manny@x.invalid",
            "ATTENDEE;MEMBER=\"mailto:a@group\":mailto:tristan@x.invalid",
        ]
        #expect(
            try edited(lines) { $0.remove(try guest($0, "a@group")) } == [
                lines[1], "ATTENDEE;MEMBER=\"mailto:b@group\":mailto:manny@x.invalid",
            ])
        // And coming with a third one is noted on the line that is there.
        let joined = try edited(lines) {
            $0.invite([EventInvitee(email: "tristan@x.invalid", group: "mailto:b@group")], organizer: nil)
        }
        #expect(joined.last == "ATTENDEE;MEMBER=\"mailto:a@group\",\"mailto:b@group\":mailto:tristan@x.invalid")
    }

    @Test func aContactGroupHasTheWebClientsAddress() {
        #expect(EventInvitee.address(ofContactGroup: "Book club & co") == "Book+club+%26+co@group")
    }

    // MARK: The rest

    @Test func anotherOrganizerCanLeaveTheFirstOneAttending() throws {
        let owner = EventOrganizer(email: "luke@example.invalid", name: "Luke")
        var draft = try #require(EventDraft(try component(), displayZone: .gmt))
        draft.setOrganizer(owner, attending: EventOrganizer(email: "lorelai@example.invalid", name: "Lorelai"))
        #expect(draft.organizer?.serializedLine == "ORGANIZER;CN=Luke:mailto:luke@example.invalid")
        #expect(
            draft.allGuests.map(\.email) == [
                "sookie@example.invalid", "library@example.invalid", "lorelai@example.invalid",
            ])
    }

    @Test func theTableIsForASpreadsheet() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .gmt
        let text = EventEditorText(calendar: calendar, locale: Locale(identifier: "en_GB"))
        let draft = try #require(EventDraft(try component(), displayZone: .gmt))
        #expect(
            draft.guestTable(text).split(separator: "\n") == [
                "Name\tEmail\tAnswer\tRole", "Sookie, Chef\tsookie@example.invalid\tAccepted\tOptional",
                "\tluke@example.invalid\tNo answer yet\tRequired",
            ])
        #expect(
            EventPeopleMenu.mail(to: ["a@x.invalid", "b@x.invalid"], about: "Tea & cake")?.absoluteString
                == "mailto:a@x.invalid,b@x.invalid?subject=Tea%20%26%20cake")
    }

    @Test func forwardingAndTheCallAreLinesToo() throws {
        let server = try #require(URL(string: "https://cloud.example.invalid"))
        var component = try component(Self.theirs + ["CONFERENCE;VALUE=URI:https://meet.example.invalid/1"])
        let original = try #require(EventDraft(component, displayZone: .gmt))
        var draft = original
        #expect(draft.forwarding == nil && !EventConversation.isIn(draft, on: server))
        draft.forwarding = "FALSE"
        let link = EventConversation.link(token: "abc123", on: server)
        #expect(EventConversation.add(link, to: &draft))
        #expect(EventConversation.token(of: draft, on: server) == "abc123")
        draft.write(to: &component, replacing: original, displayZone: .gmt)
        #expect(component.lineTexts.contains("X-NC-INVITATION-FORWARDING:FALSE"))
        #expect(
            component.properties("CONFERENCE").map(\.serializedLine) == [
                "CONFERENCE;VALUE=URI;LABEL=Nextcloud Talk;FEATURE=AUDIO,VIDEO,CHAT:https://cloud.example.invalid/index.php/call/abc123"
            ])
        #expect(component.text("LOCATION") == "https://cloud.example.invalid/index.php/call/abc123")

        // There is a place already: under the description then.
        draft = original
        draft.location = "Library"
        draft.notes = "Bring chairs"
        #expect(!EventConversation.add(link, to: &draft))
        #expect(draft.notes == "Bring chairs\n\nhttps://cloud.example.invalid/index.php/call/abc123")
    }

    @Test func onlyThisServersConversationsCount() throws {
        let server = try #require(URL(string: "https://cloud.example.invalid"))
        var draft = try #require(EventDraft(try component(), displayZone: .gmt))
        for (location, token) in [
            ("https://cloud.example.invalid/call/abc", "abc"), ("https://other.invalid/call/abc", nil),
            ("http://cloud.example.invalid/call/abc", nil), ("https://cloud.example.invalid/apps/files", nil),
            ("Library", nil),
        ] {
            draft.location = location
            #expect(EventConversation.token(of: draft, on: server) == token)
        }
        draft.notes = "We meet at https://cloud.example.invalid/index.php/call/xyz as always"
        #expect(EventConversation.isIn(draft, on: server) && EventConversation.token(of: draft, on: server) == nil)
        #expect(EventConversation.userId(ofPrincipal: "/principals/users/m%20g/") == "m g")
    }
}
