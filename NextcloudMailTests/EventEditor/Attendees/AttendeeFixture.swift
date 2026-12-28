// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import Testing

@testable import NextcloudMail

/// The editor's mirror with contacts in it, and the rows the server's answers would have left. Made up on
/// purpose: how an answer becomes a row is tested in `SchedulingSyncTests` with recorded ones.
@MainActor
struct AttendeeFixture {
    let editor: EventEditorFixture
    private let book: Int64

    static let me = EventEditorFixture.me
    static let sookie = "sookie@example.invalid"
    static let luke = "luke@example.invalid"

    var store: MailStore { editor.store }
    var login: Int64 { editor.mirror.logins[0].id }
    var inn: Int64 { editor.inn }

    init() async throws {
        editor = try await EventEditorFixture()
        let store = editor.store
        let login = editor.mirror.logins[0].id
        book = try #require(
            try await store.syncAddressBooks(
                [AddressBookRecord(loginId: login, url: "https://cloud0.example.invalid/dav/contacts/")],
                loginId: login
            ).first?.id)
    }

    func contact(_ name: String, _ emails: [String], members: [String] = [], isGroup: Bool = false) async throws {
        _ = try await store.upsert(
            contact: ContactRecord(
                addressBookId: book, href: "/dav/contacts/\(name).vcf", uid: name,
                vcard: "BEGIN:VCARD\r\nEND:VCARD\r\n", displayName: name, isGroup: isGroup, syncedAt: 0),
            emails: emails.enumerated().map {
                ContactEmailRecord(contactId: 0, position: $0.offset, email: $0.element)
            }, memberUids: members)
    }

    /// A row as `SchedulingSync` writes it. Nil: the server has no answer.
    func answer(_ kind: SchedulingKind, _ key: String, _ value: (any Encodable)?) async throws {
        let payload =
            try value.map { value in
                #"{"status":"ready","data":\#(String(decoding: try JSONEncoder().encode(value), as: UTF8.self))}"#
            } ?? #"{"status":"empty"}"#
        try await store.upsert(
            serverResult: ServerResultRecord(
                loginId: login, kind: kind.rawValue, key: key, payloadJSON: payload, fetchedAt: 0))
    }

    /// Somebody's busy times in the fortnight that is asked about for `model`. Nil: nobody knows them.
    func busy(
        _ address: String, _ periods: [(String, String, BusyTimes.Kind)]?, for model: EventEditorModel
    ) async throws {
        let grid = try GridFixture()
        let interval = try #require(model.timesQuery(for: [address], around: model.time)).interval
        let times = try periods.map { periods in
            BusyTimes(
                periods: try periods.map {
                    BusyTimes.Period(start: try grid.date($0.0), end: try grid.date($0.1), kind: $0.2)
                })
        }
        try await answer(.busyTimes, SchedulingKey.busy(address, in: interval), times)
    }

    func server(_ version: String, apps: [String] = ["calendar"], capabilities: String = "{}") async throws {
        try await store.save(
            serverSnapshot: ServerSnapshotRecord(
                loginId: login, serverVersion: version, apps: apps, capabilitiesJSON: capabilities, checkedAt: 0))
    }

    func new(_ people: [EventSeed.Person] = [], calendar: Int64? = nil) async throws -> EventEditorModel {
        var seed = EventSeed()
        seed.start = try GridFixture().date("2027-01-14 10:00")
        seed.title = "Tasting"
        seed.attendees = people
        seed.calendarId = calendar
        return try await editor.new(seed)
    }

    /// Follows the times for as long as `work` takes.
    func following(_ model: EventEditorModel, _ work: (AttendeeTimes) async throws -> Void) async throws {
        let times = AttendeeTimes(services: model.services)
        let query = try #require(model.timesQuery(for: model.peopleToAsk, around: model.time))
        let task = Task { await times.follow(query, ownTimes: model.savedTimes, wantsDetails: true) }
        defer { task.cancel() }
        try await work(times)
    }

    var text: EventEditorText {
        EventEditorText(calendar: editor.shell.clock.calendar, locale: Locale(identifier: "en_GB"))
    }
}
