// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailNet
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// One event in the editor: what it was, what it is to be, and what the user may do with it.
///
/// Both sizes of the editor draw the same model, so going from the quick one to all details loses
/// nothing. What it queues goes through the login's `CalendarWriter`.
@MainActor
@Observable
final class EventEditorModel: Identifiable {
    /// The occurrence that was opened, and the row it came from. The row is what a merge starts from.
    struct Opened {
        var record: CalendarObjectRecord
        var object: ICalendar
        let id: ICalRecurrenceID
        /// `ICalendar.component(at:)`: the series moved to this occurrence.
        var component: ICalComponent
    }

    private struct Base {
        var object: ICalendar
        var component: ICalComponent
        /// What the component says already; nil when it says nothing.
        var read: EventDraft?
        /// Saving it twice updates the first.
        var updates = false
    }

    /// Something to settle before the editor goes on. It is asked in the editor, not in a dialog: a
    /// popover cannot carry one.
    enum Question: Equatable {
        case discard
        /// Which dates of the series to save.
        case scope
        /// The series keeps its time when it is edited from a later date.
        case seriesTime
        /// These people cannot open the files that were attached.
        case access(files: [String], people: [String])
        case delete(ICalScope)
    }

    private struct Consent {
        var seriesTime = false
        /// Whether to share the new files; nil: not asked yet.
        var sharing: Bool?
    }

    let id = UUID()
    let services: EventEditorServices
    private(set) var groups: [EventCalendarGroup]

    /// Nil for an event that does not exist yet.
    private(set) var opened: Opened?
    /// What a new event is written onto, and whether the event it describes may be there already.
    private let base: Base?

    var draft: EventDraft
    var attendeeText = "" {
        didSet { attendeeFailure = nil }
    }
    private var attendeeFailure: String?
    /// The draft without the user's edits.
    private(set) var original: EventDraft
    private(set) var calendarId: Int64?
    private(set) var originalCalendarId: Int64?

    /// The quick editor shows an event for reading first.
    var isEditing: Bool
    private(set) var question: Question?
    private(set) var conflict: EventConflict?
    private(set) var isBusy = false
    /// What went wrong last, for the user.
    private(set) var failure: String? {
        get { attendeeFailure ?? actionFailure }
        set { actionFailure = newValue }
    }
    private var actionFailure: String?
    /// Something that worked, such as a copied link.
    private(set) var notice: String?
    /// The server is thinking about a title.
    private(set) var isWaitingForSummary = false

    @ObservationIgnored private var consent = Consent()
    @ObservationIgnored private var pendingScope = ICalScope.occurrence
    @ObservationIgnored private var work: [Task<Void, Never>] = []
    @ObservationIgnored private var observers: [Task<Void, Never>] = []
    @ObservationIgnored private var nextReminder = 1_000

    /// Called once the editor is done with the event.
    @ObservationIgnored var finished: () -> Void = {}
    /// The user agreed to lose the changes.
    @ObservationIgnored var discarded: () -> Void = {}

    static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    // MARK: - Opening

    /// An event of the mirror. Nil when it, or this date of it, is gone.
    static func existing(
        objectId: Int64, recurrenceID: ICalRecurrenceID, services: EventEditorServices
    ) async throws -> EventEditorModel? {
        guard let record = try await services.store.calendarObject(id: objectId) else { return nil }
        let groups = try await services.calendars()
        return EventEditorModel(record: record, recurrenceID: recurrenceID, groups: groups, services: services)
    }

    init?(
        record: CalendarObjectRecord, recurrenceID: ICalRecurrenceID, groups: [EventCalendarGroup],
        services: EventEditorServices
    ) {
        guard let opened = Self.open(record, at: recurrenceID),
            let draft = EventDraft(opened.component, displayZone: services.clock.timeZone)
        else { return nil }
        self.services = services
        self.groups = groups
        self.opened = opened
        base = nil
        self.draft = draft
        original = draft
        calendarId = record.calendarId
        originalCalendarId = record.calendarId
        isEditing = false
    }

