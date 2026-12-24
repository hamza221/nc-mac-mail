// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Calendar files")
@MainActor
struct CalendarImportTests {
    private static func file(_ events: [[String]]) -> String {
        let parts = events.flatMap { ["BEGIN:VEVENT"] + $0 + ["END:VEVENT"] }
        return (["BEGIN:VCALENDAR", "VERSION:2.0", "METHOD:PUBLISH"] + parts + ["END:VCALENDAR", ""])
            .joined(separator: "\r\n")
    }

    private static func read(_ text: String) throws(CalendarFile.Failure) -> CalendarFile {
        try CalendarFile(Data(text.utf8), timeZone: .gmt, own: ["me@example.invalid"])
    }

    // MARK: Reading

    @Test func oneObjectPerEvent() throws {
        let file = try Self.read(
            Self.file([
                ["UID:a", "SUMMARY:Series", "DTSTART:20270104T093000Z", "RRULE:FREQ=DAILY"],
                ["UID:b", "DTSTART;VALUE=DATE:20270101", "ATTENDEE:mailto:guest@example.invalid"],
                ["UID:a", "SUMMARY:Moved", "DTSTART:20270105T113000Z", "RECURRENCE-ID:20270105T093000Z"],
                ["SUMMARY:Nameless", "DTSTART:20270104T093000Z", "ATTENDEE:mailto:me@example.invalid"],
            ]))
        #expect(file.items.map(\.title) == ["Series", "Untitled event", "Nameless"])
        #expect(file.items.map(\.isRecurring) == [true, false, false])
        #expect(file.items.map(\.isAllDay) == [false, true, false])
        #expect(file.items.map(\.hasGuests) == [false, true, false])
        #expect(file.items[0].object.events.count == 2)
        #expect(!file.items[2].uid.isEmpty)
    }

    @Test(arguments: [
        ("", CalendarFile.Failure.notACalendar), ("hello", .notACalendar), ("BEGIN:VCALENDAR\r\n", .notACalendar),
        ("BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nEND:VCALENDAR\r\nEND:VEVENT\r\n", .notACalendar),
        ("BEGIN:VCARD\r\nEND:VCARD\r\n", .notACalendar), ("BEGIN:VCALENDAR\r\nEND:VCALENDAR\r\n", .empty),
        ("BEGIN:VCALENDAR\r\nBEGIN:VJOURNAL\r\nUID:a\r\nEND:VJOURNAL\r\nEND:VCALENDAR\r\n", .empty),
    ])
    func malformed(_ text: String, _ failure: CalendarFile.Failure) {
        #expect(throws: failure) { try Self.read(text) }
    }

    /// Taking apart a hundred thousand components inside one another overflows the stack.
    @Test(arguments: ["BEGIN:X", "begin:x", "a.BEGIN:X", "BEGIN;b=c:X", "BE\r\n GIN:X"])
    func nestedTooDeep(_ begin: String) {
        let count = 100_000
        let text =
            "BEGIN:VCALENDAR\r\n" + String(repeating: begin + "\r\n", count: count)
            + String(repeating: "END:X\r\n", count: count) + "END:VCALENDAR\r\n"
        #expect(throws: CalendarFile.Failure.notACalendar) { try Self.read(text) }
    }

