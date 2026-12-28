// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import Testing

@testable import NextcloudMail

@Suite("Links to events")
struct EventLinkParsingTests {
    private static func link(_ text: String) throws -> SystemLink? {
        SystemLink(url: try #require(URL(string: text), "\(text)"))
    }

    private static let path = "/remote.php/dav/calendars/admin/personal/A%20b.ics"
    private static let object = Data(path.utf8).base64EncodedString()

    @Test func ourOwn() throws {
        #expect(try Self.link("ncmail://event/12") == .event(id: 12, recurrenceID: nil))
        for link in [
            SystemLink.event(id: 12, recurrenceID: nil), .event(id: 12, recurrenceID: "20270113"),
            .event(id: 12, recurrenceID: "20270113T100000"), .event(id: 12, recurrenceID: "20270113T090000Z"),
            .sharedEvent(inboxItemId: "A-1"),
        ] {
            #expect(link.url.flatMap(SystemLink.init(url:)) == link)
        }
        for text in [
            "ncmail://event/", "ncmail://event/x", "ncmail://event/1/", "ncmail://event/1/2/3", "ncmail://event/1/next",
            "ncmail://event/1/20270113T0900", "ncmail://shared-event/%2E%2E", "ncmail://shared-event/a%2Fb",
        ] {
            let link = try Self.link(text)
            #expect(link == nil || text == "ncmail://event/1/" && link == .event(id: 1, recurrenceID: nil), "\(text)")
        }
    }

    @Test(arguments: [
        ("https://cloud.example.org/apps/calendar/edit/{}", nil, ""),
        ("https://cloud.example.org/index.php/apps/calendar/edit/{}/next", nil, ""),
        ("https://cloud.example.org/nc/index.php/apps/calendar/edit/{}/1799917200", 1_799_917_200, "/nc"),
        ("https://cloud.example.org/apps/calendar/dayGridMonth/now/edit/popover/{}/1799917200", 1_799_917_200, ""),
        ("https://cloud.example.org/apps/calendar/timeGridWeek/2027-01-14/edit/full/{}/next?a=b#c", nil, ""),
    ])
    func theWebs(_ pattern: String, _ recurrence: Double?, _ root: String) throws {
        for spelling in [Self.object, Self.object.replacingOccurrences(of: "=", with: "")] {
            let text = pattern.replacingOccurrences(of: "{}", with: spelling)
            guard case .webEvent(let link) = try Self.link(text) else {
                Issue.record("not an event: \(text)")
                continue
            }
            #expect(link.target == .path(Self.path))
            #expect(link.recurrence == recurrence.map(Date.init(timeIntervalSince1970:)))
            #expect(link.webRoot == root)
            #expect(link.isOn(server: "https://cloud.example.org\(root)/"))
            #expect(!link.isOn(server: "http://cloud.example.org\(root)"))
            #expect(!link.isOn(server: "https://cloud.example.org:444\(root)"))
            #expect(!link.isOn(server: "https://cloud.example.org\(root)/other"))
            #expect(!link.isOn(server: "https://example.org\(root)"))
        }
    }

    @Test func thePermanentOne() throws {
        guard case .webEvent(let link) = try Self.link("http://localhost:8080/apps/calendar/object/a%2Fb%40c") else {
            Issue.record("not an event")
            return
        }
        #expect(link.target == .uid("a/b@c"))
        #expect(link.isOn(server: "http://localhost:8080"))
    }

    @Test func hostileAndOther() throws {
        func base64(_ text: String) -> String { Data(text.utf8).base64EncodedString() }
        for text in [
            "https://cloud.example.org/apps/calendar", "https://cloud.example.org/apps/calendar/edit/",
            "https://cloud.example.org/apps/calendar/edit/%%%".replacingOccurrences(of: "%%%", with: "!!!"),
            "https://cloud.example.org/apps/calendar/edit/\(base64("/etc/passwd"))",
            "https://cloud.example.org/apps/calendar/edit/\(base64("/remote.php/dav/calendars/a/../b.ics"))",
            "https://cloud.example.org/apps/calendar/edit/\(base64("/remote.php/dav/calendars/a/b/c\u{0}.ics"))",
            "https://cloud.example.org/apps/calendar/edit/\(Self.object)/99999999999999999999",
            "https://cloud.example.org/apps/calendar/edit/\(Self.object)/soon",
            "https://user:secret@cloud.example.org/apps/calendar/edit/\(Self.object)",
            "https://cloud.example.org/apps/calendar/edit/\(String(repeating: "A", count: 5_000))",
            "https://cloud.example.org/apps/calendar/p/abc", "https://cloud.example.org/apps/mail/edit/\(Self.object)",
            "webcal:", "webcal:///a.ics", "file:///tmp/a.txt", "file:///tmp/ics",
        ] {
            #expect(try Self.link(text) == nil, "\(text)")
        }
        #expect(try Self.link("WEBCAL://a.example/b.ics") != nil)
        #expect(try Self.link("webcals://a.example/b") != nil)
        #expect(try Self.link("file:///tmp/A%20b.ICS") == .calendarFile(URL(fileURLWithPath: "/tmp/A b.ICS")))
    }
}

@Suite("Opening events")
@MainActor
struct EventRoutingTests {
    @MainActor
    private final class Editor: EventEditing {
        var requests: [EventEditorRequest] = []
        func open(_ request: EventEditorRequest, at place: EventEditorPlace?) { requests.append(request) }
    }