    /// - Parameters:
    ///   - object: its first event is the new one, with every line it has.
    ///   - updates: saving it twice updates the first.
    init?(
        new object: ICalendar, updates: Bool, calendarId: Int64?, groups: [EventCalendarGroup],
        services: EventEditorServices
    ) {
        guard let component = object.events.first?.component,
            let draft = EventDraft(component, displayZone: services.clock.timeZone)
        else { return nil }
        self.services = services
        self.groups = groups
        base = Base(object: object, component: component, read: draft, updates: updates)
        self.draft = draft
        original = draft
        self.calendarId = calendarId
        originalCalendarId = calendarId
        isEditing = true
    }

    /// An event that is only in the editor.
    init(
        draft: EventDraft, messageLink: URL?, calendarId: Int64?, groups: [EventCalendarGroup],
        services: EventEditorServices
    ) {
        self.services = services
        self.groups = groups
        var component = ICalComponent(name: "VEVENT")
        let now = ICalDateTime.utc(services.now())
        component.addProperty(DirectoryProperty(name: "UID", value: UUID().uuidString.lowercased()))
        component.addProperty(now.property("DTSTAMP"))
        component.addProperty(now.property("CREATED"))
        component.addProperty(DirectoryProperty(name: "SEQUENCE", value: "0"))
        if let messageLink {
            component.addProperty(DirectoryProperty(name: "URL", value: messageLink.absoluteString))
        }
        base = Base(object: ICalendar(), component: component)
        self.draft = draft
        original = draft
        self.calendarId = calendarId
        originalCalendarId = calendarId
        isEditing = true
    }

    private static func open(_ record: CalendarObjectRecord, at id: ICalRecurrenceID) -> Opened? {
        guard let object = try? ICalendar.parse(record.ics), let component = object.component(at: id) else {
            return nil
        }
        return Opened(record: record, object: object, id: id, component: component)
    }

    // MARK: - What it is

    var isNew: Bool { opened == nil }
    var hasChanges: Bool { !attendeeText.isEmpty || draft.differs(from: original) || calendarId != originalCalendarId }

    /// The component as it was opened.
    var component: ICalComponent? { opened?.component ?? base?.component }

    var calendar: EventCalendarChoice? { choice(calendarId) }
    var group: EventCalendarGroup? { group(of: calendarId) }

    private func choice(_ id: Int64?) -> EventCalendarChoice? {
        groups.lazy.flatMap(\.calendars).first { $0.id == id }
    }

    private func group(of calendarId: Int64?) -> EventCalendarGroup? {
        groups.first { $0.calendars.contains { $0.id == calendarId } }
    }

    /// The addresses that are "me" in the event's own calendar.
    private var ownAddresses: Set<String> { addresses(in: originalCalendarId) }

    /// Who the user is in a calendar: themselves, or whoever delegated it to them
    /// ([ADR-0225](../../../docs/decisions/0225-in-a-delegated-calendar-the-user-is-its-owner.md)).
    private func addresses(in calendarId: Int64?) -> Set<String> {
        choice(calendarId)?.delegatorAddresses ?? group(of: calendarId)?.addresses ?? []
    }

    /// Whoever invites when nobody does yet. Nil: they have no address, so nobody can be invited.
    var defaultOrganizer: EventOrganizer? {
        guard let group, let calendar else { return nil }
        if calendar.isDelegated { return calendar.delegator }
        return group.ownEmail.map { EventOrganizer(email: $0, name: group.ownName) }
    }

    var isRecurring: Bool {
        guard let opened else { return draft.repetition.isRepeating }
        return opened.object.events.contains { event in
            ["RRULE", "RDATE", "RECURRENCE-ID"].contains { event.component.property($0) != nil }
        }
    }

    /// A date that was already changed on its own.
    var isOverride: Bool { opened?.component.property("RECURRENCE-ID") != nil }

    /// The first date of a series, which stands for all of it.
    private var isFirst: Bool {
        guard let opened, isRecurring, !isOverride else { return false }
        return opened.object.scopes(for: opened.id) == [.series]
    }

    var isCancelled: Bool { draft.status == "CANCELLED" }

    // MARK: - Who may do what

    var canEdit: Bool { isNew || choice(originalCalendarId)?.isWritable == true }

