// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

internal import Foundation
internal import NCMailCore
internal import NCMailNet
internal import NCMailStore
internal import OSLog

/// One round over one calendar: what changed on the server since the stored token, into
/// `calendarObject`.
///
/// The token is stored last, so an interrupted round starts again from the previous one, finds
/// the objects it already wrote by their ETag and fetches only the rest.
struct CalendarObjectSync: Sendable {
    /// hrefs per `calendar-multiget` (ADR-0142).
    static let batchSize = 100
    /// The largest object read, in bytes. It is the `max-resource-size` Nextcloud announces and
    /// does not enforce.
    static let maximumObjectSize = 10_000_000
    /// How long a token is trusted. The server prunes its change log after a time the
    /// administrator chooses, seven days at the least, and then answers an older token with the
    /// changes it still has, as if they were all (ADR-0191).
    static let tokenLifetime: TimeInterval = 7 * 24 * 60 * 60

    let store: MailStore
    let client: DAVClient
    let ownAddresses: Set<String>
    let pendingWrites: @Sendable () async throws -> [DAVWrite]
    let now: @Sendable () -> Date

    /// What a round needs to remember about its calendar.
    private struct Round {
        let calendarId: Int64
        let collection: URL
        /// href to ETag, as mirrored when the round began.
        let local: [String: String]
        /// Every path a write has covered at any time since the round began. It only grows: an
        /// answer asked for before a write arrived is still old after it did.
        var held: Set<String>
        /// Fetch every object, also one whose ETag is the mirrored one.
        let refetches: Bool
        /// The server has something this round left out, so the next one has to hear of it again.
        var isIncomplete = false
    }

    private struct Member {
        var href: String
        var etag: String?
    }

    /// - Parameters:
    ///   - listedToken: the token in the home's listing, nil when the round was asked for alone.
    ///   - refetching: whether to read every object again, whatever the token and the ETags say.
    ///   - unreadable: href to ETag of the objects that could not be read before. They are not
    ///     asked for again until they change.
    func run(
        _ calendar: CalendarRecord,
        listedToken: String?,
        refetching: Bool = false,
        unreadable: inout [String: String],
        report: inout CalendarSyncReport
    ) async throws {
        guard let calendarId = calendar.id, let url = URL(string: calendar.url) else { return }
        // Rows first, writes second: a row an edit adds in between is then either not in `local`
        // or still covered by its write.
        let local = try await store.calendarObjectETags(calendarId: calendarId)
        var round = Round(
            calendarId: calendarId, collection: url, local: local, held: try await heldHrefs(), refetches: refetching)

        if refetching { unreadable = [:] }
        // `sync-collection` on a subscription reads the change log of an unrelated calendar that
        // happens to have the same number (server finding 45).
        if calendar.sourceURL != nil {
            try await compareAll(&round, unreadable: &unreadable, report: &report)
        } else {
            let token = refetching ? nil : Self.usableToken(of: calendar, listed: listedToken, now: now())
            try await syncChanges(from: token, &round, unreadable: &unreadable, report: &report)
        }
    }

    // MARK: - Two ways to learn what changed

    private func syncChanges(
        from stored: String?,
        _ round: inout Round,
        unreadable: inout [String: String],
        report: inout CalendarSyncReport
    ) async throws {
        var token = stored
        var isFull = token == nil
        var listed: Set<String> = []

        while true {
            try Task.checkCancellation()
            let changes: DAVSyncChanges
            do {
                changes = try await client.syncCollection(round.collection, token: token)
            } catch let error as DAVError where Self.isRefusal(error) {
                guard token != nil else {
                    // Not even a first sync: no change log for this calendar.
                    return try await compareAll(&round, unreadable: &unreadable, report: &report)
                }
                let id = round.calendarId
                ContactsLog.calendars.notice(
                    "calendar \(id, privacy: .public) token refused; comparing everything")
                token = nil
                isFull = true
                listed = []
                continue
            }
            if changes.truncated, changes.newToken == token {
                throw DAVError.invalidResponse("a truncated sync that does not advance")
            }

            let members = changes.changed.map { Member(href: $0.href, etag: $0.etag) }
            listed.formUnion(members.map(\.href))
            try await fetch(members, &round, unreadable: &unreadable, report: &report)
            try await delete(
                changes.removed.map { $0.path(percentEncoded: true) }, &round, unreadable: &unreadable,
                report: &report)

            token = changes.newToken
            guard changes.truncated else { break }
            // Safe to resume from here, unless the end of the round still has to look for rows
            // the server did not list.
            if !isFull || round.local.isEmpty { try await finish(round, token: token) }
        }

        if isFull {
            try await delete(
                round.local.keys.filter { !listed.contains($0) }, &round, unreadable: &unreadable, report: &report)
        }
        try await finish(round, token: token)
    }

