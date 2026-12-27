// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Meeting proposal form")
@MainActor
struct ProposalFormTests {
    private func filled(_ fixture: BookingFixture) async throws -> ProposalFormModel {
        let form = try await fixture.proposal()
        form.draft.title = "Menu"
        await form.add([.init(email: "sookie@example.invalid", name: "Sookie")])
        form.addTime(try fixture.date("2027-01-18 10:00"))
        return form
    }

    @Test("a new one starts as on the web and is sent once it is complete")
    func create() async throws {
        let fixture = try await BookingFixture()
        try await fixture.set([MeetingProposal]())
        let form = try await fixture.proposal()
        #expect(form.draft.duration == 30 && !form.draft.responseNotify && form.grid.mode == .week)
        #expect(!form.hasChanges && !form.canSave)
        form.draft.title = "Menu"
        #expect(form.problem == "Add at least one person.")
        await form.add([.init(email: "sookie@example.invalid", name: "Sookie")])
        #expect(form.problem == "Add at least one time.")
        form.addTime(try fixture.date("2027-01-18 10:00"))
        form.minutes = ""
        #expect(form.problem != nil)
        form.minutes = "45"
        #expect(form.problem == nil && form.canSave)
        await form.save()
        guard case .createProposal(let sent)? = fixture.commands.last else { throw BookingFixture.Missing() }
        #expect(sent.id == nil && sent.uuid == nil && sent.duration == 45)
        #expect(sent.participants.first?.realm == .external && sent.participants.first?.attendance == .required)
        // Then its answers are there, with who was told.
        #expect(form.page == .answers && form.proposal?.id == 1 && !form.hasChanges)
        #expect(form.notice == "Sookie got an email.")
    }

    @Test("HTML is refused here, not after sending")
    func html() async throws {
        let fixture = try await BookingFixture()
        let form = try await filled(fixture)
        for text in ["<b>Menu</b>", "a<b", "1 <", "</p"] {
            form.draft.title = text
            #expect(form.problem != nil, "\(text)")
        }
        form.draft.title = "1 < 2 > 0"
        #expect(form.problem == nil)
        form.draft.description = "see <https://example.invalid>"
        #expect(form.problem != nil)
    }