    /// The user's own line, when somebody else organises the event.
    var ownAttendee: CalendarEvent.Person? {
        guard canEdit, isSomebodyElses else { return nil }
        return original.people.first { $0.email.map(ownAddresses.contains) ?? false }
    }

    /// An invitation, or an event of an invitation somebody shared. What the organiser decides cannot
    /// be changed here: they would never hear of it.
    var isSomebodyElses: Bool {
        guard !isNew, !original.attendees.isEmpty, let organizer = original.organizerPerson?.email else { return false }
        if ownAddresses.contains(organizer) { return false }
        guard let calendar = choice(originalCalendarId), calendar.isDelegated else { return true }
        let isInvited = original.people.contains { $0.email.map(ownAddresses.contains) ?? false }
        // While the mirror does not know the delegator's address, only an invitation of the user's own is
        // surely somebody else's.
        guard calendar.delegatorAddresses != nil else { return isInvited }
        // The user can have put a meeting of their own there. Where the delegator is a guest of it, it is
        // the delegator's copy.
        let isTheUsers = group(of: originalCalendarId)?.addresses.contains(organizer) == true
        return isInvited || !isTheUsers
    }

    /// Title, time, repeat, place, visibility.
    var canEditInvitation: Bool { canEdit && !isSomebodyElses }

    /// An occurrence of a series is all-day or not together with all the others.
    var canChangeAllDay: Bool {
        canEditInvitation && (isNew || !isRecurring || (isFirst && !draft.repetition.isRepeating))
    }

    var canChangeRepetition: Bool { canEditInvitation && !isOverride }

    /// A later date of a series cannot leave its calendar alone.
    var canChangeCalendar: Bool { canEdit && (isNew || !isRecurring || isFirst) }

    /// Moving to another login would cancel the event for everybody on it.
    func canMove(to calendar: EventCalendarChoice) -> Bool {
        calendar.isWritable
            && (isNew || original.attendees.isEmpty || group(of: originalCalendarId)?.sessionId == calendar.sessionId)
    }

    /// What saving can be for, in the web client's order. Empty: nothing to save it with.
    var scopes: [ICalScope] {
        guard canEdit else { return [] }
        guard let opened else { return [.occurrence] }
        return Self.order.filter(
            opened.object.scopes(
                for: opened.id, changingRule: draft.repetition != original.repetition, asAttendee: ownAttendee != nil
            ).contains)
    }

    var deletionScopes: [ICalScope] {
        guard canEdit, let opened else { return [] }
        return Self.order.filter(
            opened.object.scopes(for: opened.id, asAttendee: ownAttendee != nil).contains)
    }

    private static let order: [ICalScope] = [.series, .future, .occurrence]

    var canSave: Bool { canEdit && !isBusy && calendar != nil && !scopes.isEmpty && (isNew || hasChanges) }

    // MARK: - Editing

    /// Every change of the time comes through here: the repeat rule follows the event to its new day,
    /// where it is saved with it (ADR-0212).
    func changeTimes(_ edit: (inout ICalEventTimes) -> Void) {
        let old = draft.times
        edit(&draft.times)
        if isNew || isFirst || !isRecurring {
            draft.repetition = draft.repetition.following(from: old, to: draft.times)
        }
    }

    /// The object that defines the zones the event names.
    var zones: ICalendar { opened?.object ?? base?.object ?? ICalendar() }

    func setAllDay(_ isAllDay: Bool) {
        guard canChangeAllDay else { return }
        changeTimes { $0.setAllDay(isAllDay, zone: .init(services.clock.timeZone)) }
        updateDefaultReminder()
    }

    func setCalendar(_ id: Int64) {
        guard id != calendarId, let new = choice(id), canChangeCalendar, canMove(to: new) else { return }
        calendarId = id
        // An organiser chosen for one calendar may not invite from another.
        if original.organizer == nil { draft.organizer = nil }
        updateDefaultReminder()
    }

