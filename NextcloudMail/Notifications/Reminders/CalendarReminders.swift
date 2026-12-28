// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailStore
import OSLog
import Observation

/// Event reminders on this Mac: planned from the mirror, held by macOS
/// ([ADR-0147](../../../docs/decisions/0147-reminders-are-scheduled-from-the-mirror.md)).
///
/// It asks ``ReminderPlanner`` what should ring in the next 48 hours and changes only what differs
/// from what the notification centre holds. It does so again when an event with an alarm changes,
/// which is how a sync and an edit both arrive, when a login or an option changes, on waking, in
/// another time zone, when the clock is set, and once a day.
@MainActor
final class CalendarReminders {
    let settings: CalendarAlertSettings
    var openURL: @MainActor (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Waits for a window by itself when the click launched the app.
    var open: @MainActor (SystemLink) -> Void = { SystemEvents.shared.post($0) }

    private let store: MailStore
    private let access: SignedInCalendars
    private let center: any ReminderCenter
    private let now: @MainActor () -> Date
    private let calendar: @MainActor () -> Calendar
    private let pause: @Sendable (Duration) async throws -> Void

    private var tasks: [Task<Void, Never>] = []
    private var observation: Task<Void, Never>?
    private var refresh: Task<Void, Never>?
    private var observers: [(center: NotificationCenter, token: any NSObjectProtocol)] = []
    /// Nil until the store answered.
    private var candidates: [CalendarReminderCandidate]?

    /// Plans asked for and made. One is made at a time, and it covers everything asked before it
    /// started.
    private var asked = 0
    private var made = 0
    private var planning: Task<Void, Never>?

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "reminders")

    /// - Parameters:
    ///   - calendar: the calendar's own, with the zone the user chose for it. Read again for every plan.
    ///   - pause: how the daily refresh waits.
    init(
        store: MailStore, access: SignedInCalendars, center: any ReminderCenter,
        settings: CalendarAlertSettings = CalendarAlertSettings(),
        now: @escaping @MainActor () -> Date = { .now },
        calendar: @escaping @MainActor () -> Calendar = { .current },
        pause: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        self.store = store
        self.access = access
        self.center = center
        self.settings = settings
        self.now = now
        self.calendar = calendar
        self.pause = pause
        // Now and not in `start`, like the mail banners' actions: a click may have launched the app.
        center.setSnooze(minutes: settings.snoozeMinutes)
        center.onReminderResponse { [weak self] in await self?.handle($0) }
    }

