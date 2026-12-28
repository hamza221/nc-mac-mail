// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import Testing

@testable import NextcloudMail

/// The iMIP card's decisions (§5.9): which state an invitation is in, and the object an
/// answer writes.
@Suite("iMIP card states and answers")
struct CalendarInvitationTests {
    static let me: Set<String> = ["user@example.com"]
    /// Before the recorded invitation's 12 Nov 2026 09:00 UTC.
    static let before = Date(timeIntervalSince1970: 1_791_100_000)
    static let after = Date(timeIntervalSince1970: 1_800_000_000)

    /// The `scheduling` array of the recorded iMIP body, as the mirror stores it.
    static func recordedSchedulingJSON() throws -> String {
        let body = try JSONSerialization.jsonObject(with: try FixtureBytes.data("message-body-imip-ws34.json"))
        let scheduling = try #require((body as? [String: Any])?["scheduling"])
        return String(decoding: try JSONSerialization.data(withJSONObject: scheduling), as: UTF8.self)
    }

    static func scheduling(method: String, _ ics: String) throws -> String {
        let entry: [[String: Any]] = [["id": "1.2", "messageId": 1, "method": method, "contents": ics]]
        return String(decoding: try JSONSerialization.data(withJSONObject: entry), as: UTF8.self)
    }

    static func event(attendees: [String], method: String = "REQUEST", extra: String = "") -> String {
        let lines = attendees.joined(separator: "\r\n")
        return
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Test//EN\r\nMETHOD:\(method)\r\nBEGIN:VEVENT\r\nUID:card-1\r\nDTSTAMP:20261004T100000Z\r\nDTSTART:20261112T090000Z\r\nDTEND:20261112T093000Z\r\nSUMMARY:Planning\r\nORGANIZER;CN=Alice:mailto:alice@example.net\r\n\(lines)\r\n\(extra)END:VEVENT\r\nEND:VCALENDAR\r\n"
    }

    @Test func recordedRequestIsAnInvitationForTheAttendee() throws {
        let invitations = CalendarInvitation.invitations(schedulingJSON: try Self.recordedSchedulingJSON())
        let invitation = try #require(invitations.first)
        #expect(invitations.count == 1)
        #expect(invitation.method == .request)
        #expect(invitation.id == "1.2")
        #expect(invitation.uid == "ws34-imip-1791118152")
        #expect(invitation.state(addresses: Self.me, now: Self.before) == .invited)
        #expect(invitation.state(addresses: Self.me, now: Self.after) == .past)
        #expect(invitation.state(addresses: ["someone@else.example"], now: Self.before) == .notAttendee)
        // An answer given from this app wins over the attached NEEDS-ACTION.
        #expect(invitation.state(addresses: Self.me, answered: .declined, now: Self.before) == .answered(.declined))
    }