    /// The default reminder goes along with the calendar and with all-day, as on the web. An
    /// event that exists only has it exchanged, never added or taken away.
    private func updateDefaultReminder() {
        let seconds = draft.times.isAllDay ? calendar?.allDayReminder : calendar?.reminder
        let index = draft.reminders.firstIndex(where: \.isDefault)
        if let seconds {
            guard index != nil || isNew else { return }
            let new = EventAlarm(id: newReminderId(), seconds: seconds, isDefault: true)
            guard index.map({ draft.reminders[$0].secondsFromStart != seconds }) ?? true else { return }
            if let index { draft.reminders[index] = new } else { draft.reminders.append(new) }
        } else if isNew, let index {
            draft.reminders.remove(at: index)
        }
    }

    private func newReminderId() -> Int {
        nextReminder += 1
        return nextReminder
    }

    /// The suggestions that are not among the reminders already.
    var reminderSuggestions: [Int] {
        let present = Set(draft.reminders.compactMap(\.secondsFromStart))
        return EventAlarm.suggestions(isAllDay: draft.times.isAllDay).filter { !present.contains($0) }
    }

    func addReminder(seconds: Int) {
        draft.reminders.append(EventAlarm(id: newReminderId(), seconds: seconds))
    }

    func suggestion(_ seconds: Int) -> EventAlarm { EventAlarm(id: 0, seconds: seconds) }

    /// A title and a description from elsewhere, where the user has not written their own. They are no
    /// change of the user's: closing does not ask about them.
    func suggest(title: String?, notes: String?) {
        if let title, !title.isEmpty, draft.title == original.title {
            draft.title = title
            original.title = title
        }
        if let notes, !notes.isEmpty, draft.notes == original.notes {
            draft.notes = notes
            original.notes = notes
        }
    }

    func setWaitingForSummary(_ isWaiting: Bool) { isWaitingForSummary = isWaiting }

    // MARK: - Who hears of it

    /// Everybody who gets an email when this is saved, and whether they have to answer again.
    var audience: (people: [CalendarEvent.Person], isAskedAgain: Bool)? {
        guard !isSomebodyElses else { return nil }
        let others = draft.others(than: ownAddresses.union(addresses(in: calendarId)))
        guard !others.isEmpty else { return nil }
        if isNew { return (others, false) }
        let isMoved =
            !draft.times.isSameTime(as: original.times) || draft.repetition != original.repetition
        // What the server tells people about (ADR-0172).
        let isTold =
            isMoved || draft.title != original.title || draft.location != original.location
            || draft.notes != original.notes || draft.status != original.status
            || draft.attendees != original.attendees
        return isTold ? (others, isMoved) : nil
    }

    /// Who hears of a deletion: everybody, or the organiser.
    var deletionAudience: [CalendarEvent.Person] {
        if isSomebodyElses { return ownAttendee == nil ? [] : [original.organizerPerson].compactMap(\.self) }
        return original.others(than: ownAddresses)
    }

    // MARK: - Asking

    /// True when the editor can go. Otherwise it asks, and calls ``discarded`` after a yes.
    func mayClose() -> Bool {
        guard hasChanges else { return true }
        isEditing = true
        question = .discard
        return false
    }

    func goOn() {
        question = nil
        conflict = nil
        consent = Consent()
        failure = nil
    }

    func discard() {
        question = nil
        discarded()
    }

    /// What `⌘↩` does: saves, or asks which dates where there is a choice.
    func saveOrAsk() {
        guard canSave else { return }
        let scopes = scopes
        if scopes.count == 1, let only = scopes.first {
            run { await $0.save(only) }
        } else {
            question = .scope
        }
    }

    func askToDelete(_ scope: ICalScope) {
        guard deletionScopes.contains(scope) else { return }
        question = .delete(scope)
    }

    func askToDelete() {
        // The smallest thing it can mean; the question names it.
        if let scope = deletionScopes.last { question = .delete(scope) }
    }

    /// The work of a button. One at a time: a second click on Save is not a second event.
    func run(_ work: @escaping (EventEditorModel) async -> Void) {
        guard !isBusy else { return }
        self.work.append(Task { await work(self) })
    }

    /// Waits for what was started. For tests.
    func settle() async {
        while !work.isEmpty { await work.removeFirst().value }
    }

