// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

@Suite("Attendees: finding")
struct AttendeeSuggestionTests {
    private func contact(_ email: String, _ name: String) -> RecipientSuggestion {
        RecipientSuggestion(id: email, email: email, label: name, kind: .contact(contactId: 1))
    }

    @Test func theMacComesBeforeTheServer() {
        let found = AttendeeSuggestions.merge(
            term: "so", local: [contact("sookie@x.invalid", "Sookie"), contact("sonia@x.invalid", "Sonia")],
            teams: [
                TeamRecord(loginId: 1, remoteId: "t1", displayName: "Soup team", fetchedAt: 0),
                TeamRecord(loginId: 1, remoteId: "t2", displayName: "Kitchen", fetchedAt: 0),
            ],
            users: [
                FoundPrincipal(userId: "sookie", name: "Sookie S.", email: "Sookie@x.invalid"),
                FoundPrincipal(userId: "soren", name: "Soren", email: nil),
                FoundPrincipal(userId: "sol", name: "Sol", email: "sol@x.invalid"),
            ], invited: ["sonia@x.invalid"])
        #expect(found.map(\.name) == ["Sookie", "Soup team", "Sol", "Soren"])
        // Somebody without an address is shown, last, and cannot be chosen.
        #expect(found.map(\.canBeChosen) == [true, true, true, false])
    }

    @Test func anAddressIsOfferedOnceItIsOne() {
        func offered(_ term: String, invited: Set<String> = []) -> [String] {
            AttendeeSuggestions.merge(
                term: term, local: [contact("sookie@x.invalid", "Sookie")], invited: invited
            ).map(\.id)
        }
        #expect(offered("sookie@y.invalid") == ["sookie@y.invalid", "sookie@x.invalid"])
        #expect(offered("sookie@y") == ["sookie@x.invalid"])
        #expect(offered("sookie@y.i") == ["sookie@x.invalid"])
        #expect(offered("Sookie@x.invalid") == ["sookie@x.invalid"])
        #expect(offered("sookie@x.invalid", invited: ["sookie@x.invalid"]).isEmpty)
    }

    @Test func aTeamThatIsOnTheEventIsNotOfferedAgain() {
        let team = TeamRecord(loginId: 1, remoteId: "AbC", displayName: "Soup team", fetchedAt: 0)
        #expect(
            AttendeeSuggestions.merge(term: "soup", local: [], teams: [team], invited: ["circle+abc@cloud.invalid"])
                .isEmpty)
    }
}

/// The editor's model with people on the event, down to the stored object.
@Suite("Attendees: in the editor", .serialized)
@MainActor
struct AttendeeModelTests {
    private typealias Fixture = AttendeeFixture

    private func lines(_ fixture: Fixture, in calendar: Int64, _ name: String) async throws -> [String] {
        try await fixture.editor.event(in: calendar).component.properties(name).map(\.serializedLine)
    }

    // MARK: Finding

    @Test func savingTakesTheTypedAddressOrKeepsTheEditorOpen() async throws {
        let fixture = try await Fixture()
        let model = try await fixture.new()
        model.invite([EventInvitee(email: Fixture.sookie, name: nil)])
        var finished = false
        model.finished = { finished = true }
        for text in ["unfinished@", Fixture.sookie.uppercased()] {
            model.attendeeText = text
            await model.save(.occurrence)
            #expect(!finished && model.failure != nil && model.attendeeText == text)
        }
        model.attendeeText = "Luke <\(Fixture.luke)>, nonsense, carol@example.com"
        #expect(model.failure == nil)
        await model.save(.occurrence)
        #expect(!finished && model.attendeeText == "nonsense")
        #expect(model.invited.contains("carol@example.com"))
        model.attendeeText = "  "
        await model.save(.occurrence)
        #expect(finished && model.failure == nil)
        let attendees = try await lines(fixture, in: fixture.inn, "ATTENDEE")
        #expect(attendees.contains { $0.hasSuffix("mailto:\(Fixture.luke)") })
    }