    /// Lists every member with its ETag: for a subscription, and for a calendar another app
    /// generates, which has no token at all and is read this way on every pass.
    private func compareAll(
        _ round: inout Round, unreadable: inout [String: String], report: inout CalendarSyncReport
    ) async throws {
        let answer = try await client.propfind(round.collection, depth: .one, properties: [.getetag, .syncToken])
        let own = round.collection.path(percentEncoded: true)
        let members = answer.filter { $0.href != own && $0.href + "/" != own }
            .map { Member(href: $0.href, etag: $0.etag) }
        let token = answer.first { $0.href == own || $0.href + "/" == own }?.syncToken

        try await fetch(members, &round, unreadable: &unreadable, report: &report)
        let listed = Set(members.map(\.href))
        try await delete(
            round.local.keys.filter { !listed.contains($0) }, &round, unreadable: &unreadable, report: &report)
        try await finish(round, token: token)
    }

    /// Nil when everything has to be compared.
    static func usableToken(of calendar: CalendarRecord, listed: String?, now: Date) -> String? {
        guard let stored = calendar.syncToken, let lastSyncAt = calendar.lastSyncAt else { return nil }
        guard now.timeIntervalSince1970 - Double(lastSyncAt) < tokenLifetime else { return nil }
        // Lower than ours: the calendar was deleted and made again under the same name. The
        // server would answer our token with "no changes".
        if let listed = listed.flatMap(number), let stored = number(in: stored), listed < stored { return nil }
        return stored
    }

    private static func number(in token: String) -> Int? {
        token.split(separator: "/").last.flatMap { Int($0) }
    }

    private static func isRefusal(_ error: DAVError) -> Bool {
        switch error {
        case .forbidden(let exception?, _): exception.hasSuffix("InvalidSyncToken")
        case .server(415, _, _): true
        default: false
        }
    }

    // MARK: - Writing

    private func fetch(
        _ members: [Member], _ round: inout Round, unreadable: inout [String: String],
        report: inout CalendarSyncReport
    ) async throws {
        let wanted = members.filter { member in
            guard let etag = member.etag else { return true }
            // Our own write coming back, or an object an interrupted round already wrote.
            return (round.refetches || round.local[member.href] != etag) && unreadable[member.href] != etag
        }
        var start = 0
        while start < wanted.count {
            try Task.checkCancellation()
            let end = min(start + Self.batchSize, wanted.count)
            round.held.formUnion(try await heldHrefs())
            let batch = leavingOutHeld(Array(wanted[start..<end]), href: \.href, &round, report: &report)
            start = end
            guard !batch.isEmpty else { continue }

            let answers = try await multiget(batch, &round, unreadable: &unreadable, report: &report)
            var objects: [CalendarObjectWrite] = []
            for answer in answers {
                guard let text = answer.calendarData else { continue }
                if let object = Self.object(text, answer, ownAddresses: ownAddresses) {
                    objects.append(object)
                    unreadable[answer.href] = nil
                } else {
                    // Whatever is mirrored from before the damage stays.
                    unreadable[answer.href] = answer.etag ?? ""
                    report.objectsUnreadable += 1
                }
            }
            // An edit may have been made, or even sent, while the answer was on its way.
            round.held.formUnion(try await heldHrefs())
            objects = leavingOutHeld(objects, href: \.href, &round, report: &report)
            objects = try await leavingOutSettled(objects, round)
            try await store.upsert(calendarObjects: objects, calendarId: round.calendarId)
            report.objectsWritten += objects.count
        }
    }

    private static func object(
        _ text: String, _ answer: DAVResource, ownAddresses: Set<String>
    ) -> CalendarObjectWrite? {
        guard text.utf8.count <= maximumObjectSize, let calendar = try? ICalendar.parse(text) else { return nil }
        return CalendarObjectWrite(
            calendar: calendar, ics: text, href: answer.href, etag: answer.etag, ownAddresses: ownAddresses)
    }