    // MARK: - Saving

    func agreeToSeriesTime() async {
        consent.seriesTime = true
        await save(pendingScope)
    }

    func answerAccess(share: Bool) async {
        consent.sharing = share
        await save(pendingScope)
    }

    func save(_ scope: ICalScope) async {
        guard canSave, scopes.contains(scope) else { return }
        pendingScope = scope
        question = nil
        failure = nil
        if let problem = resolveTypedAttendees() {
            attendeeFailure = problem
            Announcer.announce(problem, urgent: true)
            return
        }
        if scope == .series, isRecurring, !isFirst, !isNew, !consent.seriesTime,
            !draft.times.isSameTime(as: original.times)
        {
            question = .seriesTime
            return
        }
        let unshared = draft.attachments.filter { file in
            file.fileId != nil && !file.isShared && !original.attachments.contains(file)
        }
        let others = draft.others(than: ownAddresses.union(addresses(in: calendarId)))
        if !unshared.isEmpty, !others.isEmpty, consent.sharing == nil {
            question = .access(files: unshared.compactMap(\.name), people: others.map(\.displayName))
            return
        }
        isBusy = true
        defer { isBusy = false }
        do {
            if consent.sharing == true, !others.isEmpty { try await share(unshared) }
            if let opened { try await update(opened, scope: scope) } else { try await create() }
            bringPeopleIntoConversation()
            finished()
        } catch CalendarWriteError.changedSinceOpened {
            await showNewerVersion()
        } catch CalendarWriteError.noSuchObject {
            conflict = EventConflict(kind: .deleted, mine: draft, theirs: nil)
        } catch let error as FilesActionError {
            consent.sharing = nil
            failure = error.message
        } catch {
            Self.logger.error("saving an event failed: \(String(describing: type(of: error)), privacy: .public)")
            failure = Self.sentence(for: error)
        }
    }

    private func create() async throws {
        guard let base, let calendar, let writer = services.writer(calendar.sessionId) else { throw Failure.noQueue }
        var component = base.component
        var draft = draft
        inviteFromOwnAddress(&draft)
        draft.write(to: &component, replacing: base.read, displayZone: services.clock.timeZone)
        useMessageLinkForOthers(&component, draft: draft)
        var object = base.object
        if let index = object.root.components.firstIndex(of: base.component) {
            object.root.components[index] = component
        } else {
            object.root.components.append(component)
        }
        object.addMissingTimeZones()
        try await writer.create(object, in: calendar.id, replacingSameUID: base.updates)
    }

    private func update(_ opened: Opened, scope: ICalScope) async throws {
        guard let source = choice(originalCalendarId), let writer = services.writer(source.sessionId) else {
            throw Failure.noQueue
        }
        var component = opened.component
        var draft = draft
        if scope == .future, draft.repetition == original.repetition {
            draft.repetition = draft.repetition.following(from: original.times, to: draft.times)
        }
        inviteFromOwnAddress(&draft)
        draft.write(to: &component, replacing: original, displayZone: services.clock.timeZone)
        let edit = try opened.object.changing(opened.id, to: component, scope: scope, timestamp: services.now())
        if case .updated(let object) = edit, object == opened.object {
            // Only the calendar is another one.
        } else {
            try await writer.save(edit.addingMissingTimeZones(), to: opened.record)
        }
        guard let calendarId, calendarId != originalCalendarId else { return }
        do {
            try await writer.move(opened.record, to: calendarId)
        } catch {
            // The rest is saved: go on from there, with the move still to do.
            await reload(keepingEdits: false)
            self.calendarId = calendarId
            throw error
        }
    }

    /// An event with attendees needs somebody who invites them, and the server only sends for the
    /// owner of the calendar, and for somebody it is shared with.
    private func inviteFromOwnAddress(_ draft: inout EventDraft) {
        guard !isSomebodyElses else { return }
        if draft.attendees.isEmpty {
            draft.organizer = nil
        } else if draft.organizer == nil {
            draft.organizer = defaultOrganizer?.line
        }
    }

