// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import Testing

@testable import NextcloudMail

/// Which date a message is about. Every letter here was written on Tuesday 5 January 2027 and is read
/// that evening, unless it says otherwise. The machine's own clock must not matter.
@Suite("Dates in a message")
struct MessageDateFinderTests {
    private static let zone = "Europe/Berlin"

    private static func finder(
        sent: String = "2027-01-05 09:00", now: String = "2027-01-05 20:00"
    ) throws
        -> MessageDateFinder
    {
        let grid = try GridFixture(zone: zone)
        return MessageDateFinder(
            sentAt: try grid.date(sent), now: try grid.date(now), timeZone: grid.calendar.timeZone)
    }

    /// "2027-01-14 10:00 – 11:00", or the day alone, or nothing.
    private static func text(_ found: FoundDate?) throws -> String? {
        guard let found else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: zone)
        formatter.dateFormat = found.hasTime ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
        var text = formatter.string(from: found.start)
        if found.hasTime, let end = found.end {
            formatter.dateFormat = "HH:mm"
            text += " – " + formatter.string(from: end)
        } else if let end = found.end, end.timeIntervalSince(found.start) > 90_000 {
            text += " – " + formatter.string(from: end.addingTimeInterval(-1))
        }
        return text
    }

    @Test(
        "English, German and French",
        arguments: [
            ("Shall we meet on Thursday 14 January at 10:00?", "2027-01-14 10:00"),
            ("January 14, 2027 from 10:00 to 11:30 in the kitchen", "2027-01-14 10:00 – 11:30"),
            ("Dinner is on January 14.", "2027-01-14"),
            ("2027-01-14 10:00", "2027-01-14 10:00"),
            ("Thu, 14 Jan · 10:00 – 11:00", "2027-01-14 10:00 – 11:00"),
            ("The fair is from 14 to 16 January", "2027-01-14 – 2027-01-16"),
            ("Lunch on Thursday, Jan 14 at 12:00?", "2027-01-14 12:00"),
            ("Let's meet on Thursday at 10", "2027-01-07 10:00"),
            ("See you tomorrow at 3pm", "2027-01-06 15:00"),
            ("Are you there today at 11pm?", "2027-01-05 23:00"),
            ("Treffen wir uns am Donnerstag, 14. Januar 2027 um 10:00 Uhr?", "2027-01-14 10:00"),
            ("Das Essen ist am 14.01.2027 um 19 Uhr.", "2027-01-14 19:00"),
            ("Donnerstag, den 14. Januar von 10 bis 11 Uhr", "2027-01-14 10:00 – 11:00"),
            ("Passt dir Donnerstag um 10 Uhr?", "2027-01-07 10:00"),
            ("Donnerstag 9.30 Uhr in der Küche", "2027-01-07 09:30"),
            ("Bis morgen um 15 Uhr", "2027-01-06 15:00"),
            ("Morgen um 10 Uhr passt gut", "2027-01-06 10:00"),
            ("The offer is valid until 14 January 2027", "2027-01-14"),
            ("Bitte bis zum 14. Januar antworten", "2027-01-14"),
            ("Réponds-moi avant le 14 janvier", "2027-01-14"),
            ("The kitchen is closed today until 14 January 2027", "2027-01-14"),
            ("Wir sehen uns übermorgen", "2027-01-07"),
            ("Kommst du am 14. März?", "2027-03-14"),
            ("Heute Abend um 19 Uhr bei mir", "2027-01-05 19:00"),
            ("Rendez-vous le jeudi 14 janvier 2027 à 10h00", "2027-01-14 10:00"),
            ("On se voit le 14 janvier à 10 h ?", "2027-01-14 10:00"),
            ("La réunion est le 14/01/2027 à 10h30", "2027-01-14 10:30"),
            ("Jeudi à 10h ça te va ?", "2027-01-07 10:00"),
            ("À demain à 15h", "2027-01-06 15:00"),
            ("La fête est le 2 février", "2027-02-02"),
        ])
    func finds(text: String, expected: String) throws {
        #expect(try Self.text(Self.finder().date(in: text)) == expected)
    }

    @Test(
        "what only looks like a date, or could be two",
        arguments: [
            "Our support is there 24/7.", "Call me at +49 30 1234567.", "Invoice 2027-0114 over 14.01 €",
            "Order no. 20270114 has shipped", "See version 1.2.2027 of the manual", "It costs 10.50",
            "I may come in May.", "Open Mon 9-17 Uhr", "The call is at 10:00.", "© 2027 Dragonfly Inn",
            "Your parcel was sent today", "Guten Morgen Lorelai, wie geht es dir?", "Morgen zusammen,",
            "Bonjour, ce matin", "Hier ist die Liste.", "We met last Friday", "Danke für letzten Freitag",
            "Merci pour vendredi dernier", "Shall we say next Friday?", "Nächsten Freitag dann?",
            "Every Thursday at 10 we have a stand-up", "Jeden Donnerstag um 10 Uhr", "Tous les jeudis à 10h",
            // April in Paris, March in Boston.
            "Due 03/04/2027",
            // A Thursday it is not.
            "On Thursday 15 January at 10:00",
            // Two to choose from.
            "Would the 14 January or the 15 January suit you?", "Dienstag oder Donnerstag um 10 Uhr?",
            // Contracts end.
            "Valid until 31 December 2032",
            "https://dragonfly.example/2027/01/14/menu",
        ])
    func ignores(text: String) throws {
        #expect(try Self.text(Self.finder().date(in: text)) == nil)
    }

    @Test("two times on one day are a day")
    func twoTimes() throws {
        let found = try Self.finder().date(in: "On 14 January at 10:00.\nOr on 14 January at 15:00.")
        #expect(try Self.text(found) == "2027-01-14")
    }

    @Test("a date to come is preferred, and an old letter keeps its own")
    func prefersWhatIsAhead() throws {
        let text = "We met on 3 January. The next tasting is on 14 January at 10:00."
        #expect(try Self.text(Self.finder().date(in: text)) == "2027-01-14 10:00")
        let old = try Self.finder(now: "2027-06-01 12:00")
        #expect(try Self.text(old.date(in: "See you on Thursday at 10")) == "2027-01-07 10:00")
        // Both are over, and neither is what the letter is about.
        #expect(try Self.text(old.date(in: text)) == nil)
    }

    @Test("a date without a year is the one around the day of writing")
    func years() throws {
        let december = try Self.finder(sent: "2026-12-24 10:00", now: "2026-12-24 11:00")
        #expect(try Self.text(december.date(in: "Lunch on 14 January")) == "2027-01-14")
        #expect(try Self.text(december.date(in: "Photos of 1 December")) == "2026-12-01")
        #expect(try Self.text(december.date(in: "The opening is on 1 May")) == "2027-05-01")
        // The weekday says which year.
        #expect(try Self.text(december.date(in: "on Friday 14 May")) == "2027-05-14")
    }

    @Test("a time with a zone is a moment, and one without is on the reader's clock")
    func zones() throws {
        let found = try Self.finder().date(in: "The call is on 14 January 2027, 10am PST")
        #expect(try Self.text(found) == "2027-01-14 19:00")
        let grid = try GridFixture(zone: "Asia/Tokyo")
        let tokyo = MessageDateFinder(
            sentAt: try grid.date("2027-01-05 09:00"), now: try grid.date("2027-01-05 20:00"),
            timeZone: grid.calendar.timeZone)
        #expect(tokyo.date(in: "14 January 2027 at 10:00")?.start == (try grid.date("2027-01-14 10:00")))
    }

    // MARK: The sender's own words

    @Test(
        "quotes, signatures and headers are somebody else's or nobody's",
        arguments: [
            "Fine with me.\n\nOn Thu, 14 Jan 2027 at 10:00, Sookie St. James <sookie@example.invalid> wrote:\n> Shall we?",
            "Fine with me.\n\nOn Thu, 14 Jan 2027 at 10:00, Sookie St. James\n<sookie@example.invalid> wrote:\n> Shall we?",
            "Passt.\n\nAm 14.01.2027 um 10:00 schrieb Sookie St. James:\n> Geht das?",
            "D'accord.\n\nLe 14 janv. 2027 à 10:00, Sookie a écrit :\n> Ça va ?",
            "Fine.\n> Shall we meet on 14 January at 10:00?",
            "Fine.\n-----Original Message-----\nFrom: Sookie\nSent: Thursday, January 14, 2027 10:00 AM\nLunch on 15 January?",
            "Fine.\n---------- Forwarded message ---------\nDate: Thu, Jan 14, 2027 at 10:00 AM\nSubject: Menu",
            "Fine.\n-- \nSookie\nBack on 14 January",
        ])
    func ownWordsOnly(text: String) throws {
        #expect(try Self.text(Self.finder().date(subject: "Re: Menu", html: nil, plain: text)) == nil)
    }

    @Test("the same in markup")
    func markup() throws {
        let html = """
            <div>See you on <b>14 January</b> at 10:00.</div><div class="gmail_signature">Back on 20 January</div>
            <div class="gmail_quote"><div>On Mon, 4 Jan 2027 at 9:00 Sookie wrote:<br></div>
            <blockquote><div>What about 15 January?<blockquote>Or 16 January</blockquote></div></blockquote></div>
            """
        #expect(
            try Self.text(Self.finder().date(subject: nil, html: html, plain: "20 January")) == "2027-01-14 10:00")
        #expect(
            try Self.text(Self.finder().date(subject: "Dinner on 14 January", html: "<p>Coming?</p>", plain: nil))
                == "2027-01-14")
    }

    @Test("a long newsletter costs little")
    func cost() throws {
        let line = "Offer 1234: visit https://shop.example/offer?id=99 before 31.01. and save 10.50 at 9:00\n"
        let text = String(repeating: line, count: 10_000)
        let finder = try Self.finder()
        let elapsed = ContinuousClock().measure { _ = finder.date(subject: nil, html: nil, plain: text) }
        FileHandle.standardError.write(Data("  [measured] dates in \(text.count) characters: \(elapsed)\n".utf8))
        #expect(elapsed < .seconds(5))
    }
}
