// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailStore
import NextcloudUI
import SwiftUI

/// Days somebody is away, both included.
nonisolated struct AwayDays: Hashable, Sendable {
    var first: CivilDay
    var last: CivilDay

    /// The usual words for it, in the languages the date finder reads. Only whole words count:
    /// "Vacation planning" is work, and says so to nobody but a person, which is why the app only
    /// ever offers something here ([ADR-0249](../../../docs/decisions/0249-away-is-offered-both-ways-and-never-set.md)).
    static let words = [
        "out of office", "ooo", "vacation", "holiday", "holidays", "annual leave", "on leave", "pto", "urlaub",
        "abwesend", "abwesenheit", "ferien", "elternzeit", "absence", "absent", "absente", "conges", "vacances",
    ]

    static func isAway(_ title: String) -> Bool {
        let title = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        return words.contains { word in
            title.range(of: "\\b\(NSRegularExpression.escapedPattern(for: word))\\b", options: .regularExpression)
                != nil
        }
    }

    /// Nil for an event with a time: that is an appointment, and the server's own entry for an absence is
    /// one too, whose dates the autoresponder can already follow.
    init?(title: String, interval: DateInterval, isAllDay: Bool, timeZone: TimeZone) {
        guard isAllDay, Self.isAway(title) else { return nil }
        self.init(
            first: CivilDay(interval.start, in: timeZone),
            last: CivilDay(max(interval.start, interval.end.addingTimeInterval(-1)), in: timeZone))
    }

    init(first: CivilDay, last: CivilDay) {
        self.first = first
        self.last = last
    }

    func contains(_ other: Self) -> Bool { first <= other.first && last >= other.last }

    func overlaps(_ other: Self) -> Bool { first <= other.last && last >= other.first }
}

/// The autoresponder's form is to open for these days. It is filled in, and the user saves it.
struct AutoresponderRequest: Equatable {
    let accountId: Int64
    let days: AwayDays
}

extension CalendarShell {
    /// The mail accounts of a login whose autoresponder does not cover these days yet and can be told to.
    func accountsToAnswer(for days: AwayDays, loginId: Int64) async -> [AccountRecord] {
        guard let identity = try? await store.logins().first(where: { $0.id == loginId })?.identity,
            let accounts = try? await store.accounts(identity: identity)
        else { return [] }
        var result: [AccountRecord] = []
        for account in accounts where account.sieveEnabled && !account.outOfOfficeFollowsSystem {
            let state = OutOfOfficeDraft.state(try? await store.sieveState(accountId: account.id)?.outOfOfficeJSON)
            if let state, state.enabled, AwayDays(state, in: .current)?.contains(days) == true { continue }
            result.append(account)
        }
        return result
    }

    /// Whether the user's own calendars say already that they are away on one of these days. True when
    /// that could not be read: nothing is offered on a guess.
    func hasAwayEvent(on days: AwayDays) async -> Bool {
        let interval = interval(of: days)
        let query = CalendarEventsQuery(interval: interval, timeZone: clock.timeZone, logins: catalog.logins)
        let range = Int64(interval.start.timeIntervalSince1970)..<Int64(interval.end.timeIntervalSince1970)
        guard let objects = try? await store.calendarObjects(overlapping: range),
            let snapshot = await expander.snapshot(of: objects, for: query)
        else { return true }
        return snapshot.entries.values.contains { (entry: CalendarEventEntry) -> Bool in
            guard entry.calendar.group == .own else { return false }
            let event = entry.event
            return AwayDays(
                title: event.details.title, interval: DateInterval(start: event.start, end: max(event.start, event.end)),
                isAllDay: event.isAllDay, timeZone: clock.timeZone)?.overlaps(days) == true
        }
    }

    func interval(of days: AwayDays) -> DateInterval {
        let last = days.last.start(in: clock.timeZone)
        let end = clock.calendar.date(byAdding: .day, value: 1, to: last) ?? last
        return DateInterval(start: days.first.start(in: clock.timeZone), end: end)
    }

    func awaySeed(for days: AwayDays, loginId: Int64?) -> EventSeed {
        let interval = interval(of: days)
        var seed = EventSeed()
        (seed.start, seed.end, seed.isAllDay) = (interval.start, interval.end, true)
        seed.title = String(localized: "Out of office")
        seed.loginId = loginId
        return seed
    }
}