    /// The attendees of an event with a Talk conversation join it when the event is saved, as on the web.
    private func bringPeopleIntoConversation() {
        guard !isSomebodyElses, let group, group.features.contains(.talk), let server = group.server,
            let token = EventConversation.token(of: draft, on: server), let calls = services.scheduling(group.sessionId)
        else { return }
        let addresses = draft.guestAddresses
        Task { await calls.addParticipants(addresses, to: token) }
    }

    /// `ncmail:` opens the message in this app. Others get the web's link (ADR-0148).
    private func useMessageLinkForOthers(_ component: inout ICalComponent, draft: EventDraft) {
        guard !draft.attendees.isEmpty, let link = component.text("URL"), let server = group?.server,
            let web = EventMessageLink.web(for: link, server: server)
        else { return }
        component.setProperty("URL", to: web.absoluteString)
    }

    // MARK: - Two versions

    private func showNewerVersion() async {
        guard let opened, let record = try? await services.store.calendarObject(id: opened.record.id) else {
            conflict = EventConflict(kind: .deleted, mine: draft, theirs: nil)
            return
        }
        guard let newer = Self.open(record, at: opened.id),
            let theirs = EventDraft(newer.component, displayZone: services.clock.timeZone)
        else {
            // The event is there, and this date of it is not.
            conflict = EventConflict(kind: .deleted, mine: draft, theirs: nil)
            return
        }
        conflict = EventConflict(kind: .changed, mine: draft, theirs: theirs)
    }

    /// Puts the user's edits onto the version the calendar has now, and saves that.
    func keepMine() async {
        guard let conflict else { return }
        self.conflict = nil
        switch conflict.kind {
        case .waiting(let id, let loginId):
            await resolve(id, loginId: loginId, keeping: .mine)
        case .deleted:
            await createAgain()
        case .changed:
            let mine = draft.rebased(from: original, onto: conflict.theirs ?? draft)
            await reload(keepingEdits: false)
            draft = mine
            isEditing = true
            await save(pendingScope)
        }
    }

    /// Gives the user's edits up for the version the calendar has.
    func useTheirs() async {
        guard let conflict else { return }
        self.conflict = nil
        switch conflict.kind {
        case .waiting(let id, let loginId): await resolve(id, loginId: loginId, keeping: .theirs)
        case .deleted:
            draft = original
            finished()
        case .changed:
            await reload(keepingEdits: false)
            isEditing = false
        }
    }

    private func createAgain() async {
        guard let opened, let calendar, let writer = services.writer(calendar.sessionId) else { return }
        isBusy = true
        defer { isBusy = false }
        var component = opened.component
        draft.write(to: &component, replacing: original, displayZone: services.clock.timeZone)
        var object = opened.object.duplicate(of: component, timestamp: services.now())
        object.addMissingTimeZones()
        do {
            try await writer.create(object, in: calendar.id)
            finished()
        } catch {
            failure = Self.sentence(for: error)
        }
    }

    private func resolve(_ id: Int64, loginId: Int64, keeping choice: CalendarConflict.Choice) async {
        guard let sessionId = groups.first(where: { $0.loginId == loginId })?.sessionId,
            let writer = services.writer(sessionId)
        else {
            failure = Self.sentence(for: Failure.noQueue)
            return
        }
        do {
            try await writer.resolve(id, loginId: loginId, keeping: choice)
            finished()
        } catch {
            failure = Self.sentence(for: error)
        }
    }

    /// Follows the event while it is open: a newer version is shown unless the user is changing it,
    /// and a change that waits for a decision is offered.
    func follow() {
        guard let opened, let loginId = group(of: originalCalendarId)?.loginId else { return }
        let store = services.store
        if let uid = opened.record.uid {
            observe { [weak self] in
                for try await row in store.observeCalendarObject(uid: uid, loginId: loginId) {
                    guard let self else { return }
                    guard let row, row.id == self.opened?.record.id, row.ics != self.opened?.record.ics,
                        !hasChanges, !isBusy
                    else { continue }
                    show(row)
                }
            }
        }
        observe { [weak self] in
            for try await rows in store.observePendingOperations(loginId: loginId) {
                guard let self else { return }
                offer(CalendarConflict.all(in: rows), loginId: loginId)
            }
        }
    }

