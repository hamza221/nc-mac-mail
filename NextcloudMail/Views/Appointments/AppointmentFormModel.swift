// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// One appointment configuration in the sheet: a new one, a copy or the server's.
@MainActor
@Observable
final class AppointmentFormModel: BookingForm {
    enum Start {
        case new
        case copy(AppointmentConfig)
        case existing(AppointmentConfig)
    }

    let id = UUID()
    let account: BookingAccount
    let services: BookingServices
    /// Everything that holds events, in the server's order.
    let calendars: [BookingCalendar]
    let hasConversations: Bool

    var draft: AppointmentDraft
    var question: BookingQuestion?
    private(set) var isBusy = false
    private(set) var failure: String?
    /// The server has it. Nothing is edited any more.
    private(set) var isSaved = false
    /// What it has, with the page to share.
    private(set) var saved: AppointmentConfig?

    /// The sheet can go.
    @ObservationIgnored var finished: () -> Void = {}

    private let configId: Int?
    private var original: AppointmentDraft

    init(_ start: Start, account: BookingAccount, services: BookingServices) async throws {
        self.account = account
        self.services = services
        calendars = try await services.store.calendars(loginId: account.loginId).compactMap(BookingCalendar.init)
        hasConversations = services.features.has(.talk, loginId: account.loginId)
        let zone = services.clock.timeZone
        let preferred = BookingCalendar.preferred(calendars)
        var draft: AppointmentDraft
        switch start {
        case .new:
            configId = nil
            draft = AppointmentDraft(calendar: preferred, zone: zone)
        case .copy(let config):
            configId = nil
            draft = AppointmentDraft(config.settings, zone: zone)
            draft.name = String(localized: "\(config.settings.name) (copy)")
        case .existing(let config):
            configId = config.id
            draft = AppointmentDraft(config.settings, zone: zone)
        }
        original = draft
        // The calendar was deleted since, or Talk was: saving must not name them again.
        let bookable = calendars.filter(\.info.isWritable)
        if !bookable.contains(where: { $0.uri == draft.calendarURI }) {
            draft.calendarURI = nil
            if let preferred { draft.book(into: preferred) }
        }
        if !hasConversations { draft.makesConversation = false }
        self.draft = draft
        if case .new = start { original = draft }
    }

    var isNew: Bool { configId == nil }
    var text: BookingText {
        BookingText(calendar: services.clock.calendar, locale: services.clock.calendar.locale ?? .current)
    }
    var isOffline: Bool { services.isOffline() }
    var hasChanges: Bool { !isSaved && draft != original }
    var problem: String? { draft.problem(text) }
    var canSave: Bool { !isBusy && !isSaved && !isOffline && question == nil && problem == nil }

    var bookable: [BookingCalendar] { calendars.filter(\.info.isWritable) }
    /// The chosen calendar blocks times anyway.
    var otherCalendars: [BookingCalendar] { calendars.filter { $0.uri != draft.calendarURI } }

    // MARK: - Sending

    func save() async {
        guard canSave, let settings = draft.settings(today: services.clock.now) else { return }
        let known = Set(await configs().map(\.id))
        let command =
            configId.map { BookingCommand.updateAppointment(id: $0, settings) } ?? .createAppointment(settings)
        guard await run(command) else { return }
        let configs = await configs()
        saved = configs.first { config in configId.map { $0 == config.id } ?? !known.contains(config.id) }
        isSaved = true
    }

    func delete() async {
        question = nil
        guard let configId, !isBusy, await run(.deleteAppointment(id: configId)) else { return }
        finished()
    }

    private func run(_ command: BookingCommand) async -> Bool {
        isBusy = true
        failure = nil
        let outcome = await services.run(account.sessionId, command)
        isBusy = false
        failure = text.failure(outcome, at: services.clock.now)
        return outcome.isSuccess
    }

    private func configs() async -> [AppointmentConfig] {
        let row = try? await services.store.serverResult(
            kind: BookingList.appointments.kind, key: BookingList.key, loginId: account.loginId)
        return BookingAnswer<AppointmentConfig>(row).items ?? []
    }
}