    @MainActor
    private final class Harness {
        let mirror: CalendarMirrorFixture
        let shell: CalendarShell
        let router: SystemRouter
        let navigation: NavigationState
        let list: MessageListStore
        let inn: Int64
        let composer = SystemRouterTests.Box<[ComposeRequest]>([])
        var composed: [ComposeRequest] { composer.value }
        var intakes: [CalendarIntake] = []
        var browsed: [URL] = []
        var windows: [CalendarWindowRequest] = []

        init() async throws {
            mirror = try await CalendarMirrorFixture()
            inn = try await mirror.calendar("Inn")
            shell = CalendarShell(store: mirror.store, clock: mirror.clock)
            shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
            navigation = NavigationState(store: mirror.store)
            list = MessageListStore(store: mirror.store)
            let composer = composer
            router = SystemRouter(
                store: mirror.store, navigation: navigation, openComposer: { composer.value.append($0) },
                openMessageWindow: { _ in },
                settle: .milliseconds(10))
            router.messageList = list
            router.calendar = shell
            router.activate = {}
            let now = try GridFixture().date("2027-01-14 10:40")
            router.now = { now }
            router.openIntake = { [weak self] in self?.intakes.append($0) }
            router.openURL = { [weak self] in self?.browsed.append($0) }
            router.openCalendarWindow = { [weak self] in self?.windows.append($0) }
            let catalog = shell.catalog
            #expect(await waitUntil { catalog.isLoaded })
        }

        func standUp() async throws -> Int64 {
            try await mirror.add(
                "stand-up", ["SUMMARY:Stand-up", "DTSTART;TZID=Europe/Berlin:20270104T093000", "RRULE:FREQ=DAILY"],
                to: inn)
        }
    }

    @Test func theNextTimeIsSelectedOnItsDay() async throws {
        let h = try await Harness()
        let id = try await h.standUp()
        // Today's is over.
        let outcome = await h.router.handle(.event(id: id, recurrenceID: nil))
        #expect(outcome == .event(objectId: id, recurrenceID: "20270115T083000Z"))
        #expect(h.navigation.isShowingCalendar)
        #expect(h.shell.view.anchor == .day(CivilDay(year: 2027, month: 1, day: 15)))
        #expect(h.shell.view.selection == .item("\(id)/VEVENTstand-up/20270115T083000Z"))
    }

    @Test func withAnEditorItOpensThere() async throws {
        let h = try await Harness()
        let editor = Editor()
        h.shell.editor = editor
        let id = try await h.standUp()
        await h.router.handle(.event(id: id, recurrenceID: "20270110T083000Z"))
        #expect(
            editor.requests == [
                .existing(objectId: id, recurrenceID: .init(rawValue: "20270110T083000Z"))
            ])
        #expect(h.shell.view.anchor == .day(CivilDay(year: 2027, month: 1, day: 10)))
        #expect(h.shell.view.selection == nil)
    }

    @Test func withoutAMainWindowACalendarWindowOpens() async throws {
        let h = try await Harness()
        h.router.messageList = nil
        let id = try await h.standUp()
        await h.router.handle(.event(id: id, recurrenceID: "20270110T083000Z"))
        #expect(h.windows.map(\.day) == [CivilDay(year: 2027, month: 1, day: 10)])
        #expect(!h.navigation.isShowingCalendar)
    }