extension AwayDays {
    /// The days of an autoresponder that is on. One without a last day has no end. The server stores the
    /// midnights of the user, the second one after the last day.
    init?(_ state: OutOfOfficeDraft.State, in zone: TimeZone) {
        guard let start = state.start.flatMap(OutOfOfficeDraft.date) else { return nil }
        let end = state.end.flatMap(OutOfOfficeDraft.date)
        self.init(
            first: CivilDay(start, in: zone),
            last: end.map { CivilDay($0.addingTimeInterval(-1), in: zone) } ?? CivilDay(.distantFuture, in: zone))
    }

    init?(_ draft: OutOfOfficeDraft, in zone: TimeZone) {
        guard draft.mode == .on, let last = draft.lastDay else { return nil }
        self.init(first: CivilDay(draft.firstDay, in: zone), last: CivilDay(last, in: zone))
    }

    func fill(_ draft: inout OutOfOfficeDraft, in zone: TimeZone) {
        draft.mode = .on
        draft.firstDay = first.start(in: zone)
        draft.lastDay = last.start(in: zone)
    }
}

/// "Set Autoresponder…" on an event that says its owner is away.
struct AutoresponderOffer: View {
    let model: EventEditorModel
    let loginId: Int64
    let shell: CalendarShell

    @State private var accounts: [AccountRecord] = []
    @Environment(\.ncTheme) private var theme

    private struct Key: Equatable {
        let days: AwayDays?
        let loginId: Int64
    }

    private var days: AwayDays? {
        // A free Monday every week is a plan and not an absence.
        guard model.canEditInvitation, model.draft.repetition.options.frequency == .never else { return nil }
        let zone = shell.clock.timeZone
        guard
            let days = AwayDays(
                title: model.draft.title, interval: model.draft.times.interval(in: model.zones, displayZone: zone),
                isAllDay: model.draft.times.isAllDay, timeZone: zone), days.last >= shell.clock.today
        else { return nil }
        return days
    }

    var body: some View {
        let days = days
        VStack(alignment: .leading, spacing: theme.metrics.spacing.hairline) {
            if let days, let first = accounts.first {
                if accounts.count == 1 {
                    Button("Set Autoresponder\u{2026}") { request(days, first) }
                } else {
                    Menu("Set Autoresponder") {
                        ForEach(accounts) { account in
                            Button("\(account.emailAddress)\u{2026}") { request(days, account) }
                        }
                    }
                    .fixedSize()
                }
                Text("Opens the autoresponder with these days filled in.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task(id: Key(days: days, loginId: loginId)) {
            guard let days else { return accounts = [] }
            accounts = await shell.accountsToAnswer(for: days, loginId: loginId)
        }
    }

    private func request(_ days: AwayDays, _ account: AccountRecord) {
        shell.autoresponder = AutoresponderRequest(accountId: account.id, days: days)
    }
}

/// Opens Settings for an ``AutoresponderRequest``. The window does it, because a popover has no way to.
struct AutoresponderRouting: ViewModifier {
    let shell: CalendarShell

    @Environment(\.openSettings) private var openSettings

    func body(content: Content) -> some View {
        content.onChange(of: shell.autoresponder) { _, request in
            guard let request else { return }
            SettingsTab.preferredTab = .accounts
            SettingsTab.preferredAccountID = request.accountId
            openSettings()
        }
    }
}

/// "Add to Calendar…" after an autoresponder with a last day was saved, unless the calendar says it.
struct AwayEventOffer: View {
    let days: AwayDays
    let loginId: Int64?

    @Environment(AppSession.self) private var session: AppSession?
    @Environment(\.openWindow) private var openWindow
    @State private var isMissing = false

    private var shell: CalendarShell? {
        guard let shell = session?.calendar, shell.isInMail, shell.canCreateEvents else { return nil }
        return shell
    }

    var body: some View {
        VStack(alignment: .leading) {
            if let shell, isMissing {
                HStack {
                    Text("Your calendar does not show that you are away.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Add to Calendar\u{2026}") {
                        // The main window has the editor, and this is Settings.
                        shell.editor?.edit(.new(shell.awaySeed(for: days, loginId: loginId)))
                        MainWindow.bringForward(openWindow)
                    }
                }
            }
        }
        .task(id: days) {
            isMissing = false
            guard let shell else { return }
            isMissing = await !shell.hasAwayEvent(on: days)
        }
    }
}
