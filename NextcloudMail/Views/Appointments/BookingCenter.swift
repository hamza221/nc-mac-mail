// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import OSLog
import Observation

/// Appointments and meeting proposals for the whole app: both lists of every login, live from their
/// rows, and the one sheet that is open on something in them.
///
/// The sheet's content lives here and not in a view, so closing a calendar window loses nothing.
@MainActor
@Observable
final class BookingCenter {
    enum Content {
        case appointment(AppointmentFormModel)
        case proposal(ProposalFormModel)

        @MainActor var form: any BookingForm {
            switch self {
            case .appointment(let form): form
            case .proposal(let form): form
            }
        }
    }

    struct Session: Identifiable {
        let content: Content
        /// The calendar it is in front of; nil is the main window.
        var view: ObjectIdentifier?

        @MainActor var id: UUID { content.form.id }
    }

    /// Something the sidebar was asked to delete, waiting for a yes.
    enum Doomed: Hashable {
        case appointment(AppointmentConfig, BookingAccount)
        case proposal(MeetingProposal, BookingAccount)
    }

    private(set) var appointments: [Int64: BookingAnswer<AppointmentConfig>] = [:]
    private(set) var proposals: [Int64: BookingAnswer<MeetingProposal>] = [:]
    private(set) var session: Session?
    var doomed: Doomed?
    /// Why the last deletion from the sidebar did not happen.
    var failure: String?

    let services: BookingServices
    /// Whether a calendar state is the main window's.
    @ObservationIgnored private let isMain: (CalendarViewState) -> Bool
    @ObservationIgnored private var observations: [Task<Void, Never>] = []
    @ObservationIgnored private var opening: Task<Void, Never>?
    /// What waits for the answer about unsaved changes.
    @ObservationIgnored private var next: (() -> Void)?
    /// What was asked of a login that was not running yet.
    @ObservationIgnored private var unanswered: [String: Set<BookingList>] = [:]
    /// A meeting was made at this time: the calendar goes there.
    @ObservationIgnored var meetingMade: (Date) -> Void = { _ in }

    private static let logger = Logger(subsystem: "com.nextcloud.mail.macos", category: "calendar")

    init(services: BookingServices, isMain: @escaping (CalendarViewState) -> Bool) {
        self.services = services
        self.isMain = isMain
        observations = [
            observe(.appointments) { center, row in
                let new = BookingAnswer<AppointmentConfig>(row)
                if center.appointments[row.loginId] != new { center.appointments[row.loginId] = new }
            },
            observe(.proposals) { center, row in
                let new = BookingAnswer<MeetingProposal>(row)
                guard center.proposals[row.loginId] != new else { return }
                center.proposals[row.loginId] = new
                guard case .proposal(let form) = center.session?.content, form.account.loginId == row.loginId,
                    let items = new.items
                else { return }
                form.listChanged(items)
            },
        ]
    }

    deinit { for observation in observations { observation.cancel() } }

    private func observe(
        _ list: BookingList, _ received: @escaping @MainActor (BookingCenter, ServerResultRecord) -> Void
    ) -> Task<Void, Never> {
        Task { [weak self, store = services.store] in
            do {
                for try await rows in store.observeServerResults(kind: list.kind, keys: [BookingList.key]) {
                    guard let self else { return }
                    for row in rows { received(self, row) }
                }
            } catch {
                Self.logger.error("booking observation stopped: \(String(describing: error), privacy: .public)")
            }
        }
    }

    // MARK: - What there is

    /// The logins whose server has this.
    func accounts(with list: BookingList) -> [BookingAccount] {
        let logins = services.logins()
        let titles = CalendarListSections.titles(of: logins)
        return logins.compactMap { login in
            guard let loginId = login.calendars.first?.loginId, services.features.has(list.feature, loginId: loginId)
            else { return nil }
            return BookingAccount(
                sessionId: login.id, loginId: loginId, title: logins.count > 1 ? titles[loginId] : nil,
                server: login.server, hasEmail: !login.addresses.isEmpty)
        }
    }

    /// Whether there is anything to make here but an event.
    var offersAnything: Bool { BookingList.allCases.contains { accounts(with: $0).contains(where: \.hasEmail) } }

    /// A calendar, or a menu that offers one of these, came on screen. The rows follow.
    func opened(_ lists: [BookingList] = BookingList.allCases) {
        for list in lists {
            for account in accounts(with: list) { refresh(list, account.sessionId) }
        }
    }

    private func refresh(_ list: BookingList, _ sessionId: String) {
        Task {
            if await !services.refresh(sessionId, list) { unanswered[sessionId, default: []].insert(list) }
        }
    }

    /// The window comes up before the engines do.
    func loginStarted(_ sessionId: String) {
        for list in unanswered.removeValue(forKey: sessionId) ?? [] { refresh(list, sessionId) }
    }

    // MARK: - For mail (WS-61)

