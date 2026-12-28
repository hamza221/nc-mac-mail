// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Observation

/// Whom one calendar is shared with, and its public link. Each change goes to the server at once, and
/// what is shown is what the mirror then has.
@MainActor
@Observable
final class CalendarSharingModel {
    let calendar: CalendarInfo
    let login: CalendarLogin
    let search: CalendarPeopleSearch
    private(set) var record: CalendarRecord?
    /// Who or what a request is out for: a principal, or ``linkKey``.
    private(set) var busy: Set<String> = []
    private(set) var failure: String?
    private(set) var notice: String?
    /// The calendar went away while the sheet was open.
    private(set) var isGone = false

    static let linkKey = "link"

    @ObservationIgnored private let center: CalendarManagementCenter

    init(_ calendar: CalendarInfo, login: CalendarLogin, center: CalendarManagementCenter) {
        self.calendar = calendar
        self.login = login
        self.center = center
        search = CalendarPeopleSearch(sessionId: login.id, loginId: calendar.loginId, center: center)
    }

    var isOffline: Bool { center.isOffline() }
    /// Birthdays and subscriptions are shared for reading only.
    var canAllowEditing: Bool { record?.isWritable ?? false }
    var canShare: Bool { record?.canShare ?? false }
    var canPublish: Bool { record?.canPublish ?? false }
    var shares: [CalendarShare] { record?.shares ?? [] }
    /// The server sends the email itself.
    var serverSendsLink: Bool { center.has(.publicLinkEmail, login) }

    var links: CalendarLinks {
        CalendarLinks(
            record.flatMap(CalendarInfo.init) ?? calendar, server: login.server,
            hasPages: center.has(.publicCalendarPages, login))
    }

    var found: [CalendarSharee] { search.results(except: Set(shares.map(\.principal))) }

    func observe() async {
        guard let store = center.shell?.store else { return }
        do {
            for try await row in store.observeCalendar(id: calendar.id) {
                if let row { record = row } else { isGone = true }
            }
        } catch {
            CalendarManagementCenter.logger.error(
                "sharing observation stopped: \(String(describing: error), privacy: .public)")
        }
    }

    // MARK: - Changes

    func share(with person: CalendarSharee, canWrite: Bool = false) async {
        let done = await run(
            .share(calendarId: calendar.id, with: person.principal, canWrite: canWrite), key: person.principal,
            refused: String(localized: "Your server did not share this calendar with \(person.name)."))
        if done { search.clear() }
    }

    func setCanWrite(_ share: CalendarShare, _ canWrite: Bool) async {
        await run(
            .share(calendarId: calendar.id, with: share.principal, canWrite: canWrite), key: share.principal,
            refused: String(localized: "Your server did not change what \(Self.name(share)) can do."))
    }

    func remove(_ share: CalendarShare) async {
        await run(
            .unshare(calendarId: calendar.id, from: share.principal), key: share.principal,
            refused: String(localized: "Your server still shares this calendar with \(Self.name(share))."))
    }

    func publish() async {
        await run(
            .publish(calendarId: calendar.id), key: Self.linkKey,
            refused: String(localized: "Your server does not allow public links."))
    }

    func unpublish() async {
        await run(
            .unpublish(calendarId: calendar.id), key: Self.linkKey,
            refused: String(localized: "Your server kept the public link."))
    }

    /// - Returns: whether the server sent it.
    func email(to address: String) async -> Bool {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isAddress(address) else {
            failure = String(localized: "That is not an email address.")
            return false
        }
        let sent = await run(
            .emailPublicLink(calendarId: calendar.id, to: address), key: Self.linkKey,
            refused: String(localized: "Your server did not send the email."))
        if sent { notice = String(localized: "The link was sent to \(address).") }
        return sent
    }

    func say(_ text: String) {
        failure = nil
        notice = text
    }

    static func name(_ share: CalendarShare) -> String { share.displayName ?? share.principal.lastPart }

    private static func isAddress(_ text: String) -> Bool {
        let parts = text.split(separator: "@", omittingEmptySubsequences: false)
        return parts.count == 2 && parts.allSatisfy { !$0.isEmpty } && !text.contains(where: \.isWhitespace)
    }

    @discardableResult
    private func run(_ command: CalendarManagementCommand, key: String, refused: String) async -> Bool {
        guard busy.insert(key).inserted else { return false }
        defer { busy.remove(key) }
        (failure, notice) = (nil, nil)
        if case .failure(let error) = await center.run(command, sessionId: login.id) {
            failure = CalendarManagementText.failure(error, refused: refused)
            return false
        }
        return true
    }
}