    /// Something that goes on for as long as the event is open.
    func observe(_ work: @escaping () async throws -> Void) {
        observers.append(
            Task {
                do { try await work() } catch {
                    let kind = String(describing: type(of: error))
                    Self.logger.error("an open event is not followed any more: \(kind, privacy: .public)")
                }
            })
    }

    func stop() {
        observers.forEach { $0.cancel() }
        observers = []
    }

    private func offer(_ conflicts: [CalendarConflict], loginId: Int64) {
        guard let opened else { return }
        let mine = conflicts.first { $0.href == opened.record.href && $0.calendarId == opened.record.calendarId }
        guard let mine else {
            if case .waiting = conflict?.kind { conflict = nil }
            return
        }
        guard conflict == nil, !hasChanges else { return }
        func draft(_ object: ICalendar?) -> EventDraft? {
            (object?.component(at: opened.id) ?? object?.events.first?.component).flatMap {
                EventDraft($0, displayZone: services.clock.timeZone)
            }
        }
        conflict = EventConflict(
            kind: .waiting(mine.id, loginId: loginId), reason: mine.reason, mine: draft(mine.mine),
            theirs: draft(mine.theirs))
    }

    private func reload(keepingEdits: Bool) async {
        guard let id = opened?.record.id, let record = try? await services.store.calendarObject(id: id) else { return }
        show(record, keepingEdits: keepingEdits)
    }

    private func show(_ record: CalendarObjectRecord, keepingEdits: Bool = false) {
        guard let current = opened, let new = Self.open(record, at: current.id),
            let read = EventDraft(new.component, displayZone: services.clock.timeZone)
        else { return }
        let mine = keepingEdits ? draft.rebased(from: original, onto: read) : read
        opened = new
        original = read
        draft = mine
        calendarId = record.calendarId
        originalCalendarId = record.calendarId
    }

    // MARK: - Deleting, answering

    func delete(_ scope: ICalScope) async {
        guard let opened, deletionScopes.contains(scope), let source = choice(originalCalendarId),
            let writer = services.writer(source.sessionId)
        else {
            failure = Self.sentence(for: Failure.noQueue)
            return
        }
        question = nil
        isBusy = true
        defer { isBusy = false }
        do {
            let edit = try opened.object.deleting(opened.id, scope: scope, timestamp: services.now())
            try await writer.save(edit, to: opened.record)
            finished()
        } catch CalendarWriteError.noSuchObject {
            finished()
        } catch CalendarWriteError.changedSinceOpened {
            await showNewerVersion()
        } catch {
            failure = Self.sentence(for: error)
        }
    }

    /// The user's answer: for this date where it is one of its own, else for the series, as on the web.
    func answer(_ answer: ICalPartstat) async {
        guard !hasChanges, let opened, let email = ownAttendee?.email, let source = choice(originalCalendarId),
            let writer = services.writer(source.sessionId)
        else { return }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        do {
            if isOverride {
                var event = ICalEvent(component: opened.component)
                event.setParticipation(of: email, to: answer)
                let edit = try opened.object.changing(
                    opened.id, to: event.component, scope: .occurrence, timestamp: services.now())
                try await writer.save(edit, to: opened.record)
            } else {
                try await writer.answer(opened.record, as: answer, addresses: ownAddresses)
            }
            await reload(keepingEdits: true)
        } catch {
            failure = Self.sentence(for: error)
        }
    }

    // MARK: - The rest of the menu

    /// The web client's link. It names one date only where there are several.
    var link: URL? {
        guard let opened, let group = group(of: originalCalendarId), group.hasEventLinks, let server = group.server,
            let uid = opened.record.uid
        else { return nil }
        var url = server.appending(path: "index.php/apps/calendar/object").appending(component: uid)
        if isRecurring, let time = opened.id.unixTime { url.append(component: String(time)) }
        return url
    }

    /// The whole event, every date of it.
    var export: (name: String, data: Data)? {
        guard let opened else { return nil }
        let title = opened.record.summary ?? ""
        let name = title.isEmpty ? String(localized: "Event") : title
        return (MessageViewModel.sanitisedFileName(name + ".ics"), Data(opened.record.ics.utf8))
    }

