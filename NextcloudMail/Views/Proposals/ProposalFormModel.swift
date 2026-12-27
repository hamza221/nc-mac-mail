// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// One meeting proposal in the sheet: its answers, or its form.
@MainActor
@Observable
final class ProposalFormModel: BookingForm {
    enum Page { case answers, form }

    /// Why a time was not taken.
    enum TimeProblem { case isOver, isWholeDay }

    let id = UUID()
    let account: BookingAccount
    let services: BookingServices
    let hasConversations: Bool
    /// Where people are looked for.
    let login: PeopleSource
    /// When the people are busy, around the day of ``grid``.
    let times: AttendeeTimes
    /// The day and the length of the calendar beside the form.
    let grid: CalendarViewState

    private(set) var page: Page
    /// As the server has it. Nil while it is new.
    private(set) var proposal: MeetingProposal?
    var draft: MeetingProposal
    /// The length as typed.
    var minutes: String { didSet { draft.duration = BookingText.number(minutes) ?? 0 } }
    var question: BookingQuestion?
    private(set) var isBusy = false
    private(set) var failure: String?
    private(set) var timeProblem: TimeProblem?
    /// Who was just written to.
    private(set) var notice: String?
    /// It was deleted or decided elsewhere while it was open.
    private(set) var isGone = false

    @ObservationIgnored var finished: () -> Void = {}
    @ObservationIgnored var meetingMade: (Date) -> Void = { _ in }

    private var original: MeetingProposal

    init(_ proposal: MeetingProposal?, page: Page, account: BookingAccount, services: BookingServices) {
        self.proposal = proposal
        self.page = page
        self.account = account
        self.services = services
        hasConversations = services.features.has(.talk, loginId: account.loginId)
        login = PeopleSource(
            loginId: account.loginId, sessionId: account.sessionId, server: account.server,
            hasTeams: services.features.has(.teams, loginId: account.loginId))
        times = AttendeeTimes(services: services)
        // The web client's defaults, which differ from the server's in the notification.
        let draft =
            proposal ?? MeetingProposal(title: "", duration: 30, responseNotify: false, participants: [], dates: [])
        self.draft = draft
        original = draft
        minutes = String(draft.duration)
        grid = CalendarViewState(clock: services.clock, mode: .week)
        if let first = draft.dates.map(\.date).min(), first > services.clock.now {
            grid.show(services.clock.day(of: first))
        }
    }

    var isNew: Bool { proposal == nil }
    var text: BookingText {
        BookingText(calendar: services.clock.calendar, locale: services.clock.calendar.locale ?? .current)
    }
    var isOffline: Bool { services.isOffline() }
    var hasChanges: Bool { page == .form && draft != original }

    var problem: String? {
        if draft.title.allSatisfy(\.isWhitespace) { return String(localized: "It needs a title.") }
        if [draft.title, draft.description ?? "", draft.location ?? ""].contains(where: Self.looksLikeHTML) {
            return String(localized: "The server takes no “<” in front of a word: it reads that as HTML.")
        }
        if draft.duration < 1 { return String(localized: "It has to last at least one minute.") }
        if draft.participants.isEmpty { return String(localized: "Add at least one person.") }
        if draft.dates.isEmpty { return String(localized: "Add at least one time.") }
        return nil
    }

    var canSave: Bool { !isBusy && !isGone && !isOffline && question == nil && problem == nil && (isNew || hasChanges) }

    /// What PHP's `strip_tags` would take out, which is what the server compares with.
    static func looksLikeHTML(_ text: String) -> Bool { text.contains(/<(\S|$)/) }

    // MARK: - Fields

    /// The place is a conversation that is made with the meeting.
    var makesConversation: Bool {
        get { draft.location == MeetingProposal.talkLocation }
        set { draft.location = newValue ? MeetingProposal.talkLocation : "" }
    }

    /// Everybody in it, lowercased.
    var invited: Set<String> { Set(draft.participants.map { $0.address.lowercased() }) }

