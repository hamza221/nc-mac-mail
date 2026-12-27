// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import NextcloudUI
import Testing

@testable import NextcloudMail

/// What is queued, what is offered, and what a question says.
@Suite("Calendar management")
@MainActor
struct CalendarManagementTests {
    // MARK: - The list

    @Test("a Deck board and a task list have groups of their own, and My calendars is always there")
    func groups() async throws {
        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("To do") {
            $0.supportsEvents = false
            $0.supportsTasks = true
        }
        try await mirror.calendar("Deck: Opening") { $0.url = "/calendars/user/app-generated--deck--board-7/" }
        let list = CalendarListSections(await mirror.catalog().logins)
        #expect(list.sections.map(\.id.group) == [.own, .deck, .tasks])
        #expect(list.sections[0].calendars.isEmpty)
    }

    @Test("moving a calendar keeps the other groups, and leaves the delegator's order alone")
    func order() async throws {
        let f = try await CalendarManagementFixture()
        let list = CalendarListSections(f.shell.catalog.logins)
        let own = list.sections[0]
        #expect(list.order(moving: [0], to: 2, in: own.id) == [f.second, f.own, f.kitchen, f.feed])
        #expect(list.order(moving: [1], to: 0, in: own.id) == [f.second, f.own, f.kitchen, f.feed])
        #expect(list.order(moving: [0], to: 0, in: own.id) == [f.own, f.second, f.kitchen, f.feed])
        #expect(!CalendarListSections.Group.delegated("michel").canReorder)

        f.center.reorder(list.order(moving: [0], to: 2, in: own.id), sessionId: f.sessionId)
        #expect(await waitUntil { f.shell.catalog.logins[0].calendars.first?.id == f.second })
        #expect(try await f.record(f.desk).position == 3)
        // Dragonfly Inn, Personal and School got other numbers. Kitchen kept its own.
        #expect(try await f.rows().count == 3)
    }

