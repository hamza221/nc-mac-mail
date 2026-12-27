// SPDX-FileCopyrightText: Hamza Mahjoubi
// SPDX-License-Identifier: AGPL-3.0-or-later

import AppKit
import Foundation
import NCMailCore
import NCMailStore
import NCMailSync
import SwiftUI
import Testing

@testable import NextcloudMail

/// Says yes to everything and changes nothing: the pictures show the rows the test wrote.
struct AgreeingManager: CalendarManaging {
    func run(_ command: CalendarManagementCommand) async -> CommandOutcome { .success }
}

/// Pictures for a person to look at, so off unless asked for:
///
/// ```
/// TEST_RUNNER_NCM_MANAGE_RENDER=1 xcodebuild … test -only-testing:NextcloudMailTests/CalendarManagementRenderingTests
/// ```
///
/// The files go to `ncmail-manage` in the sandbox's temporary directory.
@Suite(
    "Calendar management: rendering", .serialized,
    .enabled(if: ProcessInfo.processInfo.environment["NCM_MANAGE_RENDER"] != nil))
@MainActor
struct CalendarManagementRenderingTests {
    private let folder: URL
    private static let looks: [(String, ShellHost.Look)] = [
        ("", .init()), ("-dark", .init(appearance: .darkAqua)),
        ("-rtl", .init(isRightToLeft: true, locale: Locale(identifier: "ar"))),
    ]