    /// Adds whoever was found. A group or team is its members: the server writes to every participant, and
    /// no mail reaches the group's own address.
    ///
    /// - Returns: false when none of them has an address.
    func invite(_ people: [EventInvitee]) -> Bool {
        let people = people.filter { $0.kind != .group && ComposerAddress(email: $0.email).isValid }
            .map { EventSeed.Person(email: $0.email, name: $0.name) }
        guard !people.isEmpty else { return false }
        Task { await add(people) }
        return true
    }

    func add(_ people: [EventSeed.Person]) async {
        for person in people {
            let address = person.email.trimmingCharacters(in: .whitespaces)
            guard !address.isEmpty, !isInvited(address) else { continue }
            let realm: MeetingProposal.Participant.Realm = await isColleague(address) ? .internal : .external
            // Somebody typed the same one meanwhile.
            guard !isInvited(address) else { continue }
            let name = person.name.flatMap { $0.isEmpty ? nil : $0 }
            draft.participants.append(.init(name: name ?? address, address: address, realm: realm))
        }
    }

    private func isInvited(_ address: String) -> Bool {
        draft.participants.contains { $0.address.caseInsensitiveCompare(address) == .orderedSame }
    }

    /// Whether the address is a user's of this server: the system address book has them all, as far as
    /// the server lets this user see them. The times are then blocked in their calendar.
    private func isColleague(_ address: String) async -> Bool {
        guard let books = try? await services.store.addressBooks(loginId: account.loginId),
            let contacts = try? await services.store.contacts(withEmail: address)
        else { return false }
        let system = Set(books.filter(SharedItemsScope.isSystemAddressBook).compactMap(\.id))
        return contacts.contains { system.contains($0.addressBookId) }
    }

    func remove(_ participant: MeetingProposal.Participant) {
        draft.participants.removeAll { $0.address == participant.address }
    }

    /// Only before the proposal is sent. The server takes a new attendance for somebody it has, says
    /// yes and keeps the old one (`ProposalParticipantCollection::compare` looks at addresses only).
    static func canSetAttendance(of participant: MeetingProposal.Participant) -> Bool { participant.id == nil }

    func setAttendance(
        _ attendance: MeetingProposal.Participant.Attendance, of participant: MeetingProposal.Participant
    ) {
        guard Self.canSetAttendance(of: participant),
            let index = draft.participants.firstIndex(where: { $0.address == participant.address })
        else { return }
        draft.participants[index].attendance = attendance
    }

    // MARK: - When people are busy

    /// Whom to ask about and which days: the week of the day that is shown and the one after it. Nil while
    /// there is nobody in it.
    var timesQuery: AttendeeTimesQuery? {
        guard page == .form, !draft.participants.isEmpty else { return nil }
        return AttendeeTimesQuery(
            addresses: draft.participants.map { $0.address.lowercased() },
            interval: AttendeeTimesQuery.interval(
                around: DateInterval(start: grid.date, duration: 0), calendar: services.clock.calendar),
            loginId: account.loginId, sessionId: account.sessionId, isOffline: isOffline)
    }

    /// Keeps ``times`` up to date until the task is cancelled.
    func follow(_ query: AttendeeTimesQuery) async {
        await times.follow(query, ownTimes: heldTimes, wantsDetails: false)
    }

    /// The server holds every time of a sent proposal in the calendars of its users, which makes them busy
    /// then ([ADR-0238](../../../docs/decisions/0238-a-proposals-own-times-are-not-busy.md)).
    private var heldTimes: [DateInterval] {
        guard let proposal, proposal.duration > 0 else { return [] }
        return proposal.dates.map(\.date).sorted()
            .map { DateInterval(start: $0, duration: TimeInterval(proposal.duration * 60)) }
    }

    var gridConfiguration: CalendarGridConfiguration { services.display().configuration(services.clock.calendar) }

    /// The days in the calendar.
    var shownInterval: DateInterval {
        CalendarGridDates(gridConfiguration).interval(for: grid.mode, containing: grid.date)
    }

    func interval(of date: Date) -> DateInterval {
        DateInterval(start: date, duration: TimeInterval(max(draft.duration, 1) * 60))
    }

