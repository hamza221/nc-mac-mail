// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// Where the quick editor is, and with it the window of the full one.
nonisolated enum EventEditorPlace: Hashable, Sendable {
    /// In the agenda panel, above the day.
    case panel
    /// A popover on an event of the panel's day.
    case agenda
    /// A popover in a full calendar, named by its ``CalendarViewState``.
    case calendar(ObjectIdentifier)
}

/// The one event editor of the app: which event is open, where, and in which size
/// ([ADR-0213](../../../docs/decisions/0213-one-editor-session-that-outlives-its-view.md)).
///
/// The event being edited lives here and not in a view, so closing the panel or a calendar window
/// loses nothing. Opening another event asks about unsaved changes first.
@MainActor
@Observable
final class EventEditorCenter: EventEditing {
    enum Size { case quick, full }

    struct Session: Identifiable {
        let model: EventEditorModel
        var place: EventEditorPlace
        var size: Size

        @MainActor var id: UUID { model.id }
    }

    private(set) var session: Session? {
        didSet { if oldValue?.id != session?.id { shell?.commands.refreshMenus() } }
    }
    /// Goes straight to all details. The web client has the same setting, and follows.
    private(set) var skipsQuickEditor = false
    /// The event somebody asked for is not there any more.
    var isMissing = false

    let services: EventEditorServices
    @ObservationIgnored private(set) weak var shell: CalendarShell?
    /// Whether the main window shows the full calendar.
    @ObservationIgnored private let isShowingCalendar: () -> Bool
    /// What waits for the answer about unsaved changes.
    @ObservationIgnored private var next: (() -> Void)?
    /// The last request; an earlier one that is still being read is dropped.
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// An event is being read, and takes the place of the one that just closed.
    @ObservationIgnored private(set) var isOpening = false

    static let skipsQuickEditorKey = "calendar.skipsQuickEditor"
    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(shell: CalendarShell, services: EventEditorServices, isShowingCalendar: @escaping () -> Bool) {
        self.shell = shell
        self.services = services
        self.isShowingCalendar = isShowingCalendar
    }

    /// Reads what the last launch left.
    func load() async {
        skipsQuickEditor = (try? await services.store.metaValue(forKey: Self.skipsQuickEditorKey)) ?? nil == "1"
    }

    func setSkipsQuickEditor(_ skips: Bool) {
        guard skips != skipsQuickEditor else { return }
        skipsQuickEditor = skips
        shell?.save(.skipPopover, skips ? "yes" : "no", keeping: (Self.skipsQuickEditorKey, skips ? "1" : "0"))
    }

    // MARK: - Opening

    func open(_ request: EventEditorRequest, at place: EventEditorPlace?) {
        if case .existing(let objectId, let id) = request, let session, let opened = session.model.opened,
            opened.record.id == objectId, opened.id == id
        {
            // It is open already. A click on the event brings it here, unless it is being changed.
            if let place, session.size == .quick, !session.model.hasChanges { self.session?.place = place }
            return
        }
        replace { [weak self] in
            guard let self else { return }
            opening?.cancel()
            isOpening = true
            opening = Task {
                await self.read(request, at: place)
                if !Task.isCancelled { self.isOpening = false }
            }
        }
    }

    /// Runs `action` once the open event may go.
    private func replace(_ action: @escaping () -> Void) {
        guard let model = session?.model, !model.mayClose() else {
            close()
            action()
            return
        }
        next = action
    }

