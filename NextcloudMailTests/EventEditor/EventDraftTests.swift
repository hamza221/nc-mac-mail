// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NextcloudUI
import Testing

@testable import NextcloudMail

@Suite("Event draft")
@MainActor
struct EventDraftTests {
    private let berlin = TimeZone(identifier: "Europe/Berlin") ?? .gmt

    /// An event with something from every client in it.
    static let lines = [
        "UID:a", "DTSTAMP:20270101T000000Z", "SEQUENCE:3", "DTSTART;TZID=Europe/Berlin:20270114T100000",
        "DTEND;TZID=Europe/Berlin:20270114T110000", "SUMMARY;LANGUAGE=en:Supplier\\, meeting", "LOCATION:Library",
        "X-APPLE-STRUCTURED-LOCATION;VALUE=URI:geo:1,2", "DESCRIPTION;ALTREP=\"cid:1\":Price list",
        "X-ALT-DESC;FMTTYPE=text/html:<b>Price list</b>", "STATUS:CONFIRMED", "CLASS:PUBLIC", "TRANSP:OPAQUE",
        "CATEGORIES:Business,Travel", "COLOR:tomato", "RRULE:FREQ=WEEKLY;BYDAY=TH",
        "ATTACH;FMTTYPE=application/pdf;FILENAME=/Calendar/a.pdf;X-NC-FILE-ID=7;X-NC-HAS-PREVIEW=false:/f/7",
        "ORGANIZER;CN=Lorelai:mailto:lorelai@example.invalid",
        "ATTENDEE;CN=\"St. James, Sookie\";PARTSTAT=ACCEPTED;X-FOO=1:mailto:sookie@example.invalid",
        "X-UNKNOWN;A=b:keep me",
    ]
    static let alarm = ["BEGIN:VALARM", "ACTION:DISPLAY", "TRIGGER:-PT15M", "X-SOUND:chime", "END:VALARM"]

    static func component(_ lines: [String] = lines, alarm: [String] = alarm) throws -> ICalComponent {
        let text = ["BEGIN:VCALENDAR", "BEGIN:VEVENT"] + lines + alarm + ["END:VEVENT", "END:VCALENDAR", ""]
        return try #require(try ICalendar.parse(text.joined(separator: "\r\n")).events.first).component
    }

    /// The lines that differ after an edit: those that went and those that came.
    private func changes(_ edit: (inout EventDraft) throws -> Void) throws -> (gone: [String], new: [String]) {
        let before = try Self.component()
        let original = try #require(EventDraft(before, displayZone: berlin))
        var draft = original
        try edit(&draft)
        var after = before
        draft.write(to: &after, replacing: original, displayZone: berlin)
        // Reading it again gives the draft back.
        let again = try #require(EventDraft(after, displayZone: berlin))
        #expect(again.title == draft.title && again.location == draft.location && again.notes == draft.notes)
        #expect(again.times.isSameTime(as: draft.times))
        #expect(again.repetition.options == draft.repetition.options)
        #expect(again.status == draft.status && again.visibility == draft.visibility)
        #expect(again.transparency == draft.transparency && again.color == draft.color)
        #expect(Set(again.categories) == Set(draft.categories))
        #expect(again.reminders.count == draft.reminders.count && again.attachments == draft.attachments)
        let (old, new) = (before.lineTexts, after.lineTexts)
        // Whatever stayed is in the same order.
        #expect(old.filter(new.contains) == new.filter(old.contains))
        return (old.filter { !new.contains($0) }, new.filter { !old.contains($0) })
    }

    @Test func nothingChangedWritesNothing() throws {
        let result = try changes { _ in }
        #expect(result.gone.isEmpty && result.new.isEmpty)
        let component = try Self.component()
        let draft = try #require(EventDraft(component, displayZone: berlin))
        var after = component
        draft.write(to: &after, replacing: draft, displayZone: berlin)
        #expect(after == component)
    }