    init() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "ncmail-manage")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func save<Content: View>(
        _ name: String, _ look: ShellHost.Look, size: CGSize = CGSize(width: 600, height: 640),
        @ViewBuilder _ content: @escaping () -> Content
    ) async throws {
        let host = try ShellHost(
            try await ShellMirror.seed(calendars: false, messages: 1), size: size, look: look, takesClicks: true
        ) { _ in
            AnyView(content().frame(width: size.width, height: size.height, alignment: .top).background(.background))
        }
        defer { host.close() }
        try await host.settle(.milliseconds(1_200))
        try #require(try host.image().representation(using: .png, properties: [:]))
            .write(to: folder.appending(path: "\(name).png"))
    }

    private func fixture(_ logins: [String] = ["user"]) async throws -> CalendarManagementFixture {
        let f = try await CalendarManagementFixture(logins: logins)
        f.center.manager = { _ in AgreeingManager() }
        return f
    }

    private func people(_ f: CalendarManagementFixture) async throws {
        let shares = [
            CalendarShare(
                principal: "principal:principals/users/michel", displayName: "Michel Gerard", canWrite: false),
            CalendarShare(principal: "principal:principals/groups/desk", displayName: "Front desk", canWrite: true),
            CalendarShare(principal: "principal:principals/circles/x", displayName: "Kitchen crew", canWrite: false),
        ]
        try await f.store.setCalendarSharing(
            sharesJSON: String(decoding: try JSONEncoder().encode(shares), as: UTF8.self),
            publishURL: "https://cloud0.example.invalid/remote.php/dav/public-calendars/xa6G9g74DSZqfxjs",
            calendarId: f.own)
        #expect(await waitUntil { f.center.find(f.own)?.calendar.isShared == true })
    }

    private func keep(
        _ value: some Encodable, _ kind: String, key: String = "all", in f: CalendarManagementFixture
    ) async throws {
        let data = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        try await f.store.upsert(
            serverResult: ServerResultRecord(
                loginId: f.login, kind: kind, key: key, payloadJSON: #"{"status":"ready","data":\#(data)}"#,
                fetchedAt: 1))
    }

    @Test func forms() async throws {
        for (suffix, look) in Self.looks {
            let f = try await fixture()
            let new = CalendarFormModel(login: f.sessionId, center: f.center)
            new.name = "Garden"
            try await save("new\(suffix)", look) { CalendarFormSheet(model: new) }
            let edit = try await f.form(f.own)
            edit.reminder = .seconds(-900)
            edit.allDayReminder = .seconds(-54_000)
            try await save("edit\(suffix)", look) { CalendarFormSheet(model: edit) }
            let desk = try await f.form(f.desk)
            try await save("edit-delegated\(suffix)", look) { CalendarFormSheet(model: desk) }
            try await save("subscribe\(suffix)", look) {
                CalendarSubscriptionSheet(shell: f.shell, login: f.sessionId)
            }
            let holidays = HolidayCalendarsModel(login: f.sessionId, shell: f.shell)
            await holidays.subscribe(to: try #require(holidays.all.first))
            try await save("holidays\(suffix)", look) { HolidayCalendarsSheet(model: holidays) }
        }
    }

    @Test func sharing() async throws {
        for (suffix, look) in Self.looks {
            let f = try await fixture()
            let model = CalendarSharingModel(try f.info(f.own), login: f.catalogLogin, center: f.center)
            try await save("share-alone\(suffix)", look) { CalendarSharingSheet(model: model) }
            try await people(f)
            try await keep(
                [
                    CalendarSharee(
                        principal: "principal:principals/users/s", name: "Sookie St. James", email: "sookie@example.com"
                    ),
                    CalendarSharee(
                        principal: "principal:principals/remote-users/x", name: "Sophie (stars.example.org)",
                        email: "sophie@stars.example.org"),
                ], CalendarManagementRow.sharees, key: "so", in: f)
            model.search.term = "so"
            model.say("Copied")
            try await save("share\(suffix)", look) { CalendarSharingSheet(model: model) }
            f.center.isOffline = { true }
            model.search.clear()
            try await save("share-offline\(suffix)", look) { CalendarSharingSheet(model: model) }
        }
    }

    @Test func trashAndDelegates() async throws {
        for (suffix, look) in Self.looks {
            let f = try await fixture()
            func item(
                _ name: String, _ kind: CalendarTrash.Item.Kind, in calendar: Int64?, start: Int? = nil,
                allDay: Bool = false,
                deleted: Double
            ) -> CalendarTrash.Item {
                CalendarTrash.Item(
                    url: URL(filePath: "/trash/\(name)"), kind: kind, title: name,
                    color: kind == .calendar ? "#9750A4" : nil,
                    calendarId: calendar, start: start.map { Date(timeIntervalSince1970: Double($0)) },
                    isAllDay: allDay,
                    deletedAt: Date.now.addingTimeInterval(-deleted * 3_600))
            }
            let calendar = f.shell.clock.calendar
            func sheet() -> CalendarTrashSheet {
                CalendarTrashSheet(model: CalendarTrashModel(login: f.sessionId, center: f.center), calendar: calendar)
            }
            try await keep(
                CalendarTrash(retentionDays: 30, bin: URL(filePath: "/b/"), items: []), CalendarManagementRow.trash,
                in: f)
            try await save("trash-empty\(suffix)", look, size: CGSize(width: 600, height: 500)) { sheet() }
            try await f.keepTrash(
                CalendarTrash(
                    retentionDays: 30, bin: URL(filePath: "/b/"),
                    items: [
                        item("Menu tasting", .event, in: f.own, start: 1_799_917_200, deleted: 1),
                        item("Old events", .calendar, in: nil, deleted: 30),
                        item("Winter fair", .event, in: f.second, start: 1_799_884_800, allDay: true, deleted: 60),
                        item("Order flour", .task, in: f.kitchen, deleted: 100),
                        item("Parents’ evening", .event, in: f.feed, start: 1_799_917_200, deleted: 200),
                    ]))
            try await save("trash\(suffix)", look, size: CGSize(width: 600, height: 520)) { sheet() }
            let delegates = CalendarDelegatesSheet(login: f.sessionId, center: f.center)
            try await keep(
                [
                    CalendarDelegate(
                        url: URL(filePath: "/m"), name: "Michel Gerard", email: "michel@example.com", access: .write),
                    CalendarDelegate(url: URL(filePath: "/l"), name: "Luke Danes", email: nil, access: .read),
                ], CalendarManagementRow.delegates, in: f)
            try await save("delegates\(suffix)", look, size: CGSize(width: 580, height: 400)) { delegates }
        }
    }

    @Test func sidebar() async throws {
        for (suffix, look) in Self.looks {
            let f = try await fixture()
            f.shell.visibility = RecordingVisibilityWriter(store: f.store)
            try await people(f)
            try await f.mirror.calendar("To do", color: "#7C31A8", position: 6) {
                $0.supportsEvents = false
                $0.supportsTasks = true
                $0.isMuted = true
            }
            #expect(await waitUntil { f.shell.catalog.logins[0].calendars.count == 6 })
            await f.center.askToRemove(try f.info(f.second), in: f.shell.view)
            await f.center.remove(try #require(f.center.question?.removal))
            f.center.cancelRemoval()
            let size = CGSize(width: 250, height: 720)
            try await save("sidebar\(suffix)", look, size: size) { CalendarSidebar(shell: f.shell, view: f.shell.view) }
        }
    }
}
