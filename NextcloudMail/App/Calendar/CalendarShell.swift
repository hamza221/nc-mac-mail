// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// Shows or hides a calendar, here and in the web client (`oc:calendar-enabled`).
///
/// The calendar list writes through this and nothing else. The change comes back as a row the
/// list observes, so an implementation returns once the change is in the mirror and queued, and
/// throws when nothing was.
nonisolated protocol CalendarVisibilityWriting: Sendable {
    func setShown(_ isShown: Bool, calendar: CalendarInfo, sessionId: String) async throws
}

/// Everything about the calendar that is not one window's: which calendars there are, today,
/// where the agenda panel is, and the state the main window's full view keeps while mail shows.
@MainActor
@Observable
final class CalendarShell {
    let catalog: CalendarCatalog
    let clock: CalendarClock
    let focus: AgendaFocus
    /// The main window's full view.
    let view: CalendarViewState
    let commands = CalendarCommandCenter()
    @ObservationIgnored let expander = CalendarExpander()
    /// What the user chose, and the web client's defaults until then. ``change(_:)`` changes it.
    private(set) var preferences = CalendarPreferences()
    /// How every calendar is drawn. Setting it lasts until the app quits.
    var display: CalendarDisplay {
        get { preferences.display }
        set { preferences.display = newValue }
    }
    @ObservationIgnored let features: CalendarFeatures
    @ObservationIgnored let tasks: UnscheduledTasks
    /// What dragging changed, for `⌘Z`.
    @ObservationIgnored private(set) lazy var history = CalendarHistory(
        store: store, writer: { [weak self] in self?.writer(for: $0) }, zone: { [clock] in clock.timeZone },
        stackChanged: { [commands] in commands.refreshMenus() })
    /// Making, sharing and deleting calendars.
    @ObservationIgnored private(set) lazy var management = CalendarManagementCenter(shell: self)
    @ObservationIgnored private(set) lazy var conflicts = CalendarConflicts(store: store) { [weak self] loginId in
        guard let self else { return nil }
        return catalog.logins.first { $0.calendars.contains { $0.loginId == loginId } }.flatMap { self.writer($0.id) }
    }

    /// Whether the agenda panel is open. It shows only while there are calendars and mail is on
    /// screen.
    private(set) var isAgendaOpen = false
    private(set) var agendaWidth = AgendaPlacement.defaultWidth

    /// The one switch for the calendar in mail (ADR-0219). Settings has it; the full view does not
    /// depend on it.
    private(set) var showsCalendarInMail = true
    /// Whether mail says anything about the calendar: the panel, the chip, overlaps, meetings.
    var isInMail: Bool { showsCalendarInMail && catalog.hasCalendars }

    /// Nil until something can write it, and then the calendar list has no checkboxes. Set in
    /// `AppSession.connectCalendar()`.
    var visibility: (any CalendarVisibilityWriting)?

    /// Nil until there is an editor, and then nothing offers to open one.
    var editor: (any EventEditing)?

    /// Appointments and meeting proposals. Nil until there is something to run them, and then nothing
    /// offers them.
    var booking: BookingCenter?

    /// The autoresponder the user asked for from an event, until its form is open.
    var autoresponder: AutoresponderRequest?

    /// Queues a login's calendar edits, by ``CalendarLogin/id``. Nil when that login is not
    /// running. Set in `AppSession.connectCalendar()`.
    @ObservationIgnored var writer: @MainActor (_ sessionId: String) -> CalendarWriter? = { _ in nil }

    let store: MailStore

    /// Choices are written in the order they were made.
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var isLoading = false

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    private enum MetaKey {
        static let agendaOpen = "agenda.isOpen"
        static let agendaWidth = "agenda.width"
        static let inMail = "calendar.inMail"
        static let view = "calendar.view"
    }

    init(store: MailStore, clock: CalendarClock = CalendarClock()) {
        self.store = store
        self.clock = clock
        catalog = CalendarCatalog(store: store)
        features = CalendarFeatures(store: store)
        tasks = UnscheduledTasks(store: store, catalog: catalog, expander: expander)
        focus = AgendaFocus(clock: clock)
        view = CalendarViewState(clock: clock)
        view.modeDidChange = { [weak self] in self?.keep($0) }
    }