    @Test("times are sorted, once each, in the future, and a moved one keeps its id")
    func times() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal(try BookingFixture.recordedProposal())
        let (first, second) = (form.draft.dates[0].date, form.draft.dates[1].date)
        form.moveTime(first, to: try fixture.date("2027-01-20 09:00"))
        // The first of the recorded ones was on the 14th at 10:00, before this fixture's now.
        #expect(form.draft.dates.map(\.id) == [6, 5])
        #expect(form.timeProblem == nil)
        form.addTime(second.addingTimeInterval(20))
        #expect(form.draft.dates.count == 2)
        form.addTime(try fixture.date("2027-01-14 10:00"))
        #expect(form.timeProblem == .isOver && form.draft.dates.count == 2)
        form.add(try GridFixture().range("2027-01-22", "2027-01-23", allDay: true))
        #expect(form.timeProblem == .isWholeDay && form.draft.dates.count == 2)
        form.add(try GridFixture().range("2027-01-15 08:00", "2027-01-15 12:00"))
        #expect(form.timeProblem == nil)
        #expect(form.draft.dates.map(\.id) == [nil, 6, 5])
        form.removeTime(second)
        #expect(form.draft.dates.map(\.id) == [nil, 5])
    }

    @Test("a user of the server is one because the system address book has them")
    func people() async throws {
        let fixture = try await BookingFixture()
        let books = try await fixture.store.syncAddressBooks(
            [
                AddressBookRecord(loginId: fixture.login, url: "/addressbooks/users/lorelai/contacts/"),
                AddressBookRecord(
                    loginId: fixture.login, url: "/addressbooks/system/system/z-server-generated--system/"),
            ], loginId: fixture.login)
        for (folder, name) in [("contacts/", "luke"), ("--system/", "michel")] {
            let book = try #require(books.first { $0.url.hasSuffix(folder) }?.id)
            try await fixture.store.upsert(
                contact: ContactRecord(
                    addressBookId: book, href: "\(name).vcf", uid: name, vcard: "", displayName: name, syncedAt: 0),
                emails: [ContactEmailRecord(contactId: 0, position: 0, email: "\(name)@example.invalid")])
        }
        let form = try await fixture.proposal()
        await form.add([
            .init(email: "luke@example.invalid"), .init(email: "MICHEL@example.invalid", name: "Michel"),
            .init(email: "luke@example.invalid", name: "Again"), .init(email: " "),
        ])
        #expect(form.draft.participants.map(\.realm) == [.external, .internal])
        #expect(form.draft.participants.map(\.name) == ["luke@example.invalid", "Michel"])
        form.setAttendance(.optional, of: form.draft.participants[1])
        #expect(form.draft.participants.map(\.attendance) == [.required, .optional])
        form.remove(form.draft.participants[0])
        #expect(form.draft.participants.map(\.name) == ["Michel"])
    }

    @Test("a group or team is its members, because the server writes to every participant")
    func groups() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal()
        let crew = EventInvitee(email: "Kitchen+crew@group", name: "Kitchen crew", kind: .group)
        let members = ["sookie@example.invalid", "MANNY@example.invalid", "not an address"].map {
            EventInvitee(email: $0, group: "mailto:Kitchen+crew@group")
        }
        #expect(!form.invite([crew]) && !form.invite([crew, members[2]]))
        #expect(form.invite([crew] + members))
        #expect(await waitUntil { form.draft.participants.count == 2 })
        #expect(form.draft.participants.map(\.address) == ["sookie@example.invalid", "MANNY@example.invalid"])
        #expect(form.invited == ["sookie@example.invalid", "manny@example.invalid"])
    }

    // MARK: - When the people are busy

    @Test("other people or another week ask again, another day, title or time do not")
    func asking() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal()
        #expect(form.timesQuery == nil)
        await form.add([.init(email: "Sookie@example.invalid")])
        let first = try #require(form.timesQuery)
        #expect(first.addresses == ["sookie@example.invalid"])
        #expect(first.interval.start == (try fixture.date("2027-01-11 00:00")))
        form.draft.title = "Menu"
        form.minutes = "60"
        form.addTime(try fixture.date("2027-01-18 10:00"))
        form.grid.show(.day)
        form.grid.step(by: 1)
        #expect(form.timesQuery == first)
        form.grid.show(.week)
        form.grid.step(by: 1)
        let second = try #require(form.timesQuery)
        #expect(second.interval.start == (try fixture.date("2027-01-18 00:00")))
        await form.add([.init(email: "luke@example.invalid")])
        #expect(form.timesQuery?.addresses.count == 2 && form.timesQuery?.interval == second.interval)
        form.draft.participants = []
        #expect(form.timesQuery == nil)
    }

    @Test("busy, free, asking and not known are told apart, in the calendar and at each time")
    func busy() async throws {
        let fixture = try await BookingFixture()
        let form = try await fixture.proposal()
        let names = ["sookie", "luke", "michel", "rory"]
        await form.add(names.map { .init(email: "\($0)@example.invalid", name: $0.capitalized) })
        let (morning, evening) = (try fixture.date("2027-01-15 10:00"), try fixture.date("2027-01-15 18:00"))
        try await fixture.busy(
            "sookie@example.invalid",
            [("2027-01-15 09:30", "2027-01-15 10:15", .busy), ("2027-01-16 09:00", "2027-01-16 10:00", .unavailable)],
            for: form)
        try await fixture.busy("luke@example.invalid", [], for: form)
        try await fixture.busy("michel@example.invalid", nil, for: form)
        func states(_ date: Date) -> [Attendance]? { form.attendance(at: date)?.map(\.attendance) }
        #expect(states(morning) == [.asking, .asking, .asking, .asking])
        let query = try #require(form.timesQuery)
        let following = Task { await form.follow(query) }
        defer { following.cancel() }
        #expect(await waitUntil { states(morning) == [.busy, .free, .unknown, .asking] })
        #expect(states(evening) == [.free, .free, .unknown, .asking])

        let text = EventEditorText(calendar: fixture.shell.clock.calendar, locale: Locale(identifier: "en_GB"))
        func items() -> [CalendarGridItem] {
            form.times.items(
                of: form.draft.participants.map { ($0.address, $0.name ?? "") }, in: form.shownInterval, text: text)
        }
        #expect(
            items().map(\.title) == ["Sookie, busy", "Sookie, away", "Michel: Times not known", "Rory: Asking…"])
        #expect(items().map(\.isAllDay) == [false, false, true, true] && items().allSatisfy { !$0.canMove })
        // What is known of this week says nothing about the week after next.
        form.grid.step(by: 2)
        #expect(items().map(\.title) == ["Sookie", "Luke", "Michel", "Rory"].map { "\($0): Asking…" })
        #expect(form.attendance(at: morning) == nil)
    }

    @Test("the times the server holds for the proposal do not make its people busy")
    func held() async throws {
        let fixture = try await BookingFixture()
        var proposal = try BookingFixture.recordedProposal()
        proposal.duration = 60
        proposal.dates = try ["2027-01-15 12:00", "2027-01-15 11:00"].enumerated().map { index, text in
            var date = MeetingProposal.ProposedDate(date: try fixture.date(text))
            date.id = index
            return date
        }
        let form = try await fixture.proposal(proposal)
        // Both holds are one stretch of the server's answer.
        try await fixture.busy(
            proposal.participants[0].address,
            [("2027-01-15 11:00", "2027-01-15 13:00", .tentative), ("2027-01-15 15:00", "2027-01-15 16:00", .busy)],
            for: form)
        form.moveTime(proposal.dates[0].date, to: try fixture.date("2027-01-15 15:30"))
        let query = try #require(form.timesQuery)
        let following = Task { await form.follow(query) }
        defer { following.cancel() }
        #expect(await waitUntil { form.attendance(at: proposal.dates[1].date)?.map(\.attendance) == [.free] })
        #expect(form.draft.dates.map { form.attendance(at: $0.date)?.first?.attendance } == [.free, .busy])
    }

    @Test("a change keeps every id, and what is typed while an answer comes in")
    func modify() async throws {
        let fixture = try await BookingFixture()
        var proposal = try BookingFixture.recordedProposal()
        let ids = proposal.participants.map(\.id)
        proposal.participants[0].status = .pending
        try await fixture.set([proposal])
        let form = try await fixture.proposal(proposal, page: .answers)
        #expect(fixture.refreshed == [.proposals] || fixture.refreshed.isEmpty)
        form.edit()
        // The server would say yes and not do it.
        form.setAttendance(.optional, of: form.draft.participants[0])
        #expect(!form.hasChanges)
        form.draft.location = "Kitchen"
        proposal.participants[0].status = .responded
        try await fixture.set([proposal])
        #expect(form.draft.location == "Kitchen" && form.hasChanges)
        await form.save()
        guard case .modifyProposal(let sent)? = fixture.commands.last else { throw BookingFixture.Missing() }
        #expect(sent.id == 3 && sent.uuid == proposal.uuid && sent.location == "Kitchen")
        #expect(sent.participants.map(\.id) == ids && sent.dates == proposal.dates)
        #expect(form.page == .answers && form.draft.location == "Kitchen")
    }

    @Test("new answers show while they are looked at, and a deleted one says so")
    func following() async throws {
        let fixture = try await BookingFixture()
        var proposal = try BookingFixture.recordedProposal()
        try await fixture.set([proposal])
        let form = try await fixture.proposal(proposal, page: .answers)
        #expect(form.draft.answered == 1 && form.draft.isAnswered)
        proposal.participants.append(.init(name: "Rory", address: "rory@example.invalid", realm: .external))
        try await fixture.set([proposal])
        #expect(form.draft.participants.count == 2 && !form.draft.isAnswered)
        try await fixture.set([MeetingProposal]())
        #expect(form.isGone && !form.canSave)
    }

    @Test("a chosen time is made a meeting in the user's zone, and the calendar goes there")
    func meeting() async throws {
        let fixture = try await BookingFixture()
        let proposal = try BookingFixture.recordedProposal()
        try await fixture.set([proposal])
        var shown: [Date] = []
        fixture.center.meetingMade = { shown.append($0) }
        let form = try await fixture.proposal(proposal, page: .answers)
        fixture.refusal = .server(status: 500, message: nil)
        await form.makeMeeting(at: proposal.dates[1])
        #expect(form.failure != nil && fixture.center.session != nil && shown.isEmpty)
        fixture.refusal = nil
        await form.makeMeeting(at: proposal.dates[1])
        #expect(fixture.commands.last == .convertProposal(id: 3, date: 6, timezone: "Europe/Berlin"))
        #expect(fixture.center.session == nil && shown == [proposal.dates[1].date])
    }

    @Test("deleting and the conversation")
    func rest() async throws {
        let fixture = try await BookingFixture(capabilities: #"{"spreed":{}}"#)
        let proposal = try BookingFixture.recordedProposal()
        try await fixture.set([proposal])
        let form = try await fixture.proposal(proposal)
        #expect(form.hasConversations && !form.makesConversation)
        form.makesConversation = true
        #expect(form.draft.location == "Talk conversation")
        form.makesConversation = false
        #expect(form.draft.location?.isEmpty == true)
        await form.delete()
        #expect(fixture.commands == [.deleteProposal(id: 3)] && fixture.center.session == nil)
    }

    // MARK: - Reading the answers

    @Test("each cell is the vote of its person for its date")
    func answers() throws {
        let proposal = try BookingFixture.recordedProposal()
        let answers = ProposalAnswersTable.answers(proposal)
        #expect(answers.count == 2)
        #expect(answers[ProposalAnswersTable.key(3, 5)] == .yes)
        #expect(answers[ProposalAnswersTable.key(3, 7)] == nil)
        #expect(answers[ProposalAnswersTable.key(nil, 5)] == nil)
        #expect(Set([.yes, .no, .maybe, nil].map { ProposalAnswersTable.look($0).1 }).count == 4)
    }

    @Test("dates are grouped by the user's day, not by the server's")
    func days() throws {
        let grid = try GridFixture(zone: "Pacific/Auckland")
        let text = ProposalTimeText(calendar: grid.calendar, locale: Locale(identifier: "en_GB"))
        // 09:00 GMT on the 14th is 22:00 there, and 12:00 GMT is the next day.
        let dates = [1_799_928_000, 1_799_917_200].map {
            MeetingProposal.ProposedDate(date: Date(timeIntervalSince1970: $0))
        }
        let days = text.days(dates)
        #expect(days.map { grid.calendar.component(.day, from: $0.day) } == [14, 15])
        #expect(text.times(dates[1].date, minutes: 30) == "22:00 – 22:30")
    }
}