    private func read(_ request: EventEditorRequest, at place: EventEditorPlace?) async {
        do {
            let model: EventEditorModel? =
                switch request {
                case .existing(let objectId, let id):
                    try await .existing(objectId: objectId, recurrenceID: id, services: services)
                case .new(let seed):
                    try await .new(seed, day: day(for: place), services: services)
                }
            guard !Task.isCancelled else { return }
            guard let model else {
                isMissing = true
                return
            }
            show(model, at: place ?? self.place(for: model))
        } catch {
            Self.logger.error("opening an event failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Waits for a request to be read. For tests.
    func settle() async { await opening?.value }

    private func show(_ model: EventEditorModel, at place: EventEditorPlace) {
        model.finished = { [weak self, weak model] in
            guard let self, let model, session?.id == model.id else { return }
            close()
        }
        model.discarded = { [weak self] in
            guard let self else { return }
            let next = next
            close()
            next?()
        }
        let size: Size = skipsQuickEditor && (model.isNew || model.canEdit) ? .full : .quick
        if size == .full { model.isEditing = true }
        session = Session(model: model, place: place, size: size)
        if place == .panel, size == .quick { shell?.setAgendaOpen(true) }
        model.follow()
    }

    private func close() {
        session?.model.stop()
        session = nil
        next = nil
    }

    /// The full calendar in front, else the main window's, else beside the message.
    private func place(for model: EventEditorModel) -> EventEditorPlace {
        guard let shell else { return .panel }
        let day = shell.clock.day(
            of: model.draft.times.interval(in: model.zones, displayZone: shell.clock.timeZone).start)
        if let view = shell.commands.calendar ?? (isShowingCalendar() ? shell.view : nil) {
            view.show(day)
            return .calendar(ObjectIdentifier(view))
        }
        return .panel
    }

    /// The day a new event without a time belongs to.
    private func day(for place: EventEditorPlace?) -> CivilDay {
        guard let shell else { return CivilDay(services.now(), in: services.clock.timeZone) }
        if place == .panel || place == .agenda { return shell.focus.day }
        if let view = shell.commands.calendar ?? (isShowingCalendar() ? shell.view : nil) {
            return shell.clock.day(of: view.anchor)
        }
        return shell.focus.day
    }

    // MARK: - While it is open

    /// The quick editor that belongs in this place.
    func quickSession(at place: EventEditorPlace) -> Session? {
        session.flatMap { $0.place == place && $0.size == .quick ? $0 : nil }
    }

    /// The full editor of a window. The panel and its day are in the main one.
    func fullSession(in view: CalendarViewState) -> Session? {
        guard let session, session.size == .full else { return nil }
        let isMain = shell.map { view === $0.view } ?? false
        if case .calendar(let owner) = session.place, owner != ObjectIdentifier(view) {
            return nil
        }
        if case .calendar = session.place { return session }
        return isMain ? session : nil
    }

    func showAllDetails() {
        guard session != nil else { return }
        session?.model.isEditing = true
        session?.size = .full
    }

    /// Escape, a click elsewhere, Cancel. False: the editor stays and asks.
    @discardableResult
    func requestClose() -> Bool {
        guard let model = session?.model else { return true }
        next = nil
        guard model.mayClose() else { return false }
        close()
        return true
    }

    /// Opens a copy of the open event.
    func duplicate() {
        guard let session, let copy = session.model.duplicate() else { return }
        let (place, size) = (session.place, session.size)
        replace { [weak self] in
            self?.show(copy, at: place)
            if size == .full { self?.showAllDetails() }
        }
    }

    /// A calendar window went away. What was being changed in it comes up in the main window.
    func windowClosed(_ view: CalendarViewState) {
        guard let session, session.place == .calendar(ObjectIdentifier(view)) else { return }
        if session.model.hasChanges {
            self.session?.place = .panel
            self.session?.size = .full
        } else {
            close()
        }
    }

    /// Whether the app may quit. If not, the editor asks, and a yes quits.
    func mayQuit(then quit: @escaping () -> Void) -> Bool {
        guard let model = session?.model, !model.mayClose() else { return true }
        next = quit
        return false
    }

    // MARK: - New events of a calendar

    /// What `C` does in a full calendar: the range the keyboard selected, or the next full hour.
    func newEvent(in view: CalendarViewState) -> @MainActor () -> Void {
        { [weak self, weak view] in
            guard let self, let view else { return }
            var seed = EventSeed()
            if case .range(let range) = view.selection {
                (seed.start, seed.end, seed.isAllDay) = (range.start, range.end, range.isAllDay)
            }
            open(.new(seed), at: .calendar(ObjectIdentifier(view)))
        }
    }
}

extension CalendarShell {
    /// The event editor, for the views that draw it.
    var eventEditor: EventEditorCenter? { editor as? EventEditorCenter }
}