    /// The booking pages of a login, by name. ``opened(_:)`` with `.appointments` brings them up to
    /// date.
    func links(loginId: Int64) -> [BookingLink] {
        guard let account = accounts(with: .appointments).first(where: { $0.loginId == loginId }) else { return [] }
        return sorted(appointments[loginId]?.items ?? []).compactMap { config in
            account.bookingPage(config).map {
                BookingLink(
                    id: config.id, loginId: loginId, name: config.settings.name, minutes: config.settings.length / 60,
                    url: $0)
            }
        }
    }

    /// Whether ``propose(to:title:loginId:)`` does something for this login.
    func canPropose(loginId: Int64) -> Bool { proposer(loginId) != nil }

    /// Opens a new proposal in the main window with these people in it.
    func propose(to people: [EventSeed.Person], title: String = "", loginId: Int64) {
        guard let account = proposer(loginId) else { return }
        newProposal(in: account, people: people, title: title, view: nil)
    }

    private func proposer(_ loginId: Int64) -> BookingAccount? {
        accounts(with: .proposals).first { $0.loginId == loginId && $0.hasEmail }
    }

    func sorted(_ configs: [AppointmentConfig]) -> [AppointmentConfig] {
        configs.sorted { $0.settings.name.localizedStandardCompare($1.settings.name) == .orderedAscending }
    }

    // MARK: - Opening

    func open(_ start: AppointmentFormModel.Start, in account: BookingAccount, view: CalendarViewState?) {
        open(view) { [services] in
            .appointment(try await AppointmentFormModel(start, account: account, services: services))
        }
    }

    func newProposal(
        in account: BookingAccount, people: [EventSeed.Person] = [], title: String = "", view: CalendarViewState?
    ) {
        open(view) { [services] in
            let form = ProposalFormModel(nil, page: .form, account: account, services: services)
            form.draft.title = title
            await form.add(people)
            return .proposal(form)
        }
    }

    func open(
        _ proposal: MeetingProposal, page: ProposalFormModel.Page, in account: BookingAccount, view: CalendarViewState?
    ) {
        open(view) { [services] in
            .proposal(ProposalFormModel(proposal, page: page, account: account, services: services))
        }
        // The answers may be newer than what is here.
        refresh(.proposals, account.sessionId)
    }

    private func open(_ view: CalendarViewState?, _ make: @escaping @MainActor () async throws -> Content) {
        let place = view.flatMap { isMain($0) ? nil : ObjectIdentifier($0) }
        let action = { [weak self] in
            guard let self else { return }
            opening?.cancel()
            opening = Task { [weak self] in
                do {
                    let content = try await make()
                    guard let self, !Task.isCancelled else { return }
                    connect(content)
                    session = Session(content: content, view: place)
                } catch {
                    Self.logger.error("booking form: \(String(describing: type(of: error)), privacy: .public)")
                }
            }
        }
        guard let form = session?.content.form, form.hasChanges else {
            close()
            return action()
        }
        form.question = .discard
        next = action
    }

    private func connect(_ content: Content) {
        let finished = { [weak self, weak form = content.form] in
            guard let self, let form, session?.id == form.id else { return }
            close()
        }
        switch content {
        case .appointment(let form): form.finished = finished
        case .proposal(let form):
            form.finished = finished
            form.meetingMade = { [weak self] in self?.meetingMade($0) }
        }
    }

    /// Waits for what was asked to open. For tests.
    func settle() async { await opening?.value }

    // MARK: - Closing

    func session(in view: CalendarViewState) -> Session? {
        guard let session else { return nil }
        return session.view.map { $0 == ObjectIdentifier(view) } ?? isMain(view) ? session : nil
    }

    /// False: the sheet stays and asks.
    @discardableResult
    func requestClose() -> Bool {
        guard let form = session?.content.form else { return true }
        next = nil
        guard !form.hasChanges else {
            form.question = .discard
            return false
        }
        close()
        return true
    }

    /// The answer to the question about unsaved changes.
    func discard() {
        let next = next
        close()
        next?()
    }

    private func close() {
        session = nil
        next = nil
    }

    /// A calendar window went away. What was being changed in it comes up in the main window.
    func windowClosed(_ view: CalendarViewState) {
        guard let session, session.view == ObjectIdentifier(view) else { return }
        if session.content.form.hasChanges { self.session?.view = nil } else { close() }
    }

    /// Whether the app may quit. If not, the sheet asks, and a yes quits.
    func mayQuit(then quit: @escaping () -> Void) -> Bool {
        guard let form = session?.content.form, form.hasChanges else { return true }
        form.question = .discard
        next = quit
        return false
    }

    // MARK: - Deleting from the list

    func delete(_ doomed: Doomed) async {
        let outcome =
            switch doomed {
            case .appointment(let config, let account):
                await services.run(account.sessionId, .deleteAppointment(id: config.id))
            case .proposal(let proposal, let account):
                await services.run(account.sessionId, .deleteProposal(id: proposal.id ?? 0))
            }
        let calendar = services.clock.calendar
        failure = BookingText(calendar: calendar, locale: calendar.locale ?? .current)
            .failure(outcome, at: services.clock.now)
    }
}

extension MeetingProposal {
    var answered: Int { participants.count { $0.status == .responded } }
    var isAnswered: Bool { !participants.isEmpty && answered == participants.count }
}