    func start(
        system: NotificationCenter = .default, workspace: NotificationCenter = NSWorkspace.shared.notificationCenter
    ) {
        guard tasks.isEmpty else { return }
        for (center, name) in [
            (system, Notification.Name.NSSystemTimeZoneDidChange), (system, .NSSystemClockDidChange),
            (workspace, NSWorkspace.didWakeNotification),
        ] {
            let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.timeChanged() }
            }
            observers.append((center, token))
        }
        observe()
        let (access, calendar) = (access, calendar)
        tasks.append(
            Task { [weak self] in
                // Another zone moves what is all day, and changes what every text says.
                for await _ in Observations({ (access.logins, calendar()) }) { await self?.replan() }
            })
        let settings = settings
        tasks.append(
            Task { [weak self] in
                for await options in Observations({ [settings.snoozeMinutes, settings.showsReminders ? 1 : 0] }) {
                    self?.center.setSnooze(minutes: options[0])
                    await self?.replan()
                }
            })
    }

    func stop() {
        for task in tasks + [observation, refresh].compactMap(\.self) { task.cancel() }
        tasks = []
        for observer in observers { observer.center.removeObserver(observer.token) }
        observers = []
    }

    // MARK: - Planning

    private func timeChanged() {
        // Foundation keeps the zone it read first until it is told to look again.
        NSTimeZone.resetSystemTimeZone()
        observe()
        Task { await replan() }
    }

    /// The range moves with the clock, so this starts over once a day and on waking.
    private func observe() {
        observation?.cancel()
        let range = ReminderPlanner.range(at: now())
        observation = Task { [weak self, store] in
            do {
                for try await rows in store.observeCalendarReminderCandidates(overlapping: range) {
                    self?.candidates = rows
                    await self?.replan()
                }
            } catch {
                Self.logger.error("reminder observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Returns when the notification centre holds a plan made after this was called.
    func replan() async {
        asked += 1
        let mine = asked
        while made < mine {
            if planning == nil {
                let covers = asked
                planning = Task {
                    await plan()
                    // Here and not by whoever waits: a waiter that comes first would find a finished
                    // task again and again.
                    made = covers
                    planning = nil
                }
            }
            await planning?.value
        }
    }

    private func plan() async {
        // Not known yet, right after the launch: what macOS holds from the last one is better.
        guard let logins = access.logins else { return }
        guard settings.showsReminders, !logins.isEmpty else {
            center.removePending(identifiers: await center.pendingReminders().map(\.identifier))
            await removeDelivered(keeping: Set(logins.flatMap(\.calendars).map(\.loginId)))
            return
        }
        guard let candidates else { return }
        let accounts = (try? await store.accounts()) ?? []
        let now = now()
        let planner = ReminderPlanner(
            now: now, calendar: calendar(), locale: .current, logins: Self.logins(logins, accounts: accounts))
        let pending = await center.pendingReminders()
        var plan = await Task.detached(priority: .utility) {
            planner.plan(candidates, snoozed: pending.filter(\.isSnoozed))
        }.value
        for index in plan.upcoming.indices { plan.upcoming[index].messageId = await message(plan.upcoming[index]) }
        for index in plan.snoozed.indices { plan.snoozed[index].messageId = await message(plan.snoozed[index]) }

        let changes = plan.changes(from: pending, now: now)
        if !changes.remove.isEmpty { center.removePending(identifiers: changes.remove) }
        for reminder in changes.add { await center.schedule(reminder) }
        await removeDelivered(keeping: Set(planner.logins.keys))
        if !changes.remove.isEmpty || !changes.add.isEmpty {
            Self.logger.info(
                "reminders: \(plan.upcoming.count, privacy: .public) planned, \(changes.add.count, privacy: .public) added, \(changes.remove.count, privacy: .public) removed"
            )
        }
        refreshLater(plan, now: now)
    }

    private static func logins(
        _ logins: [CalendarLogin], accounts: [AccountRecord]
    ) -> [Int64: ReminderPlanner.Login] {
        var result: [Int64: ReminderPlanner.Login] = [:]
        for login in logins {
            // A login without a calendar has nothing that rings.
            guard let loginId = login.calendars.first?.loginId else { continue }
            let own = accounts.filter {
                AccountSession.identifier(server: $0.serverURL, loginName: $0.loginName) == login.id
            }
            result[loginId] = ReminderPlanner.Login(
                addresses: login.addresses, host: login.host.lowercased(),
                accounts: own.map { .init(id: $0.id, address: $0.emailAddress) })
        }
        return result
    }

    private func message(_ reminder: EventReminder) async -> Int64? {
        if let uid = reminder.uid,
            let message = try? await store.latestMessage(invitationUID: uid, loginId: reminder.occurrence.loginId)
        {
            return message.id
        }
        guard let header = reminder.sourceMessage else { return nil }
        return try? await store.messages(messageIdHeader: header).first?.id
    }

    private func removeDelivered(keeping loginIds: Set<Int64>) async {
        let gone = await center.deliveredReminders().filter { !loginIds.contains($0.occurrence.loginId) }
        if !gone.isEmpty { center.removeDelivered(identifiers: gone.map(\.identifier)) }
    }

    /// Tomorrow, or when half of a plan that was cut short has passed.
    private func refreshLater(_ plan: ReminderPlan, now: Date) {
        var wait: TimeInterval = 86_400
        if !plan.isComplete, !plan.upcoming.isEmpty {
            wait = min(wait, max(60, plan.upcoming[plan.upcoming.count / 2].fireDate.timeIntervalSince(now)))
        }
        refresh?.cancel()
        refresh = Task { [weak self, pause] in
            guard (try? await pause(.seconds(wait))) != nil, !Task.isCancelled else { return }
            self?.observe()
        }
    }

    // MARK: - Actions

    func handle(_ response: EventReminderResponse) async {
        let reminder = response.reminder
        switch response.action {
        case .join:
            // Checked again: the notification database is a file.
            if let url = reminder.joinURL.flatMap({ CallLink.web($0.absoluteString) }) { openURL(url) }
        case .snooze:
            await center.schedule(
                reminder.snoozed(until: now().addingTimeInterval(Double(settings.snoozeMinutes) * 60)))
        case .open:
            open(.event(id: reminder.occurrence.objectId, recurrenceID: reminder.occurrence.recurrenceID))
        case .openThread:
            if let id = reminder.messageId { open(.message(id)) }
        case .runningLate:
            if let reply = reminder.lateReply {
                open(.composeFrom(accountId: reply.accountId, mailto: reply.mailto))
            }
        }
    }
}

/// The calendars of the signed-in logins, or that they are not known yet.
///
/// Everything that shows events outside the window goes through this. Rows stay in the mirror after
/// a sign-out that keeps the local copy, and right after a launch "no logins" only means that the
/// Keychain has not answered.
@MainActor
struct SignedInCalendars {
    let catalog: CalendarCatalog
    /// That nobody is signed in, and not only not yet.
    let isSignedOut: @MainActor () -> Bool

    var logins: [CalendarLogin]? {
        if catalog.isLoaded { return catalog.logins }
        return isSignedOut() ? [] : nil
    }
}
