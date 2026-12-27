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

    @Test func unreadableEntriesAreDropped() throws {
        #expect(CalendarInvitation.invitations(schedulingJSON: nil).isEmpty)
        #expect(CalendarInvitation.invitations(schedulingJSON: "not json").isEmpty)
        #expect(
            CalendarInvitation.invitations(schedulingJSON: try Self.scheduling(method: "REQUEST", "BEGIN:VCARD"))
                .isEmpty)
    }
}