    /// Reads what the last launch left. The day is not kept: a calendar that opens on last week
    /// is wrong more often than right.
    func load() async {
        isLoading = true
        defer { isLoading = false }
        var values: [CalendarSetting: String] = [:]
        for setting in preferences.values.keys { values[setting] = await value(CalendarPreferences.metaKey(setting)) }
        preferences = CalendarPreferences(values)
        clock.setZone(preferences.timeZone)
        isAgendaOpen = await value(MetaKey.agendaOpen) == "1"
        showsCalendarInMail = await value(MetaKey.inMail) != "0"
        if let width = await value(MetaKey.agendaWidth).flatMap(Double.init) {
            agendaWidth = AgendaPlacement.width(width)
        }
        if let mode = await value(MetaKey.view).flatMap(CalendarGridMode.init(rawValue:)) { view.show(mode) }
    }

    // MARK: - What the user chooses

    /// Changes what the user chose, on every surface at once, and has the web client follow. Only what
    /// is different is sent, so nothing here ever resets a choice made on the web.
    func change(_ edit: (inout CalendarPreferences) -> Void) {
        let old = preferences.values
        edit(&preferences)
        clock.setZone(preferences.timeZone)
        for (setting, value) in preferences.values where old[setting] != value {
            save(setting, value, keeping: (CalendarPreferences.metaKey(setting), value))
        }
    }

