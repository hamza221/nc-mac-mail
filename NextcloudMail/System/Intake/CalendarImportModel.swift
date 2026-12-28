// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// Reviews a calendar file and queues what the user selected.
@MainActor
@Observable
final class CalendarImportModel {
    enum Phase: Equatable {
        case reading
        case failed(CalendarFile.Failure)
        case choosing
        case importing(done: Int)
        /// `failed` were refused here, before anything was queued.
        case finished(imported: Int, failed: Int)
    }

    /// Where an event with this UID is already.
    enum Known: Equatable {
        /// In the chosen calendar. Importing replaces it.
        case here
        /// In another calendar of the login. Importing makes a second one.
        case elsewhere(String)
    }

    let fileName: String
    private(set) var phase = Phase.reading
    private(set) var items: [CalendarFile.Item] = []
    private(set) var known: [CalendarFile.Item.ID: Known] = [:]
    private(set) var selected: Set<CalendarFile.Item.ID> = []
    private(set) var target: CalendarRecord?
    /// Every calendar that can be written to, in the order of the calendar list.
    private(set) var targets: [CalendarRecord] = []

    @ObservationIgnored private let source: CalendarIntake.File
    @ObservationIgnored private let shell: CalendarShell
    @ObservationIgnored private let store: MailStore
    /// Counts the calendars chosen: an answer about any but the last one is dropped.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var work: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(_ source: CalendarIntake.File, shell: CalendarShell, store: MailStore) {
        self.source = source
        self.shell = shell
        self.store = store
        fileName = source.url.lastPathComponent
    }

    // MARK: - Reading

    func load() async {
        guard phase == .reading else { return }
        let (url, zone) = (source.url, shell.clock.timeZone)
        let own = shell.catalog.logins.reduce(into: Set<String>()) { $0.formUnion($1.addresses) }
        let result = await Task.detached(priority: .userInitiated) {
            Result { () throws(CalendarFile.Failure) in try CalendarFile.read(url, timeZone: zone, own: own) }
        }.value
        if source.isTemporary { AttachmentStaging.discard(path: url.path) }
        switch result {
        case .success(let file):
            items = file.items
            phase = .choosing
            await calendarsChanged()
        case .failure(let failure):
            phase = .failed(failure)
        }
    }

    // MARK: - Choosing

    /// Also called when the calendar list changes: a file can launch the app, and then the list comes
    /// after the window.
    func calendarsChanged() async {
        guard phase == .choosing else { return }
        var all: [CalendarRecord] = []
        for loginId in shell.catalog.logins.compactMap({ $0.calendars.first?.loginId }) {
            all += ((try? await store.calendars(loginId: loginId)) ?? [])
                .filter { $0.isWritable && ($0.supportsEvents || $0.supportsTasks) }
        }
        targets = all
        // A choice stays while the calendar does.
        guard target == nil || !all.contains(where: { $0.id == target?.id }) else { return }
        // The default calendar if it takes what is in the file, else the first that does.
        let needsTasks = items.allSatisfy(\.isTask)
        let fitting = all.filter { needsTasks ? $0.supportsTasks : $0.supportsEvents }
        await choose(
            fitting.first { $0.id == source.calendarId } ?? fitting.first(where: \.isDefaultSchedule)
                ?? fitting.first ?? all.first)
    }

    /// Looks up every UID in the calendar's login, and selects what is new.
    func choose(_ calendar: CalendarRecord?) async {
        generation += 1
        let current = generation
        var found: [CalendarFile.Item.ID: Known] = [:]
        if let calendar {
            let names = Dictionary(
                ((try? await store.calendars(loginId: calendar.loginId)) ?? []).compactMap { row in
                    row.id.map { ($0, CalendarInfo(row)?.name ?? "") }
                }
            ) { first, _ in first }
            for item in items {
                let copies = (try? await store.calendarObjects(uid: item.uid, loginId: calendar.loginId)) ?? []
                if copies.contains(where: { $0.calendarId == calendar.id }) {
                    found[item.id] = .here
                } else if let copy = copies.first {
                    found[item.id] = .elsewhere(names[copy.calendarId] ?? "")
                }
            }
        }
        guard current == generation else { return }
        target = calendar
        known = found
        selected = Set(items.filter { found[$0.id] == nil && fits($0) }.map(\.id))
    }

    func fits(_ item: CalendarFile.Item) -> Bool {
        guard let target else { return false }
        return item.isTask ? target.supportsTasks : target.supportsEvents
    }

    func select(_ item: CalendarFile.Item, _ isSelected: Bool) {
        guard fits(item) else { return }
        if isSelected { selected.insert(item.id) } else { selected.remove(item.id) }
    }

    var selectedWithGuests: Int { items.count { $0.hasGuests && selected.contains($0.id) } }

    // MARK: - Importing

    func start() {
        guard phase == .choosing, let target, let targetId = target.id, !selected.isEmpty else { return }
        let chosen = items.filter { selected.contains($0.id) }
        phase = .importing(done: 0)
        work = Task {
            var (imported, failed) = (0, 0)
            for item in chosen {
                if Task.isCancelled { break }
                do {
                    // The login can sign out in between.
                    guard let writer = CalendarInfo(target).flatMap(shell.writer(for:)) else {
                        throw CalendarWriteError.noSuchCalendar
                    }
                    // Replacing is what the user chose for one that is there; for the others the
                    // lookup finds nothing.
                    try await writer.create(item.object, in: targetId, replacingSameUID: known[item.id] == .here)
                    imported += 1
                } catch {
                    failed += 1
                    Self.logger.error("an event was not imported: \(String(describing: error), privacy: .private)")
                }
                phase = .importing(done: imported + failed)
            }
            phase = .finished(imported: imported, failed: failed)
        }
    }

    /// What was queued stays queued.
    func stop() { work?.cancel() }

    /// For tests.
    func finish() async { await work?.value }
}