    @Test func aContactAndAUserAreFoundAndStored() async throws {
        let fixture = try await Fixture()
        try await fixture.contact("Sookie St. James", [Fixture.sookie])
        try await fixture.answer(
            .principalSearch, "so", [FoundPrincipal(userId: "sol", name: "Sol", email: "sol@example.invalid")])
        let model = try await fixture.new()
        #expect(model.organizer == nil && model.canInvite)
        let finder = AttendeeFinder(services: model.services)
        let group = try #require(model.group).people
        let search = Task { await finder.find("so", in: group, invited: model.invited, pause: .zero) }
        #expect(await waitUntil { finder.suggestions.map(\.name) == ["Sookie St. James", "Sol"] })
        search.cancel()
        for suggestion in finder.suggestions {
            guard case .person(let person) = suggestion.choice else { continue }
            model.invite([person])
        }
        // The organiser is there with the first one, before anything is saved.
        #expect(model.organizer?.email == Fixture.me)
        #expect(model.audience?.people.map(\.displayName) == ["Sookie St. James", "Sol"])
        await model.save(.occurrence)
        let end = "CUTYPE=INDIVIDUAL;PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT;RSVP=TRUE:mailto:"
        #expect(
            try await lines(fixture, in: fixture.inn, "ATTENDEE") == [
                "ATTENDEE;CN=Sookie St. James;\(end)\(Fixture.sookie)", "ATTENDEE;CN=Sol;\(end)sol@example.invalid",
            ])
        #expect(try await lines(fixture, in: fixture.inn, "ORGANIZER") == ["ORGANIZER:mailto:\(Fixture.me)"])
    }

    @Test func removingTheLastOneRemovesTheOrganizer() async throws {
        let fixture = try await Fixture()
        let id = try await fixture.editor.mirror.add(
            "a", EventEditorModelTests.single + EventEditorModelTests.guests, to: fixture.inn)
        let model = try await fixture.editor.open(id)
        model.isEditing = true
        let guests = model.draft.guests
        model.draft.remove(try #require(guests.first))
        await model.save(.occurrence)
        #expect(
            try await lines(fixture, in: fixture.inn, "ATTENDEE") == [EventEditorModelTests.guests[2]])
        let again = try await fixture.editor.open(id)
        again.draft.remove(try #require(again.draft.guests.first))
        await again.save(.occurrence)
        #expect(try await lines(fixture, in: fixture.inn, "ORGANIZER").isEmpty)
        #expect(try await lines(fixture, in: fixture.inn, "X-KEPT") == ["X-KEPT:1"])
    }

    @Test func aContactGroupBringsItsMembers() async throws {
        let fixture = try await Fixture()
        try await fixture.contact("Sookie", [Fixture.sookie])
        try await fixture.contact("Luke", [Fixture.luke])
        try await fixture.contact("Kitchen crew", [], members: ["Sookie", "Luke"], isGroup: true)
        let model = try await fixture.new()
        let finder = AttendeeFinder(services: model.services)
        let search = Task {
            await finder.find("kitchen", in: try #require(model.group).people, invited: model.invited, pause: .zero)
        }
        #expect(await waitUntil { finder.suggestions.count == 1 })
        search.cancel()
        guard case .group(_, let members) = try #require(finder.suggestions.first).choice else {
            Issue.record("a group is a group")
            return
        }
        #expect(Set(members.map(\.email)) == [Fixture.sookie, Fixture.luke])
        #expect(members.allSatisfy { $0.group == "mailto:Kitchen+crew@group" })
    }

    // MARK: Whose event it is

    private func delegate(
        _ fixture: Fixture, addresses: [String]?, name: String? = "Michel Gerard"
    ) async throws -> Int64 {
        let home = "https://cloud0.example.invalid/remote.php/dav/principals/users/michel/"
        let desk = try await fixture.editor.mirror.calendar("Front desk", position: 5) {
            $0.delegatorURL = home
            $0.sharedBy = "principals/users/michel"
            $0.ownerName = name
        }
        if let addresses {
            let json = String(decoding: try JSONEncoder().encode([home: addresses]), as: UTF8.self)
            try await fixture.store.setMetaValue(
                json, forKey: MailStore.calendarDelegatorAddressesKey(loginId: fixture.login))
            let catalog = fixture.editor.shell.catalog
            #expect(await waitUntil { catalog.logins.first?.delegators[home] == Set(addresses) })
        }
        try await fixture.editor.settleCatalog()
        return desk
    }

    @Test func theDelegatorInvites() async throws {
        let fixture = try await Fixture()
        let desk = try await delegate(fixture, addresses: ["michel@example.invalid"])
        let model = try await fixture.new([.init(email: Fixture.sookie), .init(email: "michel@example.invalid")])
        #expect(model.organizer?.email == Fixture.me)
        model.setCalendar(desk)
        #expect(model.organizer == EventOrganizer(email: "michel@example.invalid", name: "Michel Gerard"))
        await model.save(.occurrence)
        #expect(model.failure == nil)
        #expect(
            try await lines(fixture, in: desk, "ORGANIZER") == [
                "ORGANIZER;CN=Michel Gerard:mailto:michel@example.invalid"
            ])

        // And the event is the user's to change afterwards.
        let id = try #require(try await fixture.editor.objects(in: desk).first).id
        let again = try await fixture.editor.open(id)
        #expect(!again.isSomebodyElses && again.canEditInvitation)
        again.draft.title = "Later"
        #expect(again.audience?.people.map(\.email) == [Fixture.sookie])
    }

    @Test func aSeedInADelegatedCalendarDoesNotInviteItsOwner() async throws {
        let fixture = try await Fixture()
        let desk = try await delegate(fixture, addresses: ["michel@example.invalid"])
        let model = try await fixture.new(
            [.init(email: "michel@example.invalid"), .init(email: Fixture.sookie)], calendar: desk)
        #expect(model.draft.allGuests.map(\.email) == [Fixture.sookie])
    }

    @Test func aDelegatorWithoutAnAddressCannotInvite() async throws {
        let fixture = try await Fixture()
        let desk = try await delegate(fixture, addresses: [])
        let model = try await fixture.new(calendar: desk)
        #expect(!model.canInvite && model.canEditInvitation)
        model.invite([EventInvitee(email: Fixture.sookie)])
        #expect(model.draft.attendees.isEmpty)
    }

    @Test func aDelegateAnswersForTheDelegator() async throws {
        let fixture = try await Fixture()
        let desk = try await delegate(fixture, addresses: ["michel@example.invalid"])
        let id = try await fixture.editor.mirror.add(
            "a",
            EventEditorModelTests.single + [
                "ORGANIZER:mailto:\(Fixture.sookie)", "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:michel@example.invalid",
                "ATTENDEE;PARTSTAT=NEEDS-ACTION:mailto:\(Fixture.me)",
            ], to: desk)
        let model = try await fixture.editor.open(id)
        #expect(model.isSomebodyElses && model.ownAttendee?.email == "michel@example.invalid")
        await model.answer(.accepted)
        #expect(model.failure == nil)
        let event = try await fixture.editor.event(in: desk)
        #expect(event.attendee(matching: "michel@example.invalid")?.partstat == .accepted)
        #expect(event.attendee(matching: Fixture.me)?.partstat == .needsAction)
    }

    @Test func aMeetingOfTheUsersInTheDelegatorsCalendar() async throws {
        let fixture = try await Fixture()
        let desk = try await delegate(fixture, addresses: ["michel@example.invalid"])
        let mine = EventEditorModelTests.single + ["ORGANIZER:mailto:\(Fixture.me)"]
        // Put there by the user: theirs. The delegator's copy of an invitation: not.
        let own = try await fixture.editor.mirror.add("a", mine + ["ATTENDEE:mailto:\(Fixture.sookie)"], to: desk)
        #expect(try await !fixture.editor.open(own).isSomebodyElses)
        let copy = try await fixture.editor.mirror.add("b", mine + ["ATTENDEE:mailto:michel@example.invalid"], to: desk)
        #expect(try await fixture.editor.open(copy).isSomebodyElses)
    }

    @Test func anUnreadDelegatorKeepsTheEventEditable() async throws {
        let fixture = try await Fixture()
        let desk = try await delegate(fixture, addresses: nil)
        let id = try await fixture.editor.mirror.add(
            "a",
            EventEditorModelTests.single + [
                "ORGANIZER:mailto:michel@example.invalid", "ATTENDEE:mailto:\(Fixture.sookie)",
            ], to: desk)
        #expect(try await !fixture.editor.open(id).isSomebodyElses)
    }

    @Test func aChosenOrganizerStaysInItsCalendar() async throws {
        let fixture = try await Fixture()
        let shared = try await fixture.editor.mirror.calendar("Kitchen") {
            $0.sharedBy = "principals/users/sookie"
            $0.ownerName = "Sookie"
        }
        try await fixture.editor.settleCatalog()
        let model = try await fixture.new([.init(email: Fixture.luke)], calendar: shared)
        #expect(model.calendar?.owner == "principals/users/sookie")
        #expect(model.organizer?.email == Fixture.me)
        model.draft.setOrganizer(EventOrganizer(email: Fixture.sookie, name: "Sookie"), attending: model.organizer)
        #expect(model.organizer?.email == Fixture.sookie)
        #expect(model.draft.allGuests.map(\.email) == [Fixture.luke, Fixture.me])
        model.setCalendar(fixture.inn)
        #expect(model.organizer?.email == Fixture.me)
    }

    // MARK: Times

    @Test func busyFreeAndNotKnownAreThreeThings() async throws {
        let fixture = try await Fixture()
        let model = try await fixture.new([.init(email: Fixture.sookie), .init(email: Fixture.luke)])
        model.draft.invite([EventInvitee(email: "taylor@elsewhere.invalid")], organizer: nil)
        try await fixture.busy(Fixture.me, [], for: model)
        try await fixture.busy(Fixture.sookie, [("2027-01-14 09:30", "2027-01-14 11:00", .busy)], for: model)
        try await fixture.busy(Fixture.luke, nil, for: model)
        try await fixture.following(model) { times in
            #expect(await waitUntil { times.answered.count == 3 })
            #expect(times.attendance(of: Fixture.me, at: model.time) == .free)
            #expect(times.attendance(of: Fixture.sookie, at: model.time) == .busy)
            #expect(times.attendance(of: Fixture.luke, at: model.time) == .unknown)
            // The answer about Taylor is on its way.
            #expect(times.attendance(of: "taylor@elsewhere.invalid", at: model.time) == .asking)

            let suggested = model.suggestedTimes(times, limit: 3)
            let eleven = try GridFixture().date("2027-01-14 11:00")
            #expect(suggested.first == DateInterval(start: eleven, duration: 3_600))
            model.move(to: try #require(suggested.first), isAllDay: false)
            #expect(times.attendance(of: Fixture.sookie, at: model.time) == .free)
        }
        await model.save(.occurrence)
        #expect(
            try await lines(fixture, in: fixture.inn, "DTSTART") == ["DTSTART;TZID=Europe/Berlin:20270114T110000"])
    }

    @Test func offlineNobodyIsFree() async throws {
        let fixture = try await Fixture()
        var services = fixture.editor.services
        services.isOffline = { true }
        let base = try await fixture.new([.init(email: Fixture.sookie)])
        var object = ICalendar()
        object.root.components = [try component(base)]
        let model = try #require(
            EventEditorModel(
                new: object, updates: false, calendarId: fixture.inn, groups: base.groups, services: services))
        try await fixture.following(model) { times in
            #expect(await waitUntil { times.query != nil })
            #expect(times.attendance(of: Fixture.sookie, at: model.time) == .unknown)
        }
    }

    private func component(_ model: EventEditorModel) throws -> ICalComponent {
        var component = try #require(model.component)
        model.draft.write(to: &component, replacing: nil, displayZone: model.services.clock.timeZone)
        return component
    }

    @Test func aDayBecomesHoursOnlyWhereItMay() async throws {
        let fixture = try await Fixture()
        let grid = try GridFixture()
        let model = try await fixture.new()
        model.move(
            to: DateInterval(start: try grid.date("2027-01-18"), end: try grid.date("2027-01-20")), isAllDay: true)
        await model.save(.occurrence)
        let event = try await fixture.editor.event(in: fixture.inn)
        #expect(event.component.property("DTSTART")?.serializedLine == "DTSTART;VALUE=DATE:20270118")
        #expect(event.component.property("DTEND")?.serializedLine == "DTEND;VALUE=DATE:20270120")

        let id = try await fixture.editor.mirror.add("w", EventEditorModelTests.weekly, to: fixture.editor.home)
        let series = try await fixture.editor.open(id, at: EventEditorModelTests.third)
        series.move(
            to: DateInterval(start: try grid.date("2027-01-28"), end: try grid.date("2027-01-29")), isAllDay: true)
        #expect(!series.hasChanges)
    }

    // MARK: What the server has

    @Test func whatTheServerLacksIsNotOffered() async throws {
        let fixture = try await Fixture()
        func features() async throws -> Set<ServerFeature> { try #require(try await fixture.new().group).features }
        #expect(try await features().isEmpty)
        let talk = #"{"spreed":{"config":{"conversations":{"can-create":true}}},"circles":{}}"#
        let expected: Set<ServerFeature> = [.talk, .talkRoomCreation, .teams, .invitationForwarding]
        try await fixture.server("33.0.12", capabilities: "{}")
        #expect(try await features().isDisjoint(with: expected))
        try await fixture.server("34.0.0", capabilities: talk)
        #expect(try await features().isSuperset(of: expected))
        try await fixture.server("34.0.0", capabilities: #"{"spreed":{}}"#)
        let usersOnly = try await features()
        #expect(usersOnly.contains(.talk) && !usersOnly.contains(.talkRoomCreation))
    }

    @Test func aRoomGivesAnEventItsPlace() async throws {
        let fixture = try await Fixture()
        let library = BookableRoom(name: "Library", email: "library@x.invalid", address: "1 Main St")
        let van = BookableRoom(name: "Van", email: "van@x.invalid", isRoom: false)
        let model = try await fixture.new()
        model.book([van])
        #expect(model.draft.location.isEmpty)
        model.draft.remove(try #require(model.draft.bookings.first))
        model.book([library, van])
        #expect(model.draft.location == "1 Main St")
        #expect(model.draft.guests.isEmpty && model.draft.bookings.count == 2)
        await model.save(.occurrence)
        let rooms = try await lines(fixture, in: fixture.inn, "ATTENDEE")
        #expect(rooms.first?.contains("CUTYPE=ROOM") == true && rooms.last?.contains("CUTYPE=RESOURCE") == true)
        #expect(try await lines(fixture, in: fixture.inn, "ORGANIZER").count == 1)
    }
}
