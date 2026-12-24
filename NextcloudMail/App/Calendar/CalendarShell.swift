// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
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

    /// Queues a login's calendar edits, by ``CalendarLogin/id``. Nil when that login is not
    /// running. Set in `AppSession.connectCalendar()`.
    @ObservationIgnored var writer: @MainActor (_ sessionId: String) -> CalendarWriter? = { _ in nil }

    let store: MailStore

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
        focus = AgendaFocus(clock: clock)
        view = CalendarViewState(clock: clock)
        view.modeDidChange = { [weak self] in self?.persist($0.rawValue, MetaKey.view) }
    }

    /// Reads what the last launch left. The day is not kept: a calendar that opens on last week
    /// is wrong more often than right.
    func load() async {
        isAgendaOpen = await value(MetaKey.agendaOpen) == "1"
        showsCalendarInMail = await value(MetaKey.inMail) != "0"
        if let width = await value(MetaKey.agendaWidth).flatMap(Double.init) {
            agendaWidth = AgendaPlacement.width(width)
        }
        if let mode = await value(MetaKey.view).flatMap(CalendarGridMode.init(rawValue:)) { view.show(mode) }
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

    /// Opens the panel on a day the user clicked in mail.
    func showInAgenda(_ date: Date) {
        focus.pick(clock.day(of: date))
        setAgendaOpen(true)
    }

    /// While its edge is dragged. ``saveAgendaWidth()`` ends the drag.
    func resizeAgenda(to width: Double) { agendaWidth = AgendaPlacement.width(width) }

    func saveAgendaWidth() { persist(String(agendaWidth), MetaKey.agendaWidth) }

    func makeSource() -> CalendarEventsSource { CalendarEventsSource(store: store, expander: expander) }

    private func value(_ key: String) async -> String? { try? await store.metaValue(forKey: key) }

    private func persist(_ value: String, _ key: String) {
        Task { [store] in try? await store.setMetaValue(value, forKey: key) }
    }
}
