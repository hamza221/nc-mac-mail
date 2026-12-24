// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import Testing

@testable import NextcloudMail

@Suite("Links and addresses of an event")
struct CallLinkTests {
    private static func event(_ lines: [String]) throws -> ICalComponent {
        let text = ["BEGIN:VCALENDAR", "BEGIN:VEVENT", "UID:a"] + lines + ["END:VEVENT", "END:VCALENDAR"]
        return try #require(try ICalendar.parse(text.joined(separator: "\r\n")).events.first).component
    }

    private static func link(_ lines: [String]) throws -> String? {
        CallLink.find(in: try event(lines), ownHosts: ["cloud.example.invalid"])?.absoluteString
    }

    @Test(arguments: [
        ("CONFERENCE;VALUE=URI;FEATURE=VIDEO:https://call.example.org/x", "https://call.example.org/x"),
        ("LOCATION:https://meet.example.org/room", "https://meet.example.org/room"),
        ("LOCATION:Kitchen or https://zoom.us/j/123?pwd=a%20b", "https://zoom.us/j/123?pwd=a%20b"),
        ("URL:https://cloud.example.invalid/call/abcd1234", "https://cloud.example.invalid/call/abcd1234"),
        (
            "URL:https://cloud.example.invalid/index.php/call/abcd1234",
            "https://cloud.example.invalid/index.php/call/abcd1234"
        ),
        (
            "DESCRIPTION:Help: https://support.zoom.us/hc\\nJoin (https://us02web.zoom.us/j/99).",
            "https://us02web.zoom.us/j/99"
        ),
        (
            "DESCRIPTION:<a href=\"https://teams.microsoft.com/l/meetup-join/1?a=1&amp;b=2\">Join</a>",
            "https://teams.microsoft.com/l/meetup-join/1?a=1&b=2"
        ),
        ("DESCRIPTION:HTTPS://meet.google.com/abc-defg-hij", "HTTPS://meet.google.com/abc-defg-hij"),
    ])
    func finds(_ line: String, _ link: String) throws { #expect(try Self.link([line]) == link) }

    @Test(arguments: [
        "CONFERENCE:http://call.example.org/x", "CONFERENCE:tel:+4930123", "CONFERENCE:javascript:alert(1)",
        "CONFERENCE:file:///etc/passwd", "CONFERENCE:https://user@call.example.org/x",
        "CONFERENCE:https://a:b@call.example.org/x", "CONFERENCE:https://", "CONFERENCE:x-app://zoom.us/j/1",
        "LOCATION:http://zoom.us/j/1", "LOCATION:https://zoom.us@example.org/j/1",
        "DESCRIPTION:https://zoom.us.example.org/j/1", "DESCRIPTION:https://example.org/?u=https://zoom.us",
        "DESCRIPTION:https://notzoom.us/j/1", "DESCRIPTION:https://meet.google.com.example.org/a",
        // A Talk path on a server nobody signed in to is only a path.
        "DESCRIPTION:https://example.org/call/abcd1234", "URL:https://example.org/agenda",
        "DESCRIPTION:https://zoom.us/", "DESCRIPTION:https://", "LOCATION:Kitchen",
    ])
    func refuses(_ line: String) throws { #expect(try Self.link([line]) == nil) }

    @Test func aLongDescriptionIsQuick() throws {
        let many = String(repeating: "https:// https://example.org/a ", count: 20_000)
        let started = ContinuousClock.now
        #expect(try Self.link(["DESCRIPTION:\(many)"]) == nil)
        #expect(try Self.link(["LOCATION:https://example.org/\(String(repeating: "a", count: 5_000))"]) == nil)
        #expect(ContinuousClock.now - started < .seconds(5))
    }

    // MARK: The message behind an event

    @Test(arguments: [
        ("URL:ncmail://open/%3Ca%40b%3E", "<a@b>"), ("DESCRIPTION:Notes\\nncmail://open/%3Ca%40b%3E\\nmore", "<a@b>"),
        ("DESCRIPTION:https://cloud.example.invalid/index.php/apps/mail/open/%3Ca%40b%3E", "<a@b>"),
        ("DESCRIPTION:https://example.org/apps/mail/open/%3Ca%40b%3E", nil), ("URL:ncmail://message/1", nil),
        ("DESCRIPTION:Doors /open/ at nine", nil),
    ])
    func theMessageItWasMadeFrom(_ line: String, _ header: String?) throws {
        #expect(EventMessageLink.messageId(in: try Self.event([line]), ownHosts: ["cloud.example.invalid"]) == header)
    }

    // MARK: Running late

    private static let accounts = [
        EventReminder.LateReply.Account(id: 1, address: "other@example.invalid"),
        EventReminder.LateReply.Account(id: 2, address: "Me@example.invalid"),
    ]

    private static func reply(_ lines: [String]) throws -> EventReminder.LateReply? {
        EventReminder.LateReply(
            try event(lines), own: ["me@example.invalid", "other@example.invalid"], accounts: accounts)
    }

    @Test func aReplyToEverybodyElse() throws {
        let reply = try #require(
            try Self.reply([
                "SUMMARY:Menu & wine? 100%", "ORGANIZER;CN=Sookie St. James:mailto:sookie@example.invalid",
                "ATTENDEE;CN=Sookie St. James:mailto:sookie@example.invalid",
                "ATTENDEE;PARTSTAT=ACCEPTED:mailto:me@example.invalid", "ATTENDEE:mailto:michel@example.invalid",
                "ATTENDEE;CUTYPE=ROOM:mailto:library@example.invalid", "ATTENDEE:urn:uuid:1",
            ]))
        // From the address that was invited.
        #expect(reply.accountId == 2)
        let fields = try #require(MailtoFields(url: reply.mailto))
        #expect(fields.to.map(\.email) == ["sookie@example.invalid", "michel@example.invalid"])
        #expect(fields.to.first?.label == "Sookie St. James")
        #expect(fields.subject == "Re: Menu & wine? 100%")
        #expect(fields.cc.isEmpty && fields.bcc.isEmpty)
        #expect(!fields.bodyIsHTML)
    }

    /// None of these may add a recipient, a field or a body.
    @Test(arguments: [
        "ATTENDEE:mailto:a@example.invalid?bcc=spy@example.org", "ATTENDEE:mailto:a@example.invalid,spy@example.org",
        "ATTENDEE:mailto:a%2Cspy@example.org", "ATTENDEE:mailto:<spy@example.org>", "ATTENDEE:mailto:nobody",
        "ATTENDEE:mailto:a b@example.org",
    ])
    func hostileAddressesAreLeftOut(_ line: String) throws { #expect(try Self.reply([line]) == nil) }

    @Test func aHostileNameIsLeftOut() throws {
        let reply = try #require(
            try Self.reply([
                "SUMMARY:<img src=x>&bcc=spy@example.org",
                "ATTENDEE;CN=\"x <spy@example.org>, y\":mailto:a@example.invalid",
            ]))
        let fields = try #require(MailtoFields(url: reply.mailto))
        #expect(fields.to == [ComposerAddress(email: "a@example.invalid")])
        #expect(fields.bcc.isEmpty)
        #expect(!fields.bodyIsHTML)
    }

    @Test func nobodyToWriteTo() throws {
        #expect(try Self.reply(["ATTENDEE:mailto:me@example.invalid"]) == nil)
        #expect(EventReminder.LateReply(try Self.event(["ATTENDEE:mailto:a@b.c"]), own: [], accounts: []) == nil)
    }
}