    /// Who can come at one of the times. Nil: it is not among the days that were asked about.
    func attendance(at date: Date) -> [(name: String, attendance: Attendance)]? {
        let time = interval(of: date)
        guard let asked = timesQuery?.interval, asked.start <= time.start, asked.end >= time.end else { return nil }
        return draft.participants.map {
            (ProposalAnswersTable.name($0), times.attendance(of: $0.address, at: time))
        }
    }

    // MARK: - Times

    /// A time from the grid, or typed.
    func add(_ range: CalendarGridRange) {
        guard !range.isAllDay else {
            timeProblem = .isWholeDay
            return
        }
        addTime(range.start)
    }

    func addTime(_ date: Date) {
        guard let date = accepted(date), !draft.dates.contains(where: { $0.date == date }) else { return }
        draft.dates.append(.init(date: date))
        draft.dates.sort { $0.date < $1.date }
    }

    /// Its id stays, so the server knows which one it was, and drops its votes.
    func moveTime(_ old: Date, to new: Date) {
        guard let new = accepted(new), !draft.dates.contains(where: { $0.date == new }),
            let index = draft.dates.firstIndex(where: { $0.date == old })
        else { return }
        draft.dates[index].date = new
        draft.dates.sort { $0.date < $1.date }
    }

    func removeTime(_ date: Date) {
        timeProblem = nil
        draft.dates.removeAll { $0.date == date }
    }

    private func accepted(_ date: Date) -> Date? {
        // Whole minutes: the server keeps no more, and the picker's seconds are nobody's choice.
        let date = Date(timeIntervalSince1970: (date.timeIntervalSince1970 / 60).rounded(.down) * 60)
        timeProblem = date > services.clock.now ? nil : .isOver
        return timeProblem == nil ? date : nil
    }

    // MARK: - Pages

    func edit() {
        guard let proposal else { return }
        reset(to: proposal)
        notice = nil
        page = .form
    }

    private func reset(to proposal: MeetingProposal) {
        self.proposal = proposal
        draft = proposal
        original = proposal
        minutes = String(proposal.duration)
        failure = nil
        timeProblem = nil
    }

    /// The row changed: an answer came in, or it is gone.
    func listChanged(_ proposals: [MeetingProposal]) {
        guard !isBusy, let id = proposal?.id else { return }
        guard let new = proposals.first(where: { $0.id == id }) else {
            isGone = true
            return
        }
        // What is being typed stays, and is saved over it, as on the web.
        if hasChanges { proposal = new } else { reset(to: new) }
    }

    // MARK: - Sending

    func save() async {
        guard canSave else { return }
        let known = Set(await proposals().map(\.id))
        let isNew = isNew
        guard await run(isNew ? .createProposal(draft) : .modifyProposal(draft)) else { return }
        let id = proposal?.id
        let stored = await proposals().first { isNew ? !known.contains($0.id) : $0.id == id }
        guard let stored else { return finished() }
        reset(to: stored)
        let names = EventEditorText(calendar: text.calendar, locale: text.locale)
            .names(stored.participants.map { $0.name ?? $0.address })
        notice = String(localized: "\(names) got an email.")
        page = .answers
    }

    func delete() async {
        question = nil
        guard let id = proposal?.id, !isBusy, await run(.deleteProposal(id: id)) else { return }
        finished()
    }

    func makeMeeting(at date: MeetingProposal.ProposedDate) async {
        question = nil
        guard let id = proposal?.id, let dateId = date.id, !isBusy,
            await run(.convertProposal(id: id, date: dateId, timezone: services.clock.timeZone.identifier))
        else { return }
        finished()
        meetingMade(date.date)
    }

    private func run(_ command: BookingCommand) async -> Bool {
        isBusy = true
        failure = nil
        let outcome = await services.run(account.sessionId, command)
        isBusy = false
        failure = text.failure(outcome, at: services.clock.now)
        return outcome.isSuccess
    }

    private func proposals() async -> [MeetingProposal] {
        let row = try? await services.store.serverResult(
            kind: BookingList.proposals.kind, key: BookingList.key, loginId: account.loginId)
        return BookingAnswer<MeetingProposal>(row).items ?? []
    }
}