    @Test func oversized() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "ws58-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: url) }
        #expect(throws: CalendarFile.Failure.unreadable) { try CalendarFile.read(url, timeZone: .gmt) }
        try Data(count: CalendarFile.maximumSize + 1).write(to: url)
        #expect(throws: CalendarFile.Failure.tooLarge) { try CalendarFile.read(url, timeZone: .gmt) }
        let many = Self.file((0...CalendarFile.maximumItems).map { ["UID:\($0)", "DTSTART:20270104T093000Z"] })
        #expect(throws: CalendarFile.Failure.tooManyEvents) { try Self.read(many) }
    }

    // MARK: Choosing and importing

    private struct Fixture {
        let mirror: CalendarMirrorFixture
        let shell: CalendarShell
        let personal: Int64
        let tasks: Int64

        @MainActor
        func model(_ text: String) throws -> CalendarImportModel {
            let url = FileManager.default.temporaryDirectory.appending(path: "ws58-\(UUID().uuidString).ics")
            try Data(text.utf8).write(to: url)
            return CalendarImportModel(.init(url: url, isTemporary: false), shell: shell, store: mirror.store)
        }

        func titles(_ calendarId: Int64, _ uids: [String]) async throws -> [String?] {
            var titles: [String?] = []
            for uid in uids {
                titles += try await mirror.store.calendarObjects(uid: uid, loginId: mirror.logins[0].id)
                    .filter { $0.calendarId == calendarId }.map(\.summary)
            }
            return titles
        }
    }

    private func fixture() async throws -> Fixture {
        let mirror = try await CalendarMirrorFixture()
        _ = try await mirror.calendar("Holidays") { $0.isWritable = false }
        let tasks = try await mirror.calendar("Tasks", position: 1) {
            $0.supportsEvents = false
            $0.supportsTasks = true
        }
        let personal = try await mirror.calendar("Personal", position: 2) { $0.isDefaultSchedule = true }
        let shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        #expect(await waitUntil { shell.catalog.isLoaded })
        let queue = MutationQueue(store: mirror.store)
        shell.writer = { [id = mirror.logins[0].sessionId] in $0 == id ? queue.calendar : nil }
        return Fixture(mirror: mirror, shell: shell, personal: personal, tasks: tasks)
    }

    private static let three = file([
        ["UID:new", "SUMMARY:New", "DTSTART:20270104T093000Z"],
        ["UID:known", "SUMMARY:From the file", "DTSTART:20270104T093000Z"],
        ["UID:other", "SUMMARY:Elsewhere", "DTSTART:20270104T093000Z"],
    ])

    private func seedKnown(_ f: Fixture) async throws {
        try await f.mirror.add("known", ["SUMMARY:Mine", "DTSTART:20270104T093000Z"], to: f.personal)
        try await f.mirror.add("other", ["SUMMARY:Theirs", "DTSTART:20270104T093000Z"], to: f.tasks)
    }

    @Test func whatIsThereIsNotOverwrittenByItself() async throws {
        let f = try await fixture()
        try await seedKnown(f)
        let model = try f.model(Self.three)
        await model.load()
        #expect(model.phase == .choosing)
        #expect(model.targets.map(\.displayName) == ["Tasks", "Personal"])
        #expect(model.target?.id == f.personal)
        #expect(model.known == [1: .here, 2: .elsewhere("Tasks")])
        #expect(model.selected == [0])

        model.start()
        await model.finish()
        #expect(model.phase == .finished(imported: 1, failed: 0))
        #expect(try await f.titles(f.personal, ["new", "known", "other"]) == ["New", "Mine"])
    }

    @Test func theUserCanReplaceIt() async throws {
        let f = try await fixture()
        try await seedKnown(f)
        let model = try f.model(Self.three)
        await model.load()
        for item in model.items { model.select(item, true) }
        model.start()
        await model.finish()
        #expect(model.phase == .finished(imported: 3, failed: 0))
        #expect(
            try await f.titles(f.personal, ["new", "known", "other"]) == ["New", "From the file", "Elsewhere"])
    }

    @Test func aCalendarTakesWhatItCan() async throws {
        let f = try await fixture()
        let model = try f.model(Self.three.replacingOccurrences(of: "VEVENT", with: "VTODO"))
        await model.load()
        // All tasks, so the default calendar is not the one.
        #expect(model.target?.id == f.tasks)
        #expect(model.selected == [0, 1, 2])
        await model.choose(model.targets.last)
        #expect(model.selected.isEmpty)
        model.select(model.items[0], true)
        #expect(model.selected.isEmpty)
    }

    @Test func signedOutInBetween() async throws {
        let f = try await fixture()
        let model = try f.model(Self.three)
        await model.load()
        f.shell.writer = { _ in nil }
        model.start()
        await model.finish()
        #expect(model.phase == .finished(imported: 0, failed: 3))
    }

    // MARK: Subscribing

    @Test func aSubscriptionIsOnlyOffered() async throws {
        let f = try await fixture()
        let url = try #require(URL(string: "webcal://feeds.example.org/school.ics"))
        let model = CalendarSubscribeModel(url, shell: f.shell, store: f.mirror.store)
        await model.calendarsChanged()
        let before = try await f.mirror.store.calendars(loginId: f.mirror.logins[0].id).count
        #expect(model.name == "feeds.example.org")
        #expect(model.canSubscribe)
        model.name = " "
        #expect(!model.canSubscribe)
        model.name = "School"
        await model.subscribe()
        #expect(model.phase == .done)
        let calendars = try await f.mirror.store.calendars(loginId: f.mirror.logins[0].id)
        #expect(calendars.count == before + 1)
        let added = try #require(calendars.first { $0.displayName == "School" })
        #expect(added.sourceURL == url.absoluteString)
        #expect(!added.isWritable)

        let again = CalendarSubscribeModel(
            try #require(URL(string: "https://feeds.example.org/school.ics")), shell: f.shell, store: f.mirror.store)
        await again.calendarsChanged()
        #expect(again.isKnown && !again.canSubscribe)
    }
}