    /// The message the event was made from.
    var messageLink: SystemLink? {
        let hosts = Set(groups.compactMap { $0.server?.host(percentEncoded: false)?.lowercased() })
        return component.flatMap { EventMessageLink.messageId(in: $0, ownHosts: hosts) }.map { .openMessageId($0) }
    }

    /// A new event like this one, in the same calendar or the first that can be written.
    func duplicate() -> EventEditorModel? {
        guard let opened else { return nil }
        let object = opened.object.duplicate(of: opened.component, timestamp: services.now())
        let writable = groups.flatMap(\.calendars).filter(\.isWritable)
        let target = writable.first { $0.id == originalCalendarId } ?? writable.first
        return EventEditorModel(new: object, updates: false, calendarId: target?.id, groups: groups, services: services)
    }

    func say(_ text: String) { notice = text }

    // MARK: - Attachments

    var canAttach: Bool { canEdit && !services.isOffline() && files != nil }

    private var files: FilesListingSync? { group.flatMap { services.files($0.sessionId) } }

    func attach(_ entries: [FilesEntry]) {
        failure = nil
        for entry in entries where !entry.isFolder {
            guard let server = group?.server, let fileId = entry.fileId else { continue }
            guard !draft.attachments.contains(where: { $0.path == entry.path }) else {
                failure = String(localized: "“\(entry.name)” is attached already.")
                continue
            }
            draft.attachments.append(
                ICalAttachment(
                    path: entry.path, link: server.appending(path: "index.php/f/\(fileId)").absoluteString,
                    type: entry.mime, fileId: fileId, hasPreview: entry.hasPreview ?? false))
        }
    }

    /// Uploads files of this Mac and attaches them.
    func upload(_ urls: [URL]) async {
        guard let files, let loginId = group?.loginId else {
            failure = FilesActionError.unavailable.message
            return
        }
        isBusy = true
        defer { isBusy = false }
        failure = nil
        let folder = services.preferences().attachmentsFolder
        for url in urls {
            // Only files from outside the sandbox need it, and only those say yes.
            let isScoped = url.startAccessingSecurityScopedResource()
            defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
            let outcome = await files.upload(url, toFolder: folder)
            guard outcome.isSuccess,
                let row = try? await services.store.serverResult(
                    kind: FilesListingSync.uploadKind, key: FilesListingSync.uploadKey(of: url, toFolder: folder),
                    loginId: loginId),
                let entry = FilesListingSync.uploadedEntry(in: row)
            else {
                failure = String(localized: "“\(url.lastPathComponent)” could not be uploaded.")
                return
            }
            attach([entry])
        }
    }

    /// Makes a public link for each file, as the web client does.
    private func share(_ unshared: [ICalAttachment]) async throws {
        guard let files, let loginId = group?.loginId else { throw FilesActionError.unavailable }
        for file in unshared {
            guard let path = file.path, let index = draft.attachments.firstIndex(of: file) else { continue }
            let entry = FilesEntry(path: path, name: file.name ?? path, isFolder: false)
            switch await FilesActions.shareLink(for: entry, sync: files, store: services.store, loginId: loginId) {
            case .success(let url): draft.attachments[index].share(link: url.absoluteString)
            case .failure(let error): throw error
            }
        }
    }

    // MARK: - Failures

    enum Failure: Error { case noQueue }

    private static func sentence(for error: any Error) -> String {
        switch error {
        case Failure.noQueue: String(localized: "Calendar changes need the account to be signed in.")
        case CalendarWriteError.readOnly: String(localized: "That calendar is read-only.")
        case CalendarWriteError.hasAttendees:
            String(localized: "An event with attendees cannot move to another account.")
        case CalendarWriteError.noSuchCalendar: String(localized: "That calendar does not exist any more.")
        case CalendarWriteError.unsupportedComponent: String(localized: "That calendar does not take events.")
        case CalendarWriteError.notInvited: String(localized: "You are not on the list of attendees.")
        default: String(localized: "The event could not be saved.")
        }
    }
}