    @Test func eachFieldWritesItsOwnLine() throws {
        #expect(try changes { $0.title = "New; title" }.new == ["SUMMARY:New\\; title"])
        #expect(try changes { $0.title = "" }.gone == ["SUMMARY;LANGUAGE=en:Supplier\\, meeting"])
        let place = try changes { $0.location = "Kitchen" }
        #expect(place.new == ["LOCATION:Kitchen"])
        #expect(place.gone.contains("X-APPLE-STRUCTURED-LOCATION;VALUE=URI:geo:1,2"))
        let notes = try changes { $0.notes = "Two\nlines" }
        #expect(notes.new == ["DESCRIPTION:Two\\nlines"])
        #expect(notes.gone.count == 2)
        #expect(try changes { $0.status = "CANCELLED" }.new == ["STATUS:CANCELLED"])
        #expect(try changes { $0.visibility = "PRIVATE" }.new == ["CLASS:PRIVATE"])
        #expect(try changes { $0.transparency = "TRANSPARENT" }.new == ["TRANSP:TRANSPARENT"])
        #expect(try changes { $0.categories.append("Party") }.new == ["CATEGORIES:Party"])
        #expect(try changes { $0.color = "teal" }.new == ["COLOR:teal"])
        #expect(try changes { $0.color = nil }.gone == ["COLOR:tomato"])
        #expect(try changes { $0.attachments = [] }.gone.count == 1)
        #expect(
            try changes { $0.repetition.change { $0.interval = 2 } }.new == ["RRULE:FREQ=WEEKLY;INTERVAL=2;BYDAY=TH"])
        #expect(
            try changes { try $0.times.setStart(EventEditorFixture.reading("2027-01-14 12:00")) }.new == [
                "DTSTART;TZID=Europe/Berlin:20270114T120000", "DTEND;TZID=Europe/Berlin:20270114T130000",
            ])
        #expect(
            try changes { $0.times.setEndZone(.named("Asia/Tokyo")) }.new.contains(
                "DTEND;TZID=Asia/Tokyo:20270115T110000"))
    }

    @Test func remindersKeepWhatAnotherClientWrote() throws {
        let before = try Self.component()
        let original = try #require(EventDraft(before, displayZone: berlin))
        var draft = original
        draft.reminders.append(EventReminder(id: 99, seconds: -300))
        var after = before
        draft.write(to: &after, replacing: original, displayZone: berlin)
        #expect(after.lineTexts == before.lineTexts)
        #expect(after.alarms.first == before.alarms.first)
        #expect(
            after.alarms.last?.component.lineTexts == [
                "ACTION:DISPLAY", "TRIGGER:-PT5M", "DESCRIPTION:This is an event reminder.",
            ])
        draft.reminders[1].action = .email
        after = before
        draft.write(to: &after, replacing: original, displayZone: berlin)
        #expect(
            after.alarms.last?.component.lineTexts == [
                "ACTION:EMAIL", "TRIGGER:-PT5M", "DESCRIPTION:This is an event reminder.",
                "SUMMARY:Supplier\\, meeting", "ATTENDEE:mailto:sookie@example.invalid",
            ])
    }

    @Test func anAllDayEventHasNoTimeToDifferIn() throws {
        let component = try Self.component(["UID:a", "DTSTART;VALUE=DATE:20270114"], alarm: [])
        let original = try #require(EventDraft(component, displayZone: berlin))
        var draft = original
        draft.times.setStart(original.times.start.addingTimeInterval(3_600))
        #expect(!draft.differs(from: original))
        draft.title = "a"
        #expect(draft.differs(from: original))
    }

    @Test func anEditGoesOntoAnotherVersion() throws {
        let original = try #require(EventDraft(try Self.component(), displayZone: berlin))
        var mine = original
        mine.title = "Mine"
        mine.color = nil
        var theirs = original
        theirs.title = "Theirs"
        theirs.location = "Theirs"
        theirs.times.setStart(try EventEditorFixture.reading("2027-01-14 15:00"))
        let both = mine.rebased(from: original, onto: theirs)
        #expect(both.title == "Mine")
        #expect(both.color == nil)
        #expect(both.location == "Theirs")
        #expect(both.times == theirs.times)
    }

    @Test func theClosestNamedColorIsTheWebClients() {
        // Asked of `closestColor.js`.
        let expected = [
            "#0082C9": "steelblue", "#E9322D": "tomato", "#ECA700": "orange", "#46BA61": "mediumseagreen",
            "#123456": "darkslategray", "#FF6347": "tomato", "#B6469D": "orchid", "#00FFFF": "aqua",
        ]
        for (hex, name) in expected {
            #expect(NCRGB(hex: hex).map(CSSColorNames.closest) == name, "\(hex)")
        }
    }

    @Test func onlyHarmlessLinksCanBeOpened() {
        let text = "See https://nextcloud.com/a and javascript:alert(1) or file:///etc/passwd, mail me@example.com"
        #expect(EventEditorText.links(in: text).map(\.url.scheme) == ["https", "mailto"])
    }
}
