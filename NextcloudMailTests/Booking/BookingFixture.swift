// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailFixtures
import NCMailNet
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// A mirror with calendars and a server that takes bookings: commands are kept, and do to the rows
/// what `BookingSync` would have done. The clock is ``CalendarMirrorFixture``'s, Thursday 14 January
/// 2027, 10:40 in Berlin.
@MainActor
final class BookingFixture {
    let mirror: CalendarMirrorFixture
    let shell: CalendarShell
    let center: BookingCenter
    let home: Int64

    private(set) var commands: [BookingCommand] = []
    private(set) var refreshed: [BookingList] = []
    /// Answers every command from now on, which then does nothing.
    var refusal: MailError?
    var isOffline = false
    /// Whether the login's engine is there.
    var isRunning = true
    private(set) var opened: [URL] = []
    private(set) var copied: [URL] = []

    /// Lets the services speak of the fixture they are made for.
    private final class Box { weak var fixture: BookingFixture? }

    init(
        logins: [String] = ["lorelai"], apps: [String] = ["calendar"], version: String = "36.0.0",
        capabilities: String = "{}", hasAddress: Bool = true
    ) async throws {
        mirror = try await CalendarMirrorFixture(logins: logins)
        try await mirror.calendar("Dragonfly Inn", color: "#0082C9", position: 0) { $0.isDefaultSchedule = true }
        home = try await mirror.calendar("Personal", color: "#E9A227", position: 1)
        try await mirror.calendar("Kitchen", color: "#46BA61", position: 2) {
            $0.isWritable = false
            $0.sharedBy = "/principals/users/sookie/"
        }
        // In somebody else's home, where an appointment cannot name it.
        try await mirror.calendar("Desk", position: 3) { $0.delegatorURL = "/principals/users/michel/" }
        for (index, login) in mirror.logins.enumerated() {
            if index > 0 { try await mirror.calendar("Yale", login: index) }
            if !hasAddress {
                try await mirror.store.setMetaValue("[]", forKey: MailStore.calendarOwnAddressesKey(loginId: login.id))
            }
            try await mirror.store.save(
                serverSnapshot: ServerSnapshotRecord(
                    loginId: login.id, serverVersion: version, apps: apps, capabilitiesJSON: capabilities,
                    checkedAt: 0))
        }
        shell = CalendarShell(store: mirror.store, clock: mirror.clock)
        let box = Box()
        var services = BookingServices(shell: shell)
        services.run = { _, command in await box.fixture?.run(command) ?? .failure(.notFound) }
        services.refresh = { _, list in box.fixture?.refresh(list) ?? false }
        services.isOffline = { box.fixture?.isOffline ?? true }
        services.open = { box.fixture?.opened.append($0) }
        services.copy = { box.fixture?.copied.append($0) }
        center = BookingCenter(services: services) { [shell] in $0 === shell.view }
        shell.booking = center
        box.fixture = self
        shell.catalog.watch(mirror.logins.map { ($0.sessionId, $0.identity) })
        let (shell, mirror) = (shell, mirror)
        let hasCalendarApp = apps.contains("calendar")
        #expect(
            await waitUntil {
                shell.catalog.isLoaded && shell.catalog.logins.first?.calendars.count == 4
                    && shell.catalog.logins.allSatisfy { !hasAddress || !$0.addresses.isEmpty }
                    && (!hasCalendarApp
                        || mirror.logins.allSatisfy { shell.features.has(.appointments, loginId: $0.id) })
            })
    }

    var login: Int64 { mirror.logins[0].id }
    var store: MailStore { mirror.store }

    func account(_ list: BookingList = .appointments) throws -> BookingAccount {
        try #require(center.accounts(with: list).first)
    }

    func date(_ text: String) throws -> Date { try GridFixture().date(text) }

    // MARK: - The server

    static func recordedConfig() throws -> AppointmentConfig {
        try FixtureBytes.decode(JSONEnvelope<AppointmentConfig>.self, from: "appointment-created-ws46.json").data
    }

    static func recordedProposal() throws -> MeetingProposal {
        try FixtureBytes.decode(MeetingProposal.self, from: "proposal-modified-ws46.json")
    }

    func set(_ configs: [AppointmentConfig]) async throws {
        try await write(configs, .appointments)
        let (center, login) = (center, login)
        #expect(await waitUntil { center.appointments[login]?.items == configs })
    }

    func set(_ proposals: [MeetingProposal]) async throws {
        try await write(proposals, .proposals)
        let (center, login) = (center, login)
        #expect(await waitUntil { center.proposals[login]?.items == proposals })
    }

    private func write(_ items: some Encodable, _ list: BookingList) async throws {
        let json = String(decoding: try JSONEncoder().encode(items), as: UTF8.self)
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: login, kind: list.kind, key: BookingList.key,
                payloadJSON: #"{"status":"ready","data":\#(json)}"#, fetchedAt: 0))
    }

    /// Somebody's busy times as `SchedulingSync` writes them, for the days `form` asks about now. Nil: the
    /// server does not know them.
    func busy(
        _ address: String, _ periods: [(String, String, BusyTimes.Kind)]?, for form: ProposalFormModel
    ) async throws {
        let query = try #require(form.timesQuery)
        let times = try periods.map { periods in
            BusyTimes(
                periods: try periods.map {
                    BusyTimes.Period(start: try date($0.0), end: try date($0.1), kind: $0.2)
                })
        }
        try await answer(.busyTimes, SchedulingKey.busy(address, in: query.interval), times)
    }

    func answer(_ kind: SchedulingKind, _ key: String, _ value: (any Encodable)?) async throws {
        let payload =
            try value.map { value in
                #"{"status":"ready","data":\#(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))}"#
            } ?? #"{"status":"empty"}"#
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: login, kind: kind.rawValue, key: key, payloadJSON: payload, fetchedAt: 0))
    }

    private func refresh(_ list: BookingList) -> Bool {
        if isRunning { refreshed.append(list) }
        return isRunning
    }

    private func run(_ command: BookingCommand) async -> CommandOutcome {
        commands.append(command)
        if let refusal { return .failure(refusal) }
        do {
            var configs = center.appointments[login]?.items ?? []
            var proposals = center.proposals[login]?.items ?? []
            switch command {
            case .createAppointment(let settings):
                let id = (configs.map(\.id).max() ?? 0) + 1
                configs.append(
                    AppointmentConfig(id: id, token: "token\(id)", totalLength: settings.length, settings: settings))
            case .updateAppointment(let id, let settings):
                configs = configs.map {
                    $0.id == id
                        ? AppointmentConfig(id: id, token: $0.token, totalLength: settings.length, settings: settings)
                        : $0
                }
            case .deleteAppointment(let id): configs.removeAll { $0.id == id }
            case .createProposal(var proposal):
                proposal.id = (proposals.compactMap(\.id).max() ?? 0) + 1
                proposal.uuid = "uuid-\(proposal.id ?? 0)"
                for index in proposal.dates.indices { proposal.dates[index].id = 100 + index }
                for index in proposal.participants.indices { proposal.participants[index].id = 200 + index }
                proposals.append(proposal)
            case .modifyProposal(let proposal):
                proposals = proposals.map { $0.id == proposal.id ? proposal : $0 }
            case .deleteProposal(let id), .convertProposal(let id, _, _): proposals.removeAll { $0.id == id }
            }
            try await write(configs, .appointments)
            try await write(proposals, .proposals)
            return .success
        } catch {
            return .failure(.transport(error))
        }
    }

    // MARK: - Forms

    func appointment(_ start: AppointmentFormModel.Start = .new) async throws -> AppointmentFormModel {
        center.open(start, in: try account(), view: shell.view)
        await center.settle()
        guard case .appointment(let form)? = center.session?.content else {
            throw Missing()
        }
        return form
    }

    func proposal(
        _ proposal: MeetingProposal? = nil, page: ProposalFormModel.Page = .form
    ) async throws -> ProposalFormModel {
        if let proposal {
            center.open(proposal, page: page, in: try account(.proposals), view: shell.view)
        } else {
            center.newProposal(in: try account(.proposals), view: shell.view)
        }
        await center.settle()
        guard case .proposal(let form)? = center.session?.content else { throw Missing() }
        return form
    }

    struct Missing: Error {}
}