    @Test func addressMatchingIsCaseInsensitiveAndIncludesAliases() throws {
        let invitation = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST",
                    Self.event(attendees: ["ATTENDEE;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:Me.Alias@Example.ORG"]))
            ).first)
        #expect(invitation.state(addresses: ["me@example.org", "me.alias@example.org"], now: Self.before) == .invited)
    }

    /// The calendar speaks, also when it says that nobody has answered.
    @Test func theCalendarsAnswerWinsOverTheAttachedOne() throws {
        let invitation = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST", Self.event(attendees: ["ATTENDEE;PARTSTAT=ACCEPTED:mailto:user@example.com"]))
            )
            .first)
        #expect(invitation.state(addresses: Self.me, now: Self.before) == .answered(.accepted))
        #expect(invitation.state(addresses: Self.me, answered: .needsAction, now: Self.before) == .invited)
    }

    /// Two accounts of one login: the organiser's address is the user's too, and is not who answers.
    @Test func theAttendeeAnswersAndNotTheOrganizer() throws {
        let invitation = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST", Self.event(attendees: ["ATTENDEE:mailto:user@example.com"]))
            ).first)
        let both: Set = ["user@example.com", "alice@example.net"]
        #expect(invitation.me(in: both)?.email == "user@example.com")
        #expect(invitation.state(addresses: both, now: Self.before) == .invited)
        // The organiser's own copy of the invitation asks nothing.
        #expect(invitation.state(addresses: ["alice@example.net"], now: Self.before) == .informational)
    }

    @Test func attachedPartstatReadsAsAlreadyAnswered() throws {
        let invitation = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST", Self.event(attendees: ["ATTENDEE;PARTSTAT=TENTATIVE:mailto:user@example.com"]))
            )
            .first)
        #expect(invitation.state(addresses: Self.me, now: Self.before) == .answered(.tentative))
    }

    @Test func replyAndCancelStates() throws {
        func state(_ method: String, _ attendees: [String]) throws -> CalendarInvitation.State? {
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(method: method, Self.event(attendees: attendees, method: method))
            ).first?.state(addresses: Self.me, now: Self.before)
        }
        #expect(
            try state("REPLY", ["ATTENDEE;CN=Bob;PARTSTAT=ACCEPTED:mailto:bob@example.net"])
                == .replied(name: "Bob", partstat: .accepted))
        #expect(
            try state("REPLY", ["ATTENDEE;PARTSTAT=DECLINED:mailto:bob@example.net"])
                == .replied(name: "bob@example.net", partstat: .declined))
        #expect(
            try state(
                "REPLY", ["ATTENDEE:mailto:bob@example.net", "ATTENDEE:mailto:carol@example.net"]) == .updated)
        #expect(try state("CANCEL", ["ATTENDEE:mailto:user@example.com"]) == .cancelled)
        #expect(try state("PUBLISH", ["ATTENDEE:mailto:user@example.com"]) == .informational)
    }

    @Test func recurringSeriesIsAheadUntilItsUntil() throws {
        let open = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST",
                    Self.event(attendees: ["ATTENDEE:mailto:user@example.com"], extra: "RRULE:FREQ=WEEKLY\r\n"))
            ).first)
        #expect(open.state(addresses: Self.me, now: Self.after) == .invited)
        let ended = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST",
                    Self.event(
                        attendees: ["ATTENDEE:mailto:user@example.com"],
                        extra: "RRULE:FREQ=WEEKLY;UNTIL=20261201T000000Z\r\n"))
            ).first)
        #expect(ended.state(addresses: Self.me, now: Self.before) == .invited)
        #expect(ended.state(addresses: Self.me, now: Self.after) == .past)
    }

    static let guest = MeetingAttendee(name: "Me", email: "user@example.com")

    static func uninvited(method: String = "REQUEST", extra: String = "") throws -> CalendarInvitation {
        try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try scheduling(
                    method: method,
                    event(
                        attendees: ["ATTENDEE;CN=Invitee;PARTSTAT=NEEDS-ACTION;RSVP=TRUE:mailto:bob@example.net"],
                        method: method, extra: extra))
            ).first)
    }

    /// nextcloud/mail#14578: a forwarded REQUEST that lists none of the user's addresses
    /// still offers the buttons, unless the organiser forbade forwarding or it is no request.
    @Test func anUninvitedRecipientMayAnswerARequest() throws {
        let invitation = try Self.uninvited()
        #expect(invitation.state(addresses: Self.me, guest: Self.guest, now: Self.before) == .uninvited)
        #expect(invitation.state(addresses: Self.me, guest: Self.guest, now: Self.after) == .uninvitedPast)
        #expect(
            invitation.state(addresses: Self.me, guest: Self.guest, answered: .declined, now: Self.before)
                == .answered(.declined))
        #expect(invitation.state(addresses: Self.me, now: Self.before) == .notAttendee)
        #expect(invitation.invitedAddress(in: Self.me) == nil)

        let forbidden = try Self.uninvited(extra: "X-NC-INVITATION-FORWARDING:FALSE\r\n")
        #expect(forbidden.state(addresses: Self.me, guest: Self.guest, now: Self.before) == .notAttendee)
        let allowed = try Self.uninvited(extra: "X-NC-INVITATION-FORWARDING:TRUE\r\n")
        #expect(allowed.state(addresses: Self.me, guest: Self.guest, now: Self.before) == .uninvited)
        let cancelled = try Self.uninvited(method: "CANCEL")
        #expect(cancelled.state(addresses: Self.me, guest: Self.guest, now: Self.before) == .cancelled)
        #expect(cancelled.response(addresses: Self.me, guest: Self.guest) == nil)
    }

    /// The web adds the uninvited user with `addAttendeeFromNameAndEMail` (CN only, no ROLE
    /// or RSVP) and then sets PARTSTAT on that line; nobody else's line changes.
    @Test func answeringUninvitedAddsTheUserAsAttendee() throws {
        let invitation = try Self.uninvited()
        let answered = try #require(
            invitation.response(addresses: Self.me, guest: Self.guest)?.calendar)
        let event = try #require(answered.events.first)
        let mine = try #require(event.attendee(matching: "user@example.com"))
        #expect(mine.commonName == "Me")
        #expect(!mine.rsvp)
        #expect(mine.role == nil)
        let bob = try #require(event.attendee(matching: "bob@example.net"))
        #expect(bob.partstat == .needsAction)
        #expect(bob.rsvp)
        #expect(event.attendees.count == 2)

        let forbidden = try Self.uninvited(extra: "X-NC-INVITATION-FORWARDING:FALSE\r\n")
        #expect(forbidden.response(addresses: Self.me, guest: Self.guest) == nil)
        #expect(invitation.response(addresses: Self.me, guest: nil) == nil)
    }

    /// An attendee is answered on their own line even when a guest is known: no second line.
    @Test func anAttendeeIsNeverAddedTwice() throws {
        let invitation = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST",
                    Self.event(attendees: ["ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:User@Example.com"]))
            ).first)
        #expect(invitation.state(addresses: Self.me, guest: Self.guest, now: Self.before) == .invited)
        #expect(invitation.invitedAddress(in: Self.me) == "User@Example.com")
        let answered = try #require(
            invitation.response(addresses: Self.me, guest: Self.guest)?.calendar)
        let event = try #require(answered.events.first)
        #expect(event.attendees.count == 1)
        #expect(event.attendee(matching: "user@example.com")?.commonName == nil)
    }

    /// Two accounts of one login on one invitation: alice@example.net organises, and the
    /// message arrived in the invited one's account.
    @Test func theReceivingAccountAnswersNotTheOrganizer() throws {
        let invitation = try #require(
            CalendarInvitation.invitations(
                schedulingJSON: try Self.scheduling(
                    method: "REQUEST",
                    Self.event(attendees: [
                        "ATTENDEE;PARTSTAT=ACCEPTED:mailto:carol@example.net",
                        "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:user@example.com",
                    ]))
            ).first)
        let login: Set<String> = ["alice@example.net", "carol@example.net", "user@example.com"]
        #expect(invitation.invitedAddress(in: login, receivedBy: Self.guest) == "user@example.com")
        #expect(invitation.state(addresses: login, guest: Self.guest, now: Self.before) == .invited)
        let response = try #require(invitation.response(addresses: login, guest: Self.guest))
        #expect(response.address == "user@example.com")
        #expect(!response.joining)

        // Received in an account that is on no line: another invited account, never the organiser.
        let alias = MeetingAttendee(name: "Me", email: "alias@example.com")
        #expect(invitation.invitedAddress(in: login, receivedBy: alias) == "carol@example.net")
        #expect(invitation.invitedAddress(in: ["alice@example.net"], receivedBy: alias) == "alice@example.net")
    }

    @Test func unreadableEntriesAreDropped() throws {
        #expect(CalendarInvitation.invitations(schedulingJSON: nil).isEmpty)
        #expect(CalendarInvitation.invitations(schedulingJSON: "not json").isEmpty)
        #expect(
            CalendarInvitation.invitations(schedulingJSON: try Self.scheduling(method: "REQUEST", "BEGIN:VCARD"))
                .isEmpty)
    }
}
