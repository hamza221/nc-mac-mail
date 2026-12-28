// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The lists, the sheet and what is sent from it, without a window.
@Suite("Booking center")
@MainActor
struct BookingCenterTests {
    // MARK: - What a server has

    @Test("nothing is offered without the Calendar app, and no proposals before Nextcloud 32")
    func features() async throws {
        let without = try await BookingFixture(apps: ["mail"])
        #expect(without.center.accounts(with: .appointments).isEmpty && !without.center.offersAnything)
        #expect(without.center.accounts(with: .proposals).isEmpty)
        #expect(!without.center.canPropose(loginId: without.login))
        without.center.opened()
        #expect(without.refreshed.isEmpty)

        let old = try await BookingFixture(version: "31.0.0")
        #expect(old.center.accounts(with: .appointments).count == 1)
        #expect(old.center.accounts(with: .proposals).isEmpty)

        let new = try await BookingFixture(logins: ["lorelai", "rory"])
        #expect(new.center.accounts(with: .proposals).map(\.title) == ["lorelai", "rory"])
    }

    @Test("without an address there is a list and nothing to make")
    func noAddress() async throws {
        let fixture = try await BookingFixture(hasAddress: false)
        #expect(try fixture.account().hasEmail == false)
        #expect(!fixture.center.offersAnything && !fixture.center.canPropose(loginId: fixture.login))
        #expect(
            try fixture.account().settingsPage?.absoluteString
                == "https://cloud0.example.invalid/index.php/settings/user")
    }

    @Test("a list asked for before the engine runs is asked for again when it does")
    func lateEngine() async throws {
        let fixture = try await BookingFixture()
        fixture.isRunning = false
        fixture.center.opened()
        try await Task.sleep(for: .milliseconds(50))
        #expect(fixture.refreshed.isEmpty)
        fixture.isRunning = true
        fixture.center.loginStarted(fixture.mirror.logins[0].sessionId)
        #expect(await waitUntil { Set(fixture.refreshed) == [.appointments, .proposals] })
    }

    // MARK: - For mail

    @Test("a mail gets the booking links by name, and a proposal with its people")
    func forMail() async throws {
        let fixture = try await BookingFixture()
        let recorded = try BookingFixture.recordedConfig()
        var other = recorded.settings
        other.name = "Cellar tour"
        try await fixture.set([recorded, AppointmentConfig(id: 9, token: "a b", totalLength: 0, settings: other)])
        let links = fixture.center.links(loginId: fixture.login)
        #expect(links.map(\.name) == ["Cellar tour", "WS46 appointment"])
        #expect(links.map(\.minutes) == [30, 30])
        #expect(
            links.first?.url.absoluteString
                == "https://cloud0.example.invalid/index.php/apps/calendar/appointment/a%20b")
        #expect(fixture.center.links(loginId: 99).isEmpty)

        #expect(fixture.center.canPropose(loginId: fixture.login))
        fixture.center.propose(
            to: [.init(email: "sookie@example.invalid", name: "Sookie"), .init(email: "Sookie@example.invalid")],
            title: "Menu", loginId: fixture.login)
        await fixture.center.settle()
        guard case .proposal(let form)? = fixture.center.session?.content else { throw BookingFixture.Missing() }
        #expect(form.draft.title == "Menu" && form.draft.participants.map(\.name) == ["Sookie"])
        #expect(fixture.center.session(in: fixture.shell.view) != nil)
        // It is in the way of nothing that was not changed, and this was.
        #expect(!fixture.center.requestClose())
    }

    // MARK: - Appointments

    @Test("a new schedule is sent, and its page can be shared")
    func create() async throws {
        let fixture = try await BookingFixture()
        try await fixture.set([try BookingFixture.recordedConfig()])
        let form = try await fixture.appointment()
        #expect(form.draft.calendarURI == "Dragonfly Inn")
        #expect(form.bookable.map(\.uri) == ["Dragonfly Inn", "Personal"])
        #expect(form.otherCalendars.map(\.uri) == ["Personal", "Kitchen"])
        #expect(!form.canSave && !form.hasChanges)
        form.draft.name = "Tasting"
        await form.save()
        guard case .createAppointment(let settings)? = fixture.commands.last else { throw BookingFixture.Missing() }
        #expect(settings.name == "Tasting" && settings.targetCalendarUri == "Dragonfly Inn")
        #expect(form.isSaved && form.saved?.token == "token3" && !form.hasChanges)
        #expect(fixture.center.requestClose() && fixture.center.session == nil)
    }

    @Test("a new schedule has the working hours of the personal settings, unless its hours were changed")
    func workingHours() async throws {
        let fixture = try await BookingFixture()
        func berlin(
            _ day: AppointmentAvailability.Weekday, _ from: String, _ to: String
        ) throws
            -> AppointmentAvailability
        {
            func seconds(_ clock: String) throws -> Int {
                Int(try fixture.date("2027-01-11 \(clock)").timeIntervalSince1970)
            }
            return AppointmentAvailability(
                timezoneId: "Europe/Berlin", slots: [day: [.init(start: try seconds(from), end: try seconds(to))]])
        }
        func clock(_ form: AppointmentFormModel, _ day: WeeklyHours.Weekday) -> [ClosedRange<Int>] {
            form.draft.hours.stretches(day).map { $0.start...$0.end }
        }
        // Not known yet: the web client's hours, until the answer is there.
        let first = try await fixture.appointment()
        #expect(clock(first, .monday) == [540...1_020])
        let following = Task { await first.followWorkingHours() }
        defer { following.cancel() }
        try await fixture.answer(.workingHours, SchedulingKey.all, try berlin(.tuesday, "08:30", "12:00"))
        #expect(await waitUntil { clock(first, .tuesday) == [510...720] })
        #expect(clock(first, .monday).isEmpty && !first.hasChanges)

        first.draft.hours.add(to: .friday)
        try await fixture.answer(.workingHours, SchedulingKey.all, try berlin(.monday, "10:00", "11:00"))
        try await Task.sleep(for: .milliseconds(200))
        #expect(clock(first, .tuesday) == [510...720] && clock(first, .friday) == [540...1_020])
        first.draft = AppointmentDraft(calendar: nil, zone: fixture.shell.clock.timeZone)
        fixture.center.discard()

        // Known: they are there at once. A copy keeps its own.
        #expect(clock(try await fixture.appointment(), .monday) == [600...660])
        let copy = try await fixture.appointment(.copy(try BookingFixture.recordedConfig()))
        await copy.followWorkingHours()
        #expect(copy.draft.hours.days.count != 1 || clock(copy, .monday) != [600...660])
    }

    @Test("a schedule is changed, copied and deleted")
    func change() async throws {
        let fixture = try await BookingFixture()
        let config = try BookingFixture.recordedConfig()
        try await fixture.set([config])
        let form = try await fixture.appointment(.existing(config))
        // Its calendar is not here any more, as on the web the first one takes its place.
        #expect(form.draft.calendarURI == "Dragonfly Inn" && form.hasChanges)
        form.draft.minutes = "60"
        await form.save()
        guard case .updateAppointment(id: config.id, let settings)? = fixture.commands.last else {
            throw BookingFixture.Missing()
        }
        #expect(settings.length == 3_600 && settings.name == config.settings.name)
        #expect(form.saved?.token == config.token)

        let saved = try #require(form.saved)
        let copy = try await fixture.appointment(.copy(saved))
        #expect(copy.isNew && copy.draft.name == "WS46 appointment (copy)" && copy.canSave)
        await copy.save()
        #expect(fixture.center.appointments[fixture.login]?.items?.count == 2 || copy.isSaved)

        let doomed = try await fixture.appointment(.existing(saved))
        doomed.question = .delete
        await doomed.delete()
        #expect(fixture.commands.last == .deleteAppointment(id: config.id))
        #expect(fixture.center.session == nil)
    }

    @Test("Talk is offered only where it is, and is not asked for where it went away")
    func talk() async throws {
        let config = try BookingFixture.recordedConfig()
        var settings = config.settings
        settings.createTalkRoom = true
        let stored = AppointmentConfig(id: 1, token: "t", totalLength: 0, settings: settings)
        let without = try await BookingFixture()
        let form = try await without.appointment(.existing(stored))
        #expect(!form.hasConversations && !form.draft.makesConversation)
        let with = try await BookingFixture(capabilities: #"{"spreed":{}}"#)
        let other = try await with.appointment(.existing(stored))
        #expect(other.hasConversations && other.draft.makesConversation)
    }

    @Test("a limit, a refusal and no connection leave the form open with what was typed")
    func failures() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.appointment()
        form.draft.name = "Tasting"
        fixture.refusal = .rateLimited(retryAfter: .seconds(1_200))
        await form.save()
        #expect(form.failure?.contains("11:00") == true)
        #expect(form.canSave && form.hasChanges && !form.isSaved && form.draft.name == "Tasting")
        fixture.refusal = .server(status: 422, message: "Length must be greater than zero")
        await form.save()
        #expect(form.failure?.contains("Length must") == true)
        fixture.isOffline = true
        #expect(!form.canSave)
        await form.save()
        #expect(fixture.commands.count == 2)
        fixture.isOffline = false
        fixture.refusal = nil
        await form.save()
        #expect(form.isSaved && form.failure == nil)
    }

    // MARK: - The sheet

    @Test("opening something else asks about changes first, and then opens it")
    func replacing() async throws {
        let fixture = try await BookingFixture()
        let first = try await fixture.appointment()
        first.draft.name = "Tasting"
        fixture.center.newProposal(in: try fixture.account(.proposals), view: fixture.shell.view)
        await fixture.center.settle()
        #expect(fixture.center.session?.id == first.id && first.question == .discard)
        fixture.center.discard()
        await fixture.center.settle()
        guard case .proposal? = fixture.center.session?.content else { throw BookingFixture.Missing() }
        #expect(fixture.center.requestClose())
    }

    @Test("quitting asks once, and then quits")
    func quitting() async throws {
        let fixture = try await BookingFixture()
        var hasQuit = false
        #expect(fixture.center.mayQuit { hasQuit = true })
        let form = try await fixture.appointment()
        form.draft.name = "Tasting"
        #expect(!fixture.center.mayQuit { hasQuit = true })
        #expect(form.question == .discard && !hasQuit)
        fixture.center.discard()
        #expect(hasQuit)
    }

    @Test("a closed calendar window hands its changes to the main one")
    func windows() async throws {
        let fixture = try await BookingFixture()
        let window = CalendarViewState(clock: fixture.shell.clock)
        fixture.center.open(.new, in: try fixture.account(), view: window)
        await fixture.center.settle()
        #expect(fixture.center.session(in: window) != nil && fixture.center.session(in: fixture.shell.view) == nil)
        fixture.center.windowClosed(window)
        #expect(fixture.center.session == nil)

        fixture.center.open(.new, in: try fixture.account(), view: window)
        await fixture.center.settle()
        guard case .appointment(let form)? = fixture.center.session?.content else { throw BookingFixture.Missing() }
        form.draft.name = "Tasting"
        fixture.center.windowClosed(window)
        #expect(fixture.center.session(in: fixture.shell.view)?.id == form.id)
    }

    @Test("the sidebar deletes both kinds, and says why when it could not")
    func deleting() async throws {
        let fixture = try await BookingFixture()
        let (config, proposal) = (try BookingFixture.recordedConfig(), try BookingFixture.recordedProposal())
        try await fixture.set([config])
        try await fixture.set([proposal])
        fixture.refusal = .rateLimited(retryAfter: .seconds(60))
        await fixture.center.delete(.proposal(proposal, try fixture.account()))
        #expect(fixture.center.failure?.contains("10:41") == true)
        fixture.refusal = nil
        await fixture.center.delete(.proposal(proposal, try fixture.account()))
        await fixture.center.delete(.appointment(config, try fixture.account()))
        #expect(fixture.center.failure == nil)
        #expect(fixture.commands.suffix(2) == [.deleteProposal(id: 3), .deleteAppointment(id: config.id)])
    }
}