    /// Keeps a setting on this Mac and queues it for every login whose server has the Calendar app.
    ///
    /// - Parameter copy: this Mac's key and value, which are not always the server's.
    func save(_ setting: CalendarSetting, _ value: String, keeping copy: (key: String, value: String)) {
        let logins = webLogins
        let writer = catalog.logins.lazy.compactMap { [writer] in writer($0.id) }.first
        saving = Task { [store, saving] in
            await saving?.value
            do {
                try await (writer ?? MutationQueue(store: store).calendar)
                    .save(setting, value, keeping: copy, loginIds: logins)
            } catch {
                Self.logger.error("a calendar choice was not kept: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Returns when every choice made so far is in the database.
    func settleChoices() async { await saving?.value }

    /// The logins whose web client can follow.
    var webLogins: [Int64] {
        catalog.logins.compactMap { $0.calendars.first?.loginId }.filter { features.has(.savedSettings, loginId: $0) }
    }

    private func keep(_ mode: CalendarGridMode) {
        guard !isLoading else { return }
        if let name = mode.savedName {
            save(.view, name, keeping: (MetaKey.view, mode.rawValue))
        } else {
            persist(mode.rawValue, MetaKey.view)
        }
    }

    /// The Calendar button: opens the full view on the panel's day, or goes back to mail.
    func toggleCalendar(_ navigation: NavigationState) {
        if !navigation.isShowingCalendar { view.show(focus.day) }
        navigation.setShowingCalendar(!navigation.isShowingCalendar)
    }

    /// A calendar window on the day that is on screen: the calendar's in front, else the panel's.
    func newWindow() -> CalendarWindowRequest {
        let front = commands.calendar
        return CalendarWindowRequest(day: front.map { clock.day(of: $0.anchor) } ?? focus.day, mode: front?.mode)
    }

    /// What a calendar's checkbox does. Nil while nothing can write it, and then there is none.
    func visibilityChange(
        of calendar: CalendarInfo, sessionId: String, failed: @escaping @MainActor () -> Void
    ) -> (@MainActor (Bool) -> Void)? {
        guard let visibility else { return nil }
        return { isShown in
            Task {
                do {
                    try await visibility.setShown(isShown, calendar: calendar, sessionId: sessionId)
                } catch {
                    Self.logger.error("showing a calendar failed: \(String(describing: error), privacy: .private)")
                    failed()
                }
            }
        }
    }

    /// What queues an edit of something in this calendar.
    func writer(for calendar: CalendarInfo) -> CalendarWriter? {
        catalog.logins.first { $0.calendars.contains { $0.id == calendar.id } }.flatMap { writer($0.id) }
    }

    func setAgendaOpen(_ isOpen: Bool) {
        guard isOpen != isAgendaOpen else { return }
        isAgendaOpen = isOpen
        persist(isOpen ? "1" : "0", MetaKey.agendaOpen)
    }

    func setShowsCalendarInMail(_ shows: Bool) {
        guard shows != showsCalendarInMail else { return }
        showsCalendarInMail = shows
        persist(shows ? "1" : "0", MetaKey.inMail)
    }

    /// Opens the panel on something the user clicked in mail.
    func showInAgenda(_ time: DateInterval, isAllDay: Bool) {
        focus.pick(clock.day(of: time.start), time: isAllDay ? nil : time)
        setAgendaOpen(true)
    }

    /// While its edge is dragged. ``saveAgendaWidth()`` ends the drag.
    func resizeAgenda(to width: Double) { agendaWidth = AgendaPlacement.width(width) }

    func saveAgendaWidth() { persist(String(agendaWidth), MetaKey.agendaWidth) }

    func makeSource() -> CalendarEventsSource { CalendarEventsSource(store: store, expander: expander) }
    func makeSearch() -> EventSearch { EventSearch(store: store, expander: expander) }

    /// An event found from mail: the calendar opens on it.
    func reveal(_ hit: CalendarEventHit, in navigation: NavigationState) {
        view.searchText = ""
        view.reveal(hit)
        navigation.setShowingCalendar(true)
    }

    /// What was typed in mail's search, in the calendar's.
    func search(_ text: String, in navigation: NavigationState) {
        view.searchText = text
        navigation.setShowingCalendar(true)
    }

    // MARK: - Other apps' pages

    /// Opens a task in the Tasks app. Nil for an event, a Deck card, and where there is no Tasks app.
    func taskPage(of entry: CalendarEventEntry, open: @escaping @MainActor (URL) -> Void) -> (@MainActor () -> Void)? {
        guard entry.isTask, !entry.calendar.isDeck, features.has(.openInTasks, loginId: entry.calendar.loginId) else {
            return nil
        }
        return page(of: entry, CalendarWebLinks.task, open: open)
    }

    /// What a summary offers to open in the browser.
    func links(
        for entry: CalendarEventEntry, open: @escaping @MainActor (URL) -> Void
    ) -> [CalendarEventSummary.Link] {
        if entry.calendar.isDeck {
            guard features.has(.openInDeck, loginId: entry.calendar.loginId) else { return [] }
            return [
                .init(
                    title: String(localized: "Open in Deck"),
                    open: page(of: entry, CalendarWebLinks.deckCard, open: open)),
                .init(
                    title: String(localized: "Show Board"),
                    open: page(of: entry, CalendarWebLinks.deckBoard, open: open)),
            ]
        }
        return taskPage(of: entry, open: open).map { [.init(title: String(localized: "Open in Tasks"), open: $0)] }
            ?? []
    }

    /// The address is made from the object's path, which only the row has.
    private func page(
        of entry: CalendarEventEntry, _ address: @escaping @Sendable (String, URL) -> URL?,
        open: @escaping @MainActor (URL) -> Void
    ) -> @MainActor () -> Void {
        let server = catalog.logins.first { $0.calendars.contains { $0.id == entry.calendar.id } }?.server
        return { [store] in
            Task {
                guard let server, let object = try? await store.calendarObject(id: entry.event.objectId),
                    let calendar = try? await store.calendar(id: object.calendarId)
                else { return }
                // The board is in the calendar's address, and a path may be relative to it.
                let path = object.href.contains("/") ? object.href : calendar.url + object.href
                guard let url = address(path, server) else { return }
                open(url)
            }
        }
    }

    private func value(_ key: String) async -> String? { try? await store.metaValue(forKey: key) }

    private func persist(_ value: String, _ key: String) {
        Task { [store] in try? await store.setMetaValue(value, forKey: key) }
    }
}