    /// The members the server has, with their text. One object can spoil the answer for the
    /// whole batch, by a character XML does not allow or by a server error, so a spoiled batch
    /// is halved until that object is alone.
    private func multiget(
        _ batch: [Member], _ round: inout Round, unreadable: inout [String: String],
        report: inout CalendarSyncReport
    ) async throws -> [DAVResource] {
        var answers: [DAVResource] = []
        var hasAnswer = false
        var spoiled = 0
        var parts = [batch]
        while let part = parts.popLast() {
            try Task.checkCancellation()
            do {
                report.multigetRequests += 1
                let requested = Set(part.map(\.href))
                answers += try await client.calendarMultiget(round.collection, hrefs: part.map(\.href))
                    .filter { requested.contains($0.href) && ($0.status ?? 200) == 200 }
                hasAnswer = true
            } catch let error as DAVError where Self.canBeOneObject(error) {
                if let only = part.first, part.count == 1 {
                    spoiled += 1
                    // Not one object after another: the server itself is failing.
                    if !hasAnswer, spoiled == 3 { throw error }
                    unreadable[only.href] = only.etag ?? ""
                    report.objectsUnreadable += 1
                    // It may have been a passing error. Not asked for again while the app runs,
                    // but the token stays, so the next launch does.
                    round.isIncomplete = true
                } else {
                    let middle = part.count / 2
                    parts.append(Array(part[middle...]))
                    parts.append(Array(part[..<middle]))
                }
            }
        }
        return answers
    }

    private static func canBeOneObject(_ error: DAVError) -> Bool {
        switch error {
        case .invalidResponse, .server(500, _, _): true
        default: false
        }
    }

    private func delete(
        _ hrefs: [String], _ round: inout Round, unreadable: inout [String: String],
        report: inout CalendarSyncReport
    ) async throws {
        guard !hrefs.isEmpty else { return }
        round.held.formUnion(try await heldHrefs())
        var gone: [String] = []
        for href in hrefs {
            unreadable[href] = nil
            guard round.local[href] != nil else { continue }
            if round.held.contains(href) {
                report.objectsHeld += 1
                round.isIncomplete = true
            } else {
                gone.append(href)
            }
        }
        try await store.deleteCalendarObjects(hrefs: gone, calendarId: round.calendarId)
        report.objectsDeleted += gone.count
    }

    // MARK: - Waiting writes

    private func heldHrefs() async throws -> Set<String> {
        try await pendingWrites().reduce(into: []) { $0.formUnion($1.hrefs) }
    }

    private func leavingOutHeld<Item>(
        _ items: [Item], href: KeyPath<Item, String>, _ round: inout Round, report: inout CalendarSyncReport
    ) -> [Item] {
        let free = items.filter { !round.held.contains($0[keyPath: href]) }
        if free.count < items.count {
            report.objectsHeld += items.count - free.count
            round.isIncomplete = true
        }
        return free
    }

    /// Drops the objects that are mirrored already, and those whose row is no longer the one this
    /// round began with: a write was queued
    /// and sent while the answer was on its way, and the answer is older than the row. The
    /// server's change log has that write after our new token, so the next round sees it.
    private func leavingOutSettled(
        _ objects: [CalendarObjectWrite], _ round: Round
    ) async throws -> [CalendarObjectWrite] {
        var current: [CalendarObjectWrite] = []
        for object in objects {
            if let before = round.local[object.href] {
                let row = try await store.calendarObject(calendarId: round.calendarId, href: object.href)
                guard let row, row.etag ?? "" == before else { continue }
                // Read again and found to be the same: writing it would wake every observer.
                if row.etag == object.etag, row.ics == object.ics { continue }
            }
            current.append(object)
        }
        return current
    }

    /// Stores where to go on. Not after a round that left something out: the server lists a
    /// change once, and moving past it would lose it when the write is discarded (ADR-0190).
    private func finish(_ round: Round, token: String?) async throws {
        guard !round.isIncomplete else { return }
        try await store.setCalendarSyncToken(
            token, lastSyncAt: Int64(now().timeIntervalSince1970), calendarId: round.calendarId)
    }
}