    @Test func aMovedAndADeletedDate() async throws {
        let h = try await Harness()
        let id = try await h.mirror.add(
            "tasting", ["DTSTART:20270104T100000Z", "RRULE:FREQ=WEEKLY", "EXDATE:20270125T100000Z"], to: h.inn,
            others: [["RECURRENCE-ID:20270118T100000Z", "DTSTART:20270301T100000Z"]])
        await h.router.handle(.event(id: id, recurrenceID: "20270118T100000Z"))
        #expect(h.shell.view.anchor == .day(CivilDay(year: 2027, month: 3, day: 1)))
        #expect(
            await h.router.handle(.event(id: id, recurrenceID: "20270125T100000Z"))
                == .event(objectId: id, recurrenceID: "20270201T100000Z"))
    }

    @Test func overAndAllDay() async throws {
        let h = try await Harness()
        let old = try await h.mirror.add("old", ["DTSTART:20200104T100000Z"], to: h.inn)
        #expect(
            await h.router.handle(.event(id: old, recurrenceID: nil))
                == .event(objectId: old, recurrenceID: "20200104T100000Z"))
        let day = try await h.mirror.add("day", ["DTSTART;VALUE=DATE:20270120"], to: h.inn)
        #expect(
            await h.router.handle(.event(id: day, recurrenceID: nil))
                == .event(objectId: day, recurrenceID: "20270120"))
        #expect(h.shell.view.anchor == .day(CivilDay(year: 2027, month: 1, day: 20)))
    }

    @Test func aSignedOutLoginsEventIsGone() async throws {
        let h = try await Harness()
        let id = try await h.standUp()
        h.shell.catalog.watch([])
        #expect(await h.router.handle(.event(id: id, recurrenceID: nil)) == .notFound)
        #expect(await h.router.handle(.event(id: 999, recurrenceID: nil)) == .notFound)
        #expect(!h.navigation.isShowingCalendar)
    }

    // MARK: The web's links

    private func webLink(_ path: String, _ rest: String = "", host: String = "cloud0.example.invalid") throws -> URL {
        try #require(
            URL(string: "https://\(host)/apps/calendar/edit/\(Data(path.utf8).base64EncodedString())\(rest)"))
    }

    @Test func aWebLinkOpensHere() async throws {
        let h = try await Harness()
        let id = try await h.standUp()
        let seconds = Int64(try GridFixture().date("2027-01-10 09:30").timeIntervalSince1970)
        let url = try webLink("/remote.php/dav/calendars/lorelai/Inn/stand-up.ics", "/\(seconds)")
        let link = try #require(h.router.takes(url))
        #expect(await h.router.handle(link) == .event(objectId: id, recurrenceID: "20270110T083000Z"))
        let permanent = try #require(URL(string: "https://cloud0.example.invalid/apps/calendar/object/stand-up"))
        #expect(
            await h.router.handle(try #require(h.router.takes(permanent)))
                == .event(objectId: id, recurrenceID: "20270115T083000Z"))
    }

    @Test func aColleaguesLinkToACalendarTheyShared() async throws {
        let h = try await Harness()
        let shared = try await h.mirror.calendar("kitchen_shared_by_sookie") {
            $0.sharedBy = "/principals/users/sookie/"
        }
        let id = try await h.mirror.add("menu", ["DTSTART:20270120T100000Z"], to: shared)
        let link = try #require(h.router.takes(try webLink("/remote.php/dav/calendars/sookie/kitchen/menu.ics")))
        #expect(await h.router.handle(link) == .event(objectId: id, recurrenceID: "20270120T100000Z"))
    }

    @Test func otherLinksStayWithTheBrowser() async throws {
        let h = try await Harness()
        #expect(h.router.takes(try webLink("/remote.php/dav/calendars/a/b/c.ics", host: "other.example")) == nil)
        #expect(h.router.takes(try #require(URL(string: "https://example.org"))) == nil)
        #expect(h.router.takes(try #require(URL(string: "mailto:a@b.c"))) == nil)
        // Ours, but not on this Mac.
        let url = try webLink("/remote.php/dav/calendars/lorelai/Inn/missing.ics")
        #expect(await h.router.handle(try #require(h.router.takes(url))) == .browser(url))
        #expect(h.browsed == [url])
    }

    // MARK: Things that become events

    @Test func filesAndSubscriptionsAreReviewed() async throws {
        let h = try await Harness()
        let file = URL(fileURLWithPath: "/tmp/a.ics")
        let feed = try #require(URL(string: "webcal://a.example/b"))
        await h.router.handle(.calendarFile(file))
        await h.router.handle(try #require(h.router.takes(feed)))
        #expect(h.intakes == [.file(file, isTemporary: false), .subscription(feed)])
    }

    @Test func runningLateComesFromTheInvitedAccount() async throws {
        let h = try await Harness()
        let mailto = try #require(URL(string: "mailto:a@b.c"))
        await h.router.handle(.composeFrom(accountId: 4, mailto: mailto))
        #expect(h.composed == [.new(accountId: 4, mailto: mailto)])
    }

    @Test func textBecomesASeedAndNeedsAnEditor() async throws {
        let h = try await Harness()
        let text = EventText(text: "Menu tasting\nWith Sookie on 20 January 2027 at 10:00")
        #expect(await h.router.handle(.newEvent(text)) == .notFound)
        let editor = Editor()
        h.shell.editor = editor
        await h.router.handle(.newEvent(text))
        guard case .new(let seed) = try #require(editor.requests.first) else {
            Issue.record("not a new event")
            return
        }
        #expect(seed.title == "Menu tasting")
        #expect(seed.notes == text.text)
    }

    @Test func aShareForAnEvent() async throws {
        let h = try await Harness()
        let folder = FileManager.default.temporaryDirectory.appending(path: "ws58-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        h.router.sharedInbox = folder
        func share(_ name: String, _ contents: String) throws -> String {
            let source = folder.appending(path: "source-\(name)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: source)
            defer { try? FileManager.default.removeItem(at: source) }
            return try SharedInboxDrop.write(
                files: [.init(source: source, name: name)], purpose: .event, inbox: folder)
        }
        let page = try SharedInboxDrop.write(
            subject: "Winter fair", urls: [try #require(URL(string: "https://example.org/fair"))], purpose: .event,
            inbox: folder)
        #expect(SharedInboxDrop.link(itemId: page, inbox: folder) == .sharedEvent(inboxItemId: page))
        let message = try SharedInboxDrop.write(text: "Hello", inbox: folder)
        #expect(SharedInboxDrop.link(itemId: message, inbox: folder) == .shared(inboxItemId: message))

        // Without an editor nothing is lost: it is a message after all.
        await h.router.handle(.sharedEvent(inboxItemId: page))
        #expect(h.composed == [.shared(inboxItemId: page)])

        // A calendar file needs no editor.
        await h.router.handle(.sharedEvent(inboxItemId: try share("a.ics", "BEGIN:VCALENDAR")))
        guard case .file(let file) = try #require(h.intakes.first) else {
            Issue.record("not a file")
            return
        }
        #expect(file.isTemporary)
        AttachmentStaging.discard(path: file.url.path)

        let editor = Editor()
        h.shell.editor = editor
        await h.router.handle(.sharedEvent(inboxItemId: page))
        await h.router.handle(.sharedEvent(inboxItemId: try share("Agenda.txt", "Bring the price list")))
        let seeds = editor.requests.compactMap { request -> EventSeed? in
            if case .new(let seed) = request { seed } else { nil }
        }
        #expect(seeds.map(\.title) == ["Winter fair", "Agenda"])
        #expect(seeds.map(\.notes) == ["https://example.org/fair", "Bring the price list"])
        #expect(await h.router.handle(.sharedEvent(inboxItemId: page)) == .notFound)
    }

    // MARK: Text

    @Test(arguments: [
        ("Lunch\n20 January 2027 at 13:30", "2027-01-20 13:30", false),
        ("Winter fair 20 January 2027", "2027-01-20", true),
        ("Lunch 20 January 2027 at 12:00", "2027-01-20 12:00", false),
    ])
    func aDateInTheText(_ text: String, _ start: String, _ isAllDay: Bool) throws {
        let grid = try GridFixture(zone: TimeZone.current.identifier)
        let seed = EventSeed(EventText(text: text), calendar: grid.calendar)
        #expect(try seed.start == grid.date(start))
        #expect(seed.isAllDay == isAllDay)
        if isAllDay { #expect(try seed.end == grid.date("2027-01-21")) }
    }

    @Test func oneLineIsOnlyATitleAndALongTextIsCut() throws {
        let calendar = try GridFixture().calendar
        let short = EventSeed(EventText(text: "  Buy flour \n"), calendar: calendar)
        #expect(short.title == "Buy flour" && short.notes.isEmpty && short.start == nil)
        let started = ContinuousClock.now
        let long = EventSeed(EventText(text: String(repeating: "12 ", count: 500_000)), calendar: calendar)
        #expect(long.title.count == 200 && long.notes.count <= 20_000)
        #expect(ContinuousClock.now - started < .seconds(5))
        #expect(EventSeed(EventText(), calendar: calendar) == EventSeed())
    }

    @Test func theService() throws {
        var posted: [SystemLink] = []
        let canCreate = SystemRouterTests.Box(true)
        let provider = SystemServicesProvider(post: { posted.append($0) }, canCreateEvents: { canCreate.value })
        let pasteboard = NSPasteboard(name: NSPasteboard.Name("ws58-\(UUID().uuidString)"))
        defer { pasteboard.releaseGlobally() }
        func run(_ objects: [any NSPasteboardWriting]) -> NSString? {
            pasteboard.clearContents()
            pasteboard.writeObjects(objects)
            var error: NSString?
            provider.newEventWithSelection(pasteboard, userData: nil, error: &error)
            return error
        }
        let file = URL(fileURLWithPath: "/tmp/a.ics") as NSURL
        #expect(run(["Lunch" as NSString]) == nil)
        #expect(run([file]) == nil)
        #expect(posted == [.newEvent(EventText(text: "Lunch")), .calendarFile(file as URL)])
        #expect(run([" \n" as NSString]) != nil)
        canCreate.value = false
        #expect(run(["Lunch" as NSString]) != nil)
        #expect(run([file]) == nil)
        #expect(posted.count == 3)
    }
}