    @Test("without a login to write to, a change says so and nothing moves")
    func noWriter() async throws {
        let f = try await CalendarManagementFixture()
        f.shell.writer = { _ in nil }
        f.center.reorder([f.second, f.own], sessionId: f.sessionId)
        #expect(await waitUntil { f.center.failure != nil })
        #expect(try await f.record(f.own).position == 0)
        await f.center.askToRemove(try f.info(f.own), in: f.shell.view)
        await f.center.remove(try #require(f.center.question?.removal))
        #expect(f.center.removed.isEmpty)
        #expect(f.center.find(f.own) != nil)
        #expect(await !(CalendarFormModel(login: f.sessionId, center: f.center)).save())
    }

    // MARK: - What applies

    @Test("who may delete, leave, share and rename what")
    func rights() async throws {
        let f = try await CalendarManagementFixture()
        #expect(CalendarRemoval.kind(of: try f.info(f.own)) == .delete)
        #expect(CalendarRemoval.kind(of: try f.info(f.kitchen)) == .leave)
        #expect(CalendarRemoval.kind(of: try f.info(f.feed)) == .unsubscribe)
        #expect(CalendarRemoval.kind(of: try f.info(f.desk)) == nil)
        // The server calls a calendar shared with write access shareable, and refuses.
        #expect(try f.info(f.own).canShare && !f.info(f.kitchen).canShare)
        #expect(CalendarRowMenu.canEdit(try f.info(f.desk)))

        let mirror = try await CalendarMirrorFixture()
        try await mirror.calendar("Read") {
            $0.delegatorURL = "/principals/users/michel/"
            $0.isWritable = false
        }
        try await mirror.calendar("Birthdays") { $0.url = "/calendars/user/contact_birthdays/" }
        try await mirror.calendar("Board") { $0.url = "/calendars/user/app-generated--deck--board-7/" }
        let calendars = await mirror.catalog().logins[0].calendars
        let read = try #require(calendars.first { $0.name == "Read" })
        #expect(!CalendarRowMenu.canEdit(read))
        #expect(CalendarRemoval.kind(of: try #require(calendars.first { $0.name == "Birthdays" })) == .birthdays)
        #expect(CalendarRemoval.kind(of: try #require(calendars.first { $0.name == "Board" })) == nil)
    }

    @Test("mute, default reminders, pages, delegates: only where the server has them")
    func hiddenFeatures() async throws {
        let new = try await CalendarManagementFixture()
        let old = try await CalendarManagementFixture(version: 33, apps: [])
        let never = try await CalendarManagementFixture(version: nil)
        for f in [new, old, never] {
            let form = try await f.form(f.own)
            #expect(form.canBeMuted == (f.shell === new.shell))
            #expect(form.hasReminders == (f.shell === new.shell))
            #expect(form.canBeTransparent)
            #expect((CalendarManagementPlaces(f.shell).delegates != nil) == (f.shell === new.shell))
            #expect(CalendarManagementPlaces(f.shell).trash != nil)
        }
        // One version has the reminders and not the mute.
        let between = try await CalendarManagementFixture(version: 34)
        let form = try await between.form(between.own)
        #expect(form.hasReminders && !form.canBeMuted)

        let shared = try await new.form(new.kitchen)
        #expect(!shared.canBeTransparent && !shared.hasReminders && shared.canBeMuted && shared.changesFor == nil)
        #expect(try await new.form(new.desk).changesFor == "michel")
        #expect(try await !new.form(new.feed).canBeTransparent)
    }

    @Test("a server whose trash bin is off has no entry for it")
    func trashOff() async throws {
        let f = try await CalendarManagementFixture()
        try await f.keepTrash(CalendarTrash(retentionDays: 0, bin: URL(filePath: "/bin/"), items: []))
        await f.center.askForTrash()
        #expect(CalendarManagementPlaces(f.shell).trash == nil)
        try await f.keepTrash(CalendarTrash(retentionDays: 30, bin: URL(filePath: "/bin/"), items: []))
        await f.center.askForTrash()
        #expect(CalendarManagementPlaces(f.shell).trash == f.sessionId)
        // Asked once per launch, and the failure changed nothing.
        #expect(await f.server.log.count == 1)
    }

    // MARK: - New and edited

    @Test("a new calendar is there at once, with tasks when asked for, and its colour follows its name")
    func newCalendar() async throws {
        let f = try await CalendarManagementFixture()
        let form = CalendarFormModel(login: f.sessionId, center: f.center)
        #expect(!form.canSave)
        form.name = "  "
        #expect(!form.canSave)
        form.name = " Garden "
        #expect(form.color == NCUsernameColor.rgb(for: " Garden "))
        let red = try #require(NCRGB(hex: "FF0000"))
        form.pick(red)
        form.name = "Garden"
        #expect(form.color == red)
        form.holdsTasks = true
        #expect(await form.save())
        let made = try #require(
            try await f.store.calendars(loginId: f.login).first { $0.displayName == "Garden" })
        #expect(made.supportsTasks && made.supportsEvents && made.color == "#FF0000" && made.position == 5)
        #expect(try await f.rows().map(\.kind) == ["calendarCollectionCreate"])

        let plain = CalendarFormModel(login: f.sessionId, center: f.center)
        plain.name = "Plain"
        #expect(await plain.save())
        #expect(
            try await f.store.calendars(loginId: f.login).first { $0.displayName == "Plain" }?.supportsTasks == false)
    }

    @Test("only what was changed is written")
    func edit() async throws {
        let f = try await CalendarManagementFixture()
        let form = try await f.form(f.own)
        #expect(!form.canSave)
        form.name = "Dragonfly Inn "
        #expect(!form.canSave)
        form.name = "The Inn"
        #expect(form.change == CalendarChange(name: "The Inn"))
        #expect(form.color == (try f.info(f.own).color))
        form.isTransparent = true
        form.isMuted = true
        form.reminder = .seconds(-900)
        #expect(
            form.change
                == CalendarChange(
                    name: "The Inn", isTransparent: true, isMuted: true, defaultAlarmPartDay: .seconds(-900)))
        #expect(await form.save())
        let row = try await f.record(f.own)
        #expect(row.displayName == "The Inn" && row.isTransparent && row.isMuted && row.defaultAlarmPartDay == -900)
        #expect(await waitUntil { f.center.find(f.own)?.calendar.name == "The Inn" })

        let again = try await f.form(f.own)
        again.reminder = CalendarChange.Reminder.none
        #expect(again.change == CalendarChange(defaultAlarmPartDay: CalendarChange.Reminder.none))
    }

    @Test("a reminder no list has stays a choice")
    func reminderChoices() {
        let usual = CalendarFormModel.choices(isAllDay: false, including: .seconds(-900))
        #expect(usual.count == 12 && usual.first == CalendarChange.Reminder.none)
        #expect(CalendarFormModel.choices(isAllDay: false, including: .seconds(-7)).last == .seconds(-7))
        #expect(CalendarFormModel.choices(isAllDay: true, including: .none).count == 6)
    }

    // MARK: - Deleting

    @Test("a calendar goes at once, waits in the queue, and comes back with Undo")
    func deleteAndUndo() async throws {
        let f = try await CalendarManagementFixture()
        try await f.mirror.add("a", ["SUMMARY:Tasting", "DTSTART:20270114T090000Z"], to: f.own)
        await f.center.askToRemove(try f.info(f.own), in: f.shell.view)
        #expect(f.center.question?.removal.count == 1)
        #expect(f.center.question?.place == ObjectIdentifier(f.shell.view))
        await f.center.remove(try #require(f.center.question?.removal))
        #expect(await waitUntil { f.center.find(f.own) == nil })
        let row = try #require(try await f.rows().first)
        #expect(row.nextAttemptAt.map { $0 - row.createdAt } == 12)
        let line = try #require(f.center.removed.first)
        #expect(line.text == "“Dragonfly Inn” was deleted")

        await f.center.undo(line)
        #expect(f.center.removed.isEmpty)
        #expect(await waitUntil { f.center.find(f.own) != nil })
        #expect(try await f.rows().isEmpty)
        #expect(try await f.store.calendarObjectCount(calendarId: f.own) == 1)

        // Another try is too late, and says so.
        await f.center.undo(line)
        #expect(f.center.failure != nil)
    }

    @Test("Undo goes away by itself, and the deletion stays queued")
    func undoExpires() async throws {
        let f = try await CalendarManagementFixture()
        f.center.undoLife = .milliseconds(1)
        await f.center.askToRemove(try f.info(f.kitchen), in: f.shell.view)
        await f.center.remove(try #require(f.center.question?.removal))
        #expect(await waitUntil { f.center.removed.isEmpty })
        #expect(try await f.rows().map(\.kind) == ["calendarCollectionDelete"])
    }

    @Test("the question says what is lost and for whom")
    func words() async throws {
        let f = try await CalendarManagementFixture()
        func removal(
            _ id: Int64, count: Int = 0, sharedWith: [String] = [], trash: CalendarTrash? = nil
        ) throws -> CalendarRemoval {
            CalendarRemoval(
                calendar: try f.info(id), sessionId: "", count: count, sharedWith: sharedWith, trash: trash)
        }
        let bin = URL(filePath: "/bin/")
        let own = try removal(
            f.own, count: 12, sharedWith: ["Luke", "Michel", "Sookie", "Kirk", "Taylor"],
            trash: CalendarTrash(retentionDays: 30, bin: bin, items: []))
        #expect(own.message.contains("12 events and tasks"))
        #expect(own.message.contains("Luke") && own.message.contains("2 others") && !own.message.contains("Taylor"))
        #expect(own.message.hasSuffix("You can restore it from the trash bin for 30 days."))
        #expect(!own.message.contains("public link"))
        #expect(
            try removal(f.own, trash: CalendarTrash(retentionDays: 0, bin: bin, items: [])).message
                .contains("cannot be restored"))
        #expect(try removal(f.own).message.contains("If your server has a trash bin"))
        try await f.store.setCalendarSharing(sharesJSON: "[]", publishURL: "https://x.invalid/p", calendarId: f.own)
        #expect(await waitUntil { f.center.find(f.own)?.calendar.publishURL != nil })
        #expect(try removal(f.own).message.contains("public link stops working for everybody"))

        let leave = try removal(f.kitchen)
        #expect(leave.title == "Leave “Kitchen”?" && leave.button == "Leave")
        #expect(leave.message.contains("Nothing changes for Sookie St. James"))
        #expect(!leave.message.contains("trash bin"))
        #expect(try removal(f.feed).message.contains("original calendar does not change"))
    }

    // MARK: - Links, files, holidays

    @Test("the addresses are the web client's, and the page needs the Calendar app")
    func links() async throws {
        let f = try await CalendarManagementFixture()
        let server = f.catalogLogin.server
        #expect(CalendarLinks(try f.info(f.own), server: server, hasPages: true).publicLink == nil)
        try await f.store.setCalendarSharing(
            sharesJSON: "[]", publishURL: "https://cloud0.example.invalid/remote.php/dav/public-calendars/toKen",
            calendarId: f.own)
        #expect(await waitUntil { f.center.find(f.own)?.calendar.publishURL != nil })
        let links = CalendarLinks(try f.info(f.own), server: server, hasPages: true)
        let base = "https://cloud0.example.invalid/index.php/apps/calendar/"
        #expect(links.page?.absoluteString == base + "p/toKen")
        #expect(links.embedCode == #"<iframe width="400" height="215" src="\#(base)embed/toKen"></iframe>"#)
        #expect(links.subscription?.absoluteString.hasSuffix("/public-calendars/toKen?export") == true)
        #expect(links.internalLink?.absoluteString == (try f.info(f.own).url))
        #expect(links.publicLink == links.page)

        let plain = CalendarLinks(try f.info(f.own), server: server, hasPages: false)
        #expect(plain.page == nil && plain.embedCode == nil && plain.publicLink == plain.subscription)
        let message = try #require(plain.message(calendar: "Bed & Breakfast"))
        let parts = try #require(URLComponents(url: message, resolvingAgainstBaseURL: false))
        #expect(parts.queryItems?.first?.value == "Calendar “Bed & Breakfast”")
        #expect(parts.queryItems?.last?.value == plain.subscription?.absoluteString)
    }

    @Test("an export can be imported again: every event once, every time zone once")
    func export() async throws {
        let f = try await CalendarManagementFixture()
        let zone = ["BEGIN:VTIMEZONE", "TZID:Europe/Berlin", "END:VTIMEZONE"]
        func object(_ uid: String) -> String {
            (["BEGIN:VCALENDAR", "VERSION:2.0"] + zone + [
                "BEGIN:VEVENT", "UID:\(uid)", "DTSTART;TZID=Europe/Berlin:20270114T090000", "X-KEEP:1", "END:VEVENT",
                "END:VCALENDAR", "",
            ]).joined(separator: "\r\n")
        }
        let id = f.own
        try await f.mirror.add("c", ["SUMMARY:Third", "DTSTART:20270114T090000Z"], to: id)
        let record = try #require(try await f.store.calendarObjects(calendarId: id).first)
        var objects = [record, record, record]
        objects[0].ics = object("a")
        objects[1].ics = object("b")
        objects.append(record)
        objects[3].ics = "nothing"
        let export = CalendarExport(objects, name: "Inn, Dragonfly", color: "#0082C9")
        #expect(export.unreadable == 1)
        let text = String(decoding: export.data, as: UTF8.self)
        #expect(text.components(separatedBy: "BEGIN:VTIMEZONE").count == 2)
        #expect(text.contains("X-WR-CALNAME:Inn\\, Dragonfly") && text.contains("X-KEEP:1"))
        let file = try CalendarFile(export.data, timeZone: .gmt)
        #expect(file.items.map(\.uid) == ["a", "b", "c"])

        #expect(CalendarExport.fileName("A/B: C") == "A-B- C.ics" && CalendarExport.fileName("..") == "Calendar.ics")
        let url = FileManager.default.temporaryDirectory.appending(path: "ws55-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: url) }
        await f.center.export(try f.info(id), color: nil, to: url)
        #expect(f.center.failure == nil)
        #expect(try CalendarFile(Data(contentsOf: url), timeZone: .gmt).items.count == 1)
        await f.center.export(try f.info(id), color: nil, to: URL(filePath: "/nowhere/at/all.ics"))
        #expect(f.center.failure != nil)
    }

    @Test("a file chosen from a calendar's menu goes into that calendar")
    func importTarget() async throws {
        let f = try await CalendarManagementFixture()
        let url = FileManager.default.temporaryDirectory.appending(path: "ws55-\(UUID().uuidString).ics")
        defer { try? FileManager.default.removeItem(at: url) }
        let text =
            "BEGIN:VCALENDAR\r\nBEGIN:VEVENT\r\nUID:x\r\nDTSTART:20270114T090000Z\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
        try Data(text.utf8).write(to: url)
        for (chosen, target) in [(f.second, f.second), (f.feed, f.own)] {
            let model = CalendarImportModel(
                .init(url: url, isTemporary: false, calendarId: chosen), shell: f.shell, store: f.store)
            await model.load()
            #expect(model.target?.id == target)
        }
    }

    @Test("the web client's holiday calendars, and subscribing to one")
    func holidays() async throws {
        let all = HolidayCalendar.bundled()
        #expect(all.count == 86)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.allSatisfy { $0.source?.host() == "www.thunderbird.net" && $0.source?.scheme == "https" })
        let f = try await CalendarManagementFixture()
        let model = HolidayCalendarsModel(login: f.sessionId, shell: f.shell, all: all)
        model.filter = " viet"
        #expect(model.shown.map(\.country) == ["Vietnam"])
        let vietnam = try #require(model.shown.first)
        let watching = Task { await model.observe() }
        defer { watching.cancel() }
        #expect(!model.isSubscribed(vietnam))
        await model.subscribe(to: vietnam)
        #expect(await waitUntil { model.isSubscribed(vietnam) })
        await model.subscribe(to: vietnam)
        let rows = try await f.store.calendars(loginId: f.login).filter {
            $0.sourceURL == vietnam.source?.absoluteString
        }
        #expect(rows.map(\.displayName) == ["Holidays in Vietnam"])
    }

    @Test(arguments: [
        ("https://a.example/x.ics", true), (" webcal://a.example/x ", true), ("webcals://a.example", true),
        ("HTTP://a.example/", true), ("a.example/x.ics", false), ("ftp://a.example", false), ("https://", false),
        ("file:///etc/passwd", false), ("", false),
    ])
    func addresses(_ text: String, _ isValid: Bool) {
        #expect((CalendarSubscriptionSheet.address(text) != nil) == isValid)
    }
}

extension CalendarManagementFixture {
    /// A listing as the last launch left it.
    func keepTrash(_ trash: CalendarTrash) async throws {
        let data = String(decoding: try JSONEncoder().encode(trash), as: UTF8.self)
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: login, kind: CalendarManagementRow.trash, key: CalendarManagementRow.onlyKey,
                payloadJSON: #"{"status":"ready","data":\#(data)}"#, fetchedAt: 1))
    }
}
