// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import NCMailStore
import Testing

@testable import NextcloudMail

/// "Reply with meeting": typed attendees, and the calendar it is written to.
@MainActor
@Suite("Meeting form")
struct MeetingFormTests {
    private func form(typed: String) -> MeetingForm {
        let form = MeetingForm()
        form.draft.attendees = [MeetingAttendee(name: "Alice", email: "alice@example.com")]
        form.newAddress = typed
        form.resolveAttendees()
        return form
    }

    @Test func pendingTextBecomesAnAttendee() {
        let added = form(typed: " Bob <bob@example.com> ")
        #expect(added.draft.attendees.last == MeetingAttendee(name: "Bob", email: "bob@example.com"))
        #expect(added.newAddress.isEmpty)
        #expect(added.attendeeProblem == nil)
        #expect(form(typed: "  ").attendeeProblem == nil)
    }

    @Test func invalidTextStaysWithAReasonUntilItIsEdited() {
        let refused = form(typed: "bob@")
        #expect(refused.draft.attendees.count == 1)
        #expect(refused.newAddress == "bob@")
        #expect(refused.attendeeProblem == .invalid("bob@"))

        refused.newAddress = "bob@example.com"
        #expect(refused.attendeeProblem == nil)
    }

    @Test func aDuplicateIsRefusedWhateverItsCase() {
        let refused = form(typed: "ALICE@example.com")
        #expect(refused.draft.attendees.count == 1)
        #expect(refused.attendeeProblem == .duplicate("ALICE@example.com"))
    }

    @Test func aListKeepsOnlyWhatCouldNotBeAdded() {
        let mixed = form(typed: "bob@example.com, nonsense, carol@example.com")
        #expect(mixed.draft.attendees.map(\.email) == ["alice@example.com", "bob@example.com", "carol@example.com"])
        #expect(mixed.newAddress == "nonsense")
        #expect(mixed.attendeeProblem == .invalid("nonsense"))
    }

    private func calendar(_ id: Int64, _ name: String, writable: Bool = true, events: Bool = true) -> CalendarRecord {
        CalendarRecord(
            id: id, loginId: 1, url: "https://cloud.example.com/\(name)/", displayName: name, isWritable: writable,
            supportsEvents: events, fetchedAt: 0)
    }

    @Test func theChosenCalendarSurvivesAMirrorPassAndAFirstOneIsPicked() {
        let form = MeetingForm()
        form.calendarsChanged(from: [], to: [calendar(1, "personal"), calendar(2, "work")])
        #expect(form.calendarId == 1)

        form.calendarId = 2
        form.calendarsChanged(
            from: [calendar(1, "personal"), calendar(2, "work")], to: [calendar(3, "personal"), calendar(4, "work")])
        #expect(form.calendarId == 4)
    }

    @Test func aMissingEventCalendarHasItsReason() {
        #expect(CalendarObjects.missingEventCalendar(in: []) == .noCalendars)
        let unusable = [calendar(1, "birthdays", writable: false), calendar(2, "tasks", events: false)]
        #expect(CalendarObjects.missingEventCalendar(in: unusable) == .noneWritable)
        #expect(CalendarObjects.missingEventCalendar(in: unusable + [calendar(3, "personal")]) == nil)
    }
}
